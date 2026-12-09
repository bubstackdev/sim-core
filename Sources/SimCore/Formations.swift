/// How a group arranges itself on a move. A setting on each ship: it sticks until changed, and every group move
/// uses the group's most common one. Anything but `keepShape` also makes the group travel together.
public enum Formation: UInt8, Sendable, Codable, CaseIterable {
    /// Keep the current arrangement (squeezed if spread out); every ship flies at its own speed.
    case keepShape
    /// Side by side, facing the direction of travel: every gun forward. Big groups form several ranks.
    case line
    /// Single file (two or more files for big groups): for threading belts and gaps.
    case column
    /// An arrowhead, point forward.
    case wedge
    /// A square block, the biggest ships in the middle and escorts outside.
    case box
}

/// How a ship fights the target it has been given.
public enum Engagement: UInt8, Sendable, Codable, CaseIterable {
    /// Close until every weapon reaches (inside the shortest range).
    case close
    /// Hold at the longest weapon's range, backing off if the target closes in.
    case standoff
    /// Don't move to engage: fire at what comes into range. A direct attack order still closes in.
    case hold
}

extension Simulation {
    public func formation(of id: EntityID) -> Formation { units[id]?.formation ?? .keepShape }

    public func engagement(of id: EntityID) -> Engagement {
        guard let u = units[id] else { return .close }
        return u.engagement ?? archetypes[Int(u.archetype)].defaultEngagement
    }

    /// Longest weapon reach, research included.
    func longestRange(_ u: Unit) -> Float {
        let a = archetypes[Int(u.archetype)]
        return a.weapons.map { weapons[Int($0)].range * techRange(u.owner, u.archetype, $0) }.max() ?? 0
    }

    /// Top speed before terrain: archetype, status effects, research.
    func cruiseSpeed(_ u: Unit) -> Float {
        archetypes[Int(u.archetype)].maxSpeed * speedFactor(u) * mod(u.owner, .speed, u.archetype)
    }

    /// The group's formation: the most common among its ships (ties: the earlier case).
    func groupFormation(_ ids: [EntityID]) -> Formation {
        var counts = [Int](repeating: 0, count: Formation.allCases.count)
        for id in ids { counts[Int(formation(of: id).rawValue)] += 1 }
        let best = counts.indices.max { counts[$0] < counts[$1] || (counts[$0] == counts[$1] && $0 > $1) }!
        return Formation(rawValue: UInt8(best))!
    }

    /// Move orders for a group heading to `target`: slots in the group's formation, a route round hazards, and (in a
    /// formation) speeds that bring everyone in together. `ids` sorted, all mobile.
    func groupMoveOrders(_ ids: [EntityID], to target: SIMD2<Float>) -> [MoveOrder] {
        guard !ids.isEmpty else { return [] }
        let positions = ids.map { transforms[$0]!.position }
        let centroid = positions.reduce(SIMD2<Float>.zero, +) / Float(positions.count)
        let maxRadius = ids.map { archetypes[Int(units[$0]!.archetype)].radius }.max()!
        if ids.count == 1 {
            let destination = terrainMoveTarget(target, from: positions[0], radius: maxRadius)
            return [MoveOrder(target: destination, via: plannedRoute(from: positions[0], to: destination, clearance: maxRadius))]
        }
        let shape = groupFormation(ids)
        let slots: [SIMD2<Float>]
        var facing: Float?
        if shape == .keepShape {
            slots = formationTargets(for: ids, around: target)
        } else {
            var dir = target - centroid
            if SimMath.length(dir) < 1 {
                // Ordered onto itself: face the way the group is already facing (mean heading vector).
                dir = ids.reduce(SIMD2<Float>.zero) { s, id in
                    let h = transforms[id]!.heading
                    return s + SIMD2(SimMath.cos(h), SimMath.sin(h))
                }
                if SimMath.length(dir) < 1e-3 { dir = SIMD2(1, 0) }
            }
            dir /= SimMath.length(dir)
            slots = formationSlots(shape, ids: ids, positions: positions, centroid: centroid, around: target, facing: dir)
            facing = SimMath.atan2(dir.y, dir.x)
        }
        let spread = slots.map { SimMath.length($0 - target) }.max() ?? 0
        let route = plannedRoute(from: centroid, to: target, clearance: min(spread, 200) + maxRadius)
        var orders = ids.indices.map { index in
            let slot = slots[index]
            let origin = positions[index]
            let radius = archetypes[Int(units[ids[index]]!.archetype)].radius
            return MoveOrder(target: terrainMoveTarget(slot, from: origin, radius: radius),
                             via: route.map { terrainMoveTarget($0 + (slot - target), from: origin, radius: radius) },
                             facing: facing)
        }
        // Arrive together: each ship flies its own path at the speed that takes as long as the slowest ship's.
        if shape != .keepShape {
            func pathLength(_ i: Int) -> Float {
                var p = positions[i], total: Float = 0
                for w in orders[i].via + [orders[i].target] { total += SimMath.length(w - p); p = w }
                return total
            }
            let lengths = ids.indices.map(pathLength)
            let speeds = ids.map { max(cruiseSpeed(units[$0]!), 0.01) }
            let time = zip(lengths, speeds).map { $0 / $1 }.max() ?? 0
            if time > 0 {
                for i in orders.indices { orders[i].speedCap = max(lengths[i] / time, speeds[i] * 0.25) }
            }
        }
        return orders
    }

