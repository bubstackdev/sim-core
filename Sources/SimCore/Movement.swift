extension Simulation {
    /// Fraction of a unit's shortest weapon range it closes to when pursuing a target.
    static let standoffFraction: Float = 0.8

    mutating func movementSystem() {
        if tick % 4 == 0 { updateEngagementApproaches() }
        let dt = Simulation.dt
        let trafficSpeeds = TrafficTable(headings: previousTransforms, speeds: motions)
        for d in 0..<transforms.count {
            let id = transforms.entities[d]
            guard let unit = units[id], var motion = motions[id] else { continue }
            var a = archetypes[Int(unit.archetype)]
            if a.isStructure { continue }
            var t = transforms.values[d]
            if let pass = motion.trafficPass, pass.until <= tick { motion.trafficPass = nil }
            var desiredSpeed: Float = 0
            let speedScale = speedFactor(unit) * zoneSpeed(at: t.position)
            let researched = mod(unit.owner, .speed, unit.archetype)
            a.maxSpeed *= speedScale * researched
            a.acceleration *= researched
            a.turnRate *= speedScale
            // `steer` is called directly: a nested helper here captured `self` and copied the whole simulation on
            // every call.

            if let caster = unit.status.tractoredBy, let ct = transforms[caster], let cu = units[caster] {
                // Held in a tractor beam: dragged toward the caster, no steering of its own.
                let toCaster = ct.position - t.position
                let distance = SimMath.length(toCaster)
                let hold = archetypes[Int(cu.archetype)].radius + a.radius + 25
                if distance > hold {
                    t.position += toCaster / distance * min(unit.status.tractorPull * dt, distance - hold)
                }
                motion.speed = 0
            } else if let charge = charges[id], let tt = transforms[charge.target] {
                // Charging: a flat-out sprint at the target, no braking (it means to hit).
                a.maxSpeed *= charge.speed
                a.acceleration *= charge.speed * 2
                a.turnRate *= 1.5
                let toTarget = tt.position - t.position
                desiredSpeed = steer(&t, &motion, a, toward: toTarget, remaining: SimMath.length(toTarget) + 200)
            } else if let order = abilityOrders[id], let aim = abilityAim(order, caster: id),
                      SimMath.length(aim.point - t.position) > aim.reach {
                let toTarget = aim.point - t.position
                desiredSpeed = steer(&t, &motion, a, toward: toTarget, remaining: SimMath.length(toTarget) - aim.reach * 0.9, ship: id, trafficSpeeds: trafficSpeeds)
            } else if var order = moveOrders[id] {
                // Formation moves: no faster than the group (terrain still slows).
                if let cap = order.speedCap { a.maxSpeed = min(a.maxSpeed, cap * zoneSpeed(at: t.position)) }
                // Waypoints are flown through, not stopped at: pass one when close.
                while let next = order.via.first, SimMath.length(next - t.position) <= max(a.radius * 2, 20) {
                    order.via.removeFirst()
                }
                if order.arrived {
                    // At the slot: turn to the formation's facing, then done.
                    let delta = SimMath.wrapAngle((order.facing ?? t.heading) - t.heading)
                    if abs(delta) < 0.05 {
                        moveOrders.remove(id)
                    } else {
                        let f = order.facing ?? t.heading
                        _ = steer(&t, &motion, a, toward: SIMD2(SimMath.cos(f), SimMath.sin(f)), remaining: 0)
                    }
                } else if let next = order.via.first {
                    // Remaining distance runs on to the end so the ship doesn't brake for a waypoint.
                    var remaining = SimMath.length(next - t.position), p = next
                    for w in order.via.dropFirst() + [order.target] { remaining += SimMath.length(w - p); p = w }
                    desiredSpeed = steer(&t, &motion, a, toward: next - t.position, remaining: remaining, ship: id, trafficSpeeds: trafficSpeeds)
                    moveOrders[id] = order
                } else {
                    let toTarget = order.target - t.position
                    let distance = SimMath.length(toTarget)
                    if distance <= max(0.25, motion.speed * dt) {
                        t.position = order.target
                        motion.speed = 0
                        if order.facing != nil {
                            order.arrived = true
                            moveOrders[id] = order
                        } else {
                            moveOrders.remove(id)
                        }
                    } else {
                        desiredSpeed = steer(&t, &motion, a, toward: toTarget, remaining: distance, ship: id, trafficSpeeds: trafficSpeeds)
                        if order != moveOrders[id] { moveOrders[id] = order }
                    }
                }
            } else if let order = attackOrders[id] {
                if let target = transforms[order.target], let victim = units[order.target] {
                    let toTarget = target.position - t.position
                    let distance = SimMath.length(toTarget)
                    let victimRadius = archetypes[Int(victim.archetype)].radius
                    let stance = engagement(of: id)
                    let dead = deadZone(a)
                    if dead > 0 && distance - victimRadius < dead * 1.15 && !(stance == .hold && order.auto) {
                        // Artillery: too close to fire; open the range back out past the dead zone.
                        desiredSpeed = steer(&t, &motion, a, toward: -toTarget, remaining: dead * 1.3 + victimRadius - distance,
                                             ship: id, trafficSpeeds: trafficSpeeds)
                    } else if stance == .hold && order.auto {
                        // Hold: never moves to engage; turns to bring weapons round.
                        _ = steer(&t, &motion, a, toward: broadsideAim(t, a, toTarget), remaining: 0)
                    } else if stance == .standoff {
                        // Standoff: hold at the longest weapon's reach; back off when the target closes in, until
                        // back near that reach (moving away already = keep going, so it doesn't dither).
                        let hold = firingDistance(unit, stance: stance, targetRadius: victimRadius)
                        let forward = SIMD2<Float>(SimMath.cos(t.heading), SimMath.sin(t.heading))
                        let retreating = motion.speed > 0.1 && (forward * toTarget).sum() < -0.5 * distance
                        if distance > hold {
                            let aim = approachDirection(order, toward: toTarget, distance: distance, hold: hold)
                            desiredSpeed = steer(&t, &motion, a, toward: aim, remaining: distance - hold,
                                                 ship: id, trafficSpeeds: trafficSpeeds)
                        } else if distance < hold * 0.65 || (retreating && distance < hold * 0.9) {
                            desiredSpeed = steer(&t, &motion, a, toward: -toTarget, remaining: hold * 0.9 - distance, ship: id, trafficSpeeds: trafficSpeeds)
                        } else {
                            _ = steer(&t, &motion, a, toward: broadsideAim(t, a, toTarget), remaining: 0)
                        }
                    } else {
                        // Close (and Hold given a direct order): inside every weapon's range.
                        let standoff = firingDistance(unit, stance: stance, targetRadius: victimRadius)
                        // A small deadband keeps a ship holding its firing position through a separation nudge.
                        let margin = motion.speed < 1 ? min(a.radius * 0.25, (standoff - victimRadius) * 0.08) : 0
                        if craftDoctrine(for: id) == .attackRuns, distance > 0.001 {
                            let range = longestRange(unit)
                            let track = victimRadius + range * 0.82
                            let inward = toTarget / distance
                            let tangent = SIMD2<Float>(inward.y, -inward.x)
                            let period = UInt64(Simulation.ticksPerSecond * 5)
                            let phase = (tick + UInt64(id.index % 100) * 9) % period
                            let runDistance = distance - victimRadius - range * 0.36
                            if distance > track + range * 0.55
                                || (phase < period * 2 / 5 && runDistance > 0) {
                                desiredSpeed = steer(&t, &motion, a, toward: toTarget, remaining: runDistance, ship: id, trafficSpeeds: trafficSpeeds) * 0.80
                            } else {
                                let radiusCorrection = SimMath.clamp((distance - track) / max(1, range * 0.4), -1.2, 1.2)
                                let aim = tangent + inward * radiusCorrection
                                desiredSpeed = steer(&t, &motion, a, toward: aim * track, remaining: track, ship: id, trafficSpeeds: trafficSpeeds) * 0.80
                            }
                        } else if distance > standoff + margin {
                            let aim = approachDirection(order, toward: toTarget, distance: distance, hold: standoff)
                            desiredSpeed = steer(&t, &motion, a, toward: aim, remaining: distance - standoff,
                                                 ship: id, trafficSpeeds: trafficSpeeds)
                        } else {
                            // In range: hold position, keeping arc weapons on the target. Broadside ships turn
                            // whichever side is quicker to bring round.
                            _ = steer(&t, &motion, a, toward: broadsideAim(t, a, toTarget), remaining: 0)
                        }
                    }
                } else {
                    attackOrders.remove(id) // target gone
                }
            } else if let job = jobDestination(for: id, radius: a.radius) {
                let toTarget = job.point - t.position
                let distance = SimMath.length(toTarget)
                if job.travel && distance > job.stopAt {
                    desiredSpeed = steer(&t, &motion, a, toward: toTarget, remaining: distance - job.stopAt, ship: id, trafficSpeeds: trafficSpeeds)
                } else if distance > 1e-3 {
                    _ = steer(&t, &motion, a, toward: toTarget, remaining: 0) // face the work
                }
            }

            let dv = a.acceleration * dt
            motion.speed = SimMath.clamp(desiredSpeed, motion.speed - dv, motion.speed + dv)
            let forward = SIMD2<Float>(SimMath.cos(t.heading), SimMath.sin(t.heading))
            t.position += forward * motion.speed * dt
            t.position = terrainContact(from: transforms.values[d].position, to: t.position, radius: a.radius)

            transforms.withValue(at: d) { $0 = t }
            motions[id] = motion
        }
    }

    /// Turns toward `direction` and returns the speed the unit wants, slowing when badly
    /// misaligned (ships arc rather than drift sideways) and braking to stop after `remaining`.
    private func steer(_ t: inout Transform, _ motion: inout Motion, _ a: UnitArchetype, toward target: SIMD2<Float>,
                       remaining: Float, ship: EntityID? = nil, trafficSpeeds: TrafficTable? = nil) -> Float {
        var direction = target
        var trafficSpeed: Float = 1
        if remaining > 0 {
            direction = avoidingStructures(t.position, a.radius, toward: target, remaining: remaining)
            // Give fixed obstacles priority over traffic when the direct route is obstructed.
            if direction == target, let ship, let trafficSpeeds {
                (direction, trafficSpeed) = avoidingTraffic(ship, at: t.position, archetype: a, toward: target,
                                                            remaining: remaining, speeds: trafficSpeeds,
                                                            pass: &motion.trafficPass)
            }
        }
        let desiredHeading = SimMath.atan2(direction.y, direction.x)
        let delta = SimMath.wrapAngle(desiredHeading - t.heading)
        let maxTurn = a.turnRate * Simulation.dt
        t.heading = SimMath.wrapAngle(t.heading + SimMath.clamp(delta, -maxTurn, maxTurn))
        guard remaining > 0 else { return 0 }
        let alignment = max(SimMath.cos(delta), 0.15)
        let brakeSpeed = (2 * a.acceleration * remaining).squareRoot()
        return min(a.maxSpeed * alignment, brakeSpeed) * trafficSpeed
    }

    /// Every ship's velocity at the start of the tick (last tick's heading, this tick's starting speed), indexed by
    /// entity index. Traffic avoidance tests dozens of neighbours per ship; looking each one up in two hashed stores
    /// and taking a sine and cosine per test cost more than the rest of the test. Same arithmetic, so same results.
    struct TrafficTable {
        private var ids: [EntityID] = []
        private var velocities: [SIMD2<Float>] = []

        init(headings: ComponentStore<Transform>, speeds: ComponentStore<Motion>) {
            let size = Int(headings.entities.map(\.index).max().map { $0 + 1 } ?? 0)
            ids = Array(repeating: EntityID(index: .max, generation: .max), count: size)
            velocities = Array(repeating: .zero, count: size)
            for (d, id) in headings.entities.enumerated() {
                let heading = headings.values[d].heading
                let speed = speeds[id]?.speed ?? 0
                ids[Int(id.index)] = id
                velocities[Int(id.index)] = SIMD2<Float>(SimMath.cos(heading), SimMath.sin(heading)) * speed
            }
        }

        /// Nil if the entity had no transform last tick.
        @inline(__always)
        func velocity(of id: EntityID) -> SIMD2<Float>? {
            let i = Int(id.index)
            return i < ids.count && ids[i] == id ? velocities[i] : nil
        }
    }

    /// Predict a close pass from start-of-tick traffic. Check both lanes and keep the
    /// chosen side while passing, even if a different neighbour becomes the nearest conflict.
    private func avoidingTraffic(_ ship: EntityID, at position: SIMD2<Float>, archetype: UnitArchetype,
                                 toward target: SIMD2<Float>, remaining: Float,
                                 speeds traffic: TrafficTable, pass: inout TrafficPass?) -> (SIMD2<Float>, Float) {
        let length = SimMath.length(target)
        let speed = min(archetype.maxSpeed, (2 * archetype.acceleration * remaining).squareRoot())
        guard length > 0.001, speed > 0.01 else { return (target, 1) }
        let forward = target / length
        let left = SIMD2<Float>(-forward.y, forward.x)
        let horizon = min(1.6, remaining / speed)
        let reach = speed * horizon
        let velocity = forward * speed
        var conflict: (time: Float, along: Float, lateral: Float, clearance: Float)?
        var leftRisk: Float = 0, rightRisk: Float = 0
        // The soonest conflict wins; equal times go to the nearer ship, then the lower id (what visiting in sorted
        // order did), so this can skip the sort.
        var conflictRank: (distance: Float, index: UInt32) = (.infinity, .max)
        grid.queryUnordered(center: position + forward * (reach / 2), radius: reach / 2 + archetype.radius + 50,
                            mobileOnly: true) { other, distance in
            // Cheap tests first: most candidates are behind the ship, and the lookups below are hashed.
            guard other.id != ship, !other.immobile else { return }
            let offset = other.position - position
            let along = (offset * forward).sum()
            guard along > 0, let otherVelocity = traffic.velocity(of: other.id) else { return }
            let closing = velocity - otherVelocity
            let speedSquared = (closing * closing).sum()
            guard speedSquared > 0.01, (closing * offset).sum() > 0 else { return }
            let time = min(horizon, (closing * offset).sum() / speedSquared)
            let gap = offset - closing * time
            let clearance = (archetype.radius + other.radius) * Self.personalSpace
            let gapSquared = (gap * gap).sum()
            let clearanceSquared = clearance * clearance
            // Score nearby space to either side at the same moment as the direct pass.
            // This shares the traffic query and prediction with the straight approach.
            if gapSquared < 4 * clearanceSquared {
                let lateralGap = (gap * left).sum()
                let lane = clearance * min(1, 0.55 + time)
                let weight = 1 - 0.5 * time / horizon
                let base = gapSquared + lane * lane
                let cross = 2 * lateralGap * lane
                leftRisk = max(leftRisk, (1 - (base - cross) / clearanceSquared) * weight)
                rightRisk = max(rightRisk, (1 - (base + cross) / clearanceSquared) * weight)
            }
            guard gapSquared < clearanceSquared else { return }
            if let c = conflict {
                let earlier = time < c.time
                    || (time == c.time && (distance < conflictRank.distance
                        || (distance == conflictRank.distance && other.id.index < conflictRank.index)))
                guard earlier else { return }
            }
            let lateral = (offset * left).sum()
            conflict = (time, along, lateral, clearance)
            conflictRank = (distance, other.id.index)
        }
        guard let conflict else { return (target, 1) }
        let ahead = forward * min(conflict.along, conflict.clearance * 1.6)
        let across = left * (conflict.clearance * 1.4)
        let side: Float
        if let pass {
            side = pass.side
        } else {
            // A centered head-on pass sends both ships to their right. Yield the side only
            // when the preferred lane is substantially more crowded.
            let preferred: Float = conflict.lateral < -0.25 * conflict.clearance ? 1 : -1
            let preferredRisk = preferred > 0 ? leftRisk : rightRisk
            let otherRisk = preferred > 0 ? rightRisk : leftRisk
            side = preferredRisk > otherRisk + 0.35 ? -preferred : preferred
            pass = TrafficPass(side: side, until: tick + UInt64(Self.ticksPerSecond / 2))
        }
        return (ahead + across * side, 1 - min(leftRisk, rightRisk) * 0.55)
    }

    /// Ships fly straight; a station in the way would pin them against it (separation pushes back as
    /// steering pushes in). If one sits on the path within the look-ahead, aim past it instead. Stations
    /// too close together for this ship to pass between count as one obstacle; the shorter way round wins, unless
    /// that detour runs into another station. Stations beyond `remaining` (the one being flown to) are ignored.
    func avoidingStructures(_ p: SIMD2<Float>, _ radius: Float, toward direction: SIMD2<Float>,
                            remaining: Float) -> SIMD2<Float> {
        let length = SimMath.length(direction)
        guard length > 1e-3 else { return direction }
        let dir = direction / length
        let lookAhead = min(remaining, 160)
        var blocker: (along: Float, id: EntityID, center: SIMD2<Float>, radius: Float)?
        querySteeringObstacles(center: p + dir * lookAhead / 2, radius: lookAhead / 2 + radius + 8) { id, position, extent in
            let to = position - p
            let along = (to * dir).sum()
            guard along > 0, along < remaining else { return }
            let lateral = abs(to.x * dir.y - to.y * dir.x)
            guard lateral < extent + radius + 6 else { return }
            if blocker == nil || along < blocker!.along || (along == blocker!.along && id < blocker!.id) {
                blocker = (along, id, position, extent)
            }
        }
        guard let b = blocker else { return direction }
        var nearby: [(id: EntityID, center: SIMD2<Float>, radius: Float)] = []
        querySteeringObstacles(center: b.center, radius: 320) { id, position, extent in
            nearby.append((id, position, extent))
        }
        nearby.sort { $0.id < $1.id }
        // Grow the obstacle through gaps narrower than this ship.
        var cluster: [(id: EntityID, center: SIMD2<Float>, radius: Float)] = [(b.id, b.center, b.radius)]
        var open = [b]
        var used: Set<EntityID> = [b.id]
        while let c = open.popLast() {
            for n in nearby where !used.contains(n.id) && SimMath.length(n.center - c.center) < c.radius + n.radius + 2 * radius + 4 {
                used.insert(n.id)
                cluster.append(n)
                open.append((0, n.id, n.center, n.radius))
            }
        }
        // The destination is in (or against) this obstacle — a site inside a packed base: only slip past the one
        // station in the way, or the ship would circle the base forever.
        let target = p + direction
        if cluster.contains(where: { SimMath.length($0.center - target) < $0.radius + radius + 40 }) {
            cluster = [(b.id, b.center, b.radius)]
        }
        let center = cluster.reduce(SIMD2<Float>.zero) { $0 + $1.center } / Float(cluster.count)
        let extent = cluster.map { SimMath.length($0.center - center) + $0.radius }.max()! + radius + 8
        let members = Set(cluster.map(\.id))
        let others = nearby.filter { !members.contains($0.id) }
        func blocked(_ a: SIMD2<Float>, _ c: SIMD2<Float>) -> Bool {
            others.contains { o in
                let ab = c - a, len2 = (ab * ab).sum()
                let t = len2 > 0 ? SimMath.clamp(((o.center - a) * ab).sum() / len2, 0, 1) : 0
                return SimMath.length(a + ab * t - o.center) < o.radius + radius + 2
            }
        }
        var best: (score: Float, point: SIMD2<Float>)?
        for side: Float in [1, -1] {
            let point = center + SIMD2<Float>(-dir.y, dir.x) * side * extent
            var score = SimMath.length(point - p) + SimMath.length(target - point)
            if blocked(p, point) { score += 10_000 }
            if best == nil || score < best!.score - 0.01 { best = (score, point) } // ties: the left side
        }
        return best!.point - p
    }

    /// Direction to face so the target sits in a broadside's arc: the target's bearing minus the mount's facing,
    /// for whichever side-facing mount needs the least turn. Ships without side mounts face the target.
    func broadsideAim(_ t: Transform, _ a: UnitArchetype, _ toTarget: SIMD2<Float>) -> SIMD2<Float> {
        let sides = Set(a.weaponFacings.filter { abs($0) > 0.5 })
        guard !sides.isEmpty else { return toTarget }
        let bearing = SimMath.atan2(toTarget.y, toTarget.x)
        let best = sides.sorted().min { f1, f2 in
            abs(SimMath.wrapAngle(bearing - f1 - t.heading)) < abs(SimMath.wrapAngle(bearing - f2 - t.heading))
        }!
        let heading = bearing - best
        return SIMD2(SimMath.cos(heading), SimMath.sin(heading))
    }

    /// The range a unit tries to fight at: its shortest-ranged weapon, so all weapons engage.
    func engagementRange(_ a: UnitArchetype) -> Float {
        a.weapons.map { weapons[Int($0)].range }.min() ?? 0
    }
}