    /// Slots for a formation, centred on `target` and turned to `facing`, one per ship in `ids` order.
    func formationSlots(_ shape: Formation, ids: [EntityID], positions: [SIMD2<Float>], centroid: SIMD2<Float>,
                        around target: SIMD2<Float>, facing dir: SIMD2<Float>) -> [SIMD2<Float>] {
        let n = ids.count
        let radii = ids.map { archetypes[Int(units[$0]!.archetype)].radius }
        let s = radii.max()! * 2.5
        // Local slots: x forward, y to the left, in priority order (front / centre first).
        var local: [SIMD2<Float>] = []
        func rows(perRow: Int) {
            for i in 0..<n {
                let r = i / perRow, j = i % perRow
                let inRow = min(perRow, n - r * perRow)
                local.append(SIMD2(-Float(r) * s, (Float(j) - Float(inRow - 1) / 2) * s))
            }
        }
        switch shape {
        case .keepShape:
            return formationTargets(for: ids, around: target)
        case .line:
            rows(perRow: n <= 12 ? n : max(8, Int((Float(n) * 3).squareRoot().rounded(.up))))
        case .column:
            rows(perRow: max(1, (n + 9) / 10))
        case .wedge:
            var r = 0
            while local.count < n {
                for j in 0...r where local.count < n { local.append(SIMD2(-Float(r) * s, (Float(j) - Float(r) / 2) * s)) }
                r += 1
            }
        case .box:
            let k = Int(Float(n).squareRoot().rounded(.up))
            var cells: [SIMD2<Float>] = []
            for row in 0..<k { for col in 0..<k {
                cells.append(SIMD2((Float(k - 1) / 2 - Float(row)) * s, (Float(col) - Float(k - 1) / 2) * s))
            } }
            // Centre first; ties keep grid order (stable sort).
            local = Array(cells.enumerated().sorted {
                let a = (SimMath.length($0.element), $0.offset), b = (SimMath.length($1.element), $1.offset)
                return a < b
            }.map(\.element).prefix(n))
        }
        // Centre the shape on the target.
        let mid = local.reduce(SIMD2<Float>.zero, +) / Float(n)
        local = local.map { $0 - mid }
        let left = SIMD2<Float>(-dir.y, dir.x)
        let world = local.map { target + dir * $0.x + left * $0.y }

        // Who goes where. Box: biggest ships take the central slots. Otherwise each slot (front first) takes the
        // nearest unassigned ship, comparing positions relative to the group's and the shape's centres.
        var result = [SIMD2<Float>](repeating: target, count: n)
        var free = Array(0..<n)
        if shape == .box {
            free.sort { (radii[$0], -$0) > (radii[$1], -$1) }
            for (slot, ship) in zip(world, free) { result[ship] = slot }
            return result
        }
        for (k, slot) in local.enumerated() {
            let want = dir * slot.x + left * slot.y
            var best = 0
            for f in 1..<free.count where SimMath.length(positions[free[f]] - centroid - want)
                < SimMath.length(positions[free[best]] - centroid - want) { best = f }
            result[free.remove(at: best)] = world[k]
        }
        return result
    }

    /// A single ship's move, routed round hazards.
    func routedMove(_ id: EntityID, to target: SIMD2<Float>) -> MoveOrder {
        guard let p = transforms[id]?.position, let u = units[id] else { return MoveOrder(target: target) }
        let radius = archetypes[Int(u.archetype)].radius
        let destination = terrainMoveTarget(target, from: p, radius: radius)
        return MoveOrder(target: destination, via: plannedRoute(from: p, to: destination, clearance: radius))
    }
}

// MARK: - Routing round hazards

extension NebulaZone {
    /// Extra cost per unit of distance flown inside, for routing: the time lost to slowing plus a charge for harm.
    /// 0 = not worth avoiding (dust, sensor-only fog).
    var routePenalty: Float {
        var penalty: Float = 0
        let m = falloff ? (1 + speedMultiplier) / 2 : speedMultiplier
        if m < 1 { penalty += 1 / max(m, 0.05) - 1 }
        if hullDamage > 0 { penalty += 4 }
        if shieldDrain > 0 { penalty += 1 }
        if pull > 0 { penalty += 1 }
        if flickerChance > 0 { penalty += 0.5 }
        return penalty
    }

    /// The stretch of segment `p`→`q` (as fractions 0...1) inside this zone grown by `grow`, or nil.
    func overlap(_ p: SIMD2<Float>, _ q: SIMD2<Float>, grow: Float) -> (Float, Float)? {
        let r = radius + grow
        let d = q - p
        func circle(_ c: SIMD2<Float>) -> (Float, Float)? {
            let f = p - c
            let a = (d * d).sum(), b = 2 * (f * d).sum(), cc = (f * f).sum() - r * r
            if a < 1e-9 { return cc <= 0 ? (0, 1) : nil }
            let disc = b * b - 4 * a * cc
            guard disc > 0 else { return nil }
            let root = disc.squareRoot()
            let t0 = max(0, (-b - root) / (2 * a)), t1 = min(1, (-b + root) / (2 * a))
            return t0 < t1 ? (t0, t1) : nil
        }
        guard let end, SimMath.length(end - center) > 1e-3 else { return circle(center) }
        var spans = [circle(center), circle(end)].compactMap { $0 }
        // The capsule's straight middle: along the spine within its length and within r of it.
        let axis = end - center, length = SimMath.length(axis), e = axis / length, nrm = SIMD2<Float>(-e.y, e.x)
        var lo: Float = 0, hi: Float = 1
        func clip(_ start: Float, _ rate: Float, _ minV: Float, _ maxV: Float) {
            if abs(rate) < 1e-9 {
                if start < minV || start > maxV { lo = 1; hi = 0 }
                return
            }
            var a = (minV - start) / rate, b = (maxV - start) / rate
            if a > b { swap(&a, &b) }
            lo = max(lo, a); hi = min(hi, b)
        }
        clip(((p - center) * e).sum(), (d * e).sum(), 0, length)
        clip(((p - center) * nrm).sum(), (d * nrm).sum(), -r, r)
        if lo < hi { spans.append((lo, hi)) }
        guard !spans.isEmpty else { return nil }
        // A segment and a capsule are both convex, so the pieces join into one stretch.
        return (spans.map(\.0).min()!, spans.map(\.1).max()!)
    }
}