extension Simulation {
    /// How much of an overlap is resolved per tick (soft, so ships slide apart smoothly).
    static let separationStrength: Float = 0.35
    /// Ships keep this multiple of their combined radii between centers. Settable only so simbench's `--spacing` can
    /// nudge it: balanced-AI results swing on small changes here, so tuning is judged across a few values.
    nonisolated(unsafe) public static var personalSpace: Float = 1.15

    /// Pushes overlapping ships apart. Pushes are computed from a snapshot of positions and applied afterwards, so the
    /// result doesn't depend on processing order. The push is soft: hulls may overlap for a moment in a crowd (the
    /// renderer spreads them apart on screen). Faction balance is sensitive to how tightly fleets pack: a rigid version
    /// (every overlap resolved in full, then rechecked) moved balanced-AI win rates by tens of points (2026-12-05).
    mutating func separationSystem() {
        var pushes: [EntityID: SIMD2<Float>] = [:]
        // Locals for the query closure: reaching through `self` there copied the whole simulation per unit.
        do {
        let grid = self.grid, crafts = self.crafts, transforms = self.transforms
        let units = self.units, archetypes = self.archetypes
        for d in 0..<units.count {
            let id = units.entities[d]
            let u = units.values[d]
            guard let t = transforms[id] else { continue }
            let a = archetypes[Int(u.archetype)]
            if a.isStructure { continue } // structures never move
            let radius = a.radius
            let carrier = crafts[id]?.carrier
            // `craftSpacing(for:)`, from the locals.
            let flightSpacing = carrier.flatMap { units[$0] }.flatMap { archetypes[Int($0.archetype)].hangar?.craftSpacing } ?? 0
            let queryRadius = max(radius * Simulation.personalSpace + 8, flightSpacing)
            grid.query(center: t.position, radius: queryRadius) { other, distance in
                guard other.id != id else { return }
                let wingmate = flightSpacing > 0 && crafts[other.id]?.carrier == carrier
                let normalDistance = (radius + other.radius) * Simulation.personalSpace
                let minDistance = wingmate ? max(normalDistance, flightSpacing) : normalDistance
                guard distance < minDistance else { return }
                let away: SIMD2<Float>
                if distance > 1e-4 {
                    away = (t.position - other.position) / distance
                } else {
                    // Exactly stacked (e.g. two ships launched from the same bay on the same tick): split
                    // sideways along the lower-id ship's lateral axis, even if they face different ways.
                    let heading = id < other.id ? t.heading : (transforms[other.id]?.heading ?? t.heading)
                    let side = SIMD2<Float>(-SimMath.sin(heading), SimMath.cos(heading))
                    away = id < other.id ? side : -side
                }
                // Two ships split the correction; against a structure the ship takes all of it.
                // Deep overlaps (a crowd piling into one spot) push harder than grazing contact.
                let share: Float = other.immobile ? 1 : 0.5
                let overlap = (minDistance - distance) / minDistance
                let strength = wingmate ? 1 : min(0.85, Simulation.separationStrength + overlap * 0.6)
                let correction = share * (minDistance - distance) * strength
                pushes[id, default: .zero] += away * correction
            }
        }
        }
        for d in 0..<transforms.count {
            let id = transforms.entities[d]
            if var push = pushes[id], let unit = units[id] {
                let position = transforms.values[d].position
                let radius = archetypes[Int(unit.archetype)].radius
                // Several overlapping neighbours can add up to a jump even with soft pair corrections.
                // Carry that correction over several ticks; carrier craft keep their wing spacing.
                if !crafts.has(id) {
                    let limit = SimMath.clamp(radius * 0.18, 1, 3)
                    let length = SimMath.length(push)
                    if length > limit { push *= limit / length }
                }
                let target = terrainContact(from: position, to: position + push, radius: radius)
                transforms.withValue(at: d) { $0.position = target }
            }
        }
    }
}