extension Simulation {
    /// Waypoints for a route around solid terrain and through or around navigable hazards.
    /// A hazard containing an endpoint doesn't affect the route. Empty = fly straight.
    func plannedRoute(from start: SIMD2<Float>, to goal: SIMD2<Float>, clearance: Float) -> [SIMD2<Float>] {
        let hazards = nebulae.compactMap { z -> (zone: NebulaZone, penalty: Float)? in
            let penalty = z.routePenalty
            return penalty > 0 && !z.contains(start) && !z.contains(goal) ? (z, penalty) : nil
        }
        let grow = clearance + 8
        let solidPadding = clearance + 2
        let solids = (terrain ?? []).compactMap { obstacle -> NebulaZone? in
            let zone = NebulaZone(center: obstacle.position, radius: obstacle.radius)
            let edge = obstacle.radius + solidPadding
            return zone.distance(to: start) >= edge && zone.distance(to: goal) >= edge ? zone : nil
        }
        guard !hazards.isEmpty || !solids.isEmpty else { return [] }
        func cost(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            if solids.contains(where: { $0.overlap(a, b, grow: solidPadding) != nil }) { return .infinity }
            let length = SimMath.length(b - a)
            var total = length
            for h in hazards { if let (t0, t1) = h.zone.overlap(a, b, grow: grow) { total += (t1 - t0) * length * h.penalty } }
            return total
        }
        let direct = cost(start, goal)
        guard direct > SimMath.length(goal - start) + 0.5 else { return [] }

        // Nodes: an octagon round each grown zone end (circumscribed, so its sides clear the circle), minus any
        // inside another zone or off the map.
        let ring: [SIMD2<Float>] = [SIMD2(1, 0), SIMD2(0.70710677, 0.70710677), SIMD2(0, 1), SIMD2(-0.70710677, 0.70710677),
                                    SIMD2(-1, 0), SIMD2(-0.70710677, -0.70710677), SIMD2(0, -1), SIMD2(0.70710677, -0.70710677)]
        var nodes = [start, goal]
        let half = mapSize.map { $0 / 2 }
        let routes = hazards.map { (zone: $0.zone, padding: grow) }
            + solids.map { (zone: $0, padding: clearance + 17) }
        for route in routes {
            let reach = (route.zone.radius + route.padding + 2) * 1.0823922
            for c in [route.zone.center] + (route.zone.end.map { [$0] } ?? []) {
                for v in ring {
                    let n = c + v * reach
                    if let half, abs(n.x) > half.x || abs(n.y) > half.y { continue }
                    if hazards.contains(where: { $0.zone.distance(to: n) < $0.zone.radius + grow }) { continue }
                    if solids.contains(where: { $0.distance(to: n) < $0.radius + solidPadding }) { continue }
                    nodes.append(n)
                }
            }
        }
        // A* (straight-line heuristic: no edge costs less than its length). Ties by node index.
        let count = nodes.count
        var g = [Float](repeating: .infinity, count: count)
        var from = [Int](repeating: -1, count: count)
        var closed = [Bool](repeating: false, count: count)
        g[0] = 0
        while true {
            var current = -1, best = Float.infinity
            for i in 0..<count where !closed[i] && g[i] < .infinity {
                let f = g[i] + SimMath.length(goal - nodes[i])
                if f < best { best = f; current = i }
            }
            guard current >= 0 else { return [] }
            if current == 1 { break }
            closed[current] = true
            for j in 0..<count where !closed[j] {
                let candidate = g[current] + cost(nodes[current], nodes[j])
                if candidate < g[j] { g[j] = candidate; from[j] = current }
            }
        }
        // A detour has to beat going straight through by a margin, or it isn't worth the turns.
        guard g[1] < direct * 0.95 else { return [] }
        var path: [SIMD2<Float>] = []
        var i = from[1]
        while i > 0 { path.append(nodes[i]); i = from[i] }
        return path.reversed()
    }
}
