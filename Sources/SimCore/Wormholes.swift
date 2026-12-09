/// A wormhole mouth. Stable ones lead to their `link` after `transitTime`; unstable ones (no link) throw a ship out of
/// any other wormhole on the map after 10–120 s, both drawn from the sim's seeded RNG.
public struct Wormhole: Sendable, Codable, Equatable {
    public var position: SIMD2<Float>
    public var radius: Float
    /// Index of the paired wormhole; nil = unstable.
    public var link: Int?
    /// Seconds in transit through a stable pair.
    public var transitTime: Float

    public init(position: SIMD2<Float>, radius: Float = 30, link: Int? = nil, transitTime: Float = 4) {
        self.position = position
        self.radius = radius
        self.link = link
        self.transitTime = transitTime
    }
}

/// On a unit heading into a wormhole.
public struct TransitOrder: Sendable, Codable, Equatable {
    public var wormhole: Int
}

/// On a unit inside a wormhole. The entry and blockage fields are absent in older saves.
public struct Transit: Sendable, Codable, Equatable {
    public var exit: Int
    public var due: UInt64
    public var entrance: Int?
    public var entry: Transform?
    public var blockedSince: UInt64?
}

extension Simulation {
    static let unstableTransit: ClosedRange<Float> = 10...120
    static let wormholeBlockedWait = UInt64(10 * ticksPerSecond)
    /// Leave time for the previous hull and its wake to clear the mouth.
    public static var wormholeExitInterval: UInt64 { UInt64(max(1, ticksPerSecond / 5)) }

    public func inTransit(_ id: EntityID) -> Transit? { transits[id] }

    public func wormholeExitReadyTick(_ exit: Int) -> UInt64 {
        max(tick, wormholeExitCooldowns?[exit] ?? tick)
    }

    /// Checks static geometry only. Traffic can clear while the ship is en route.
    public func canUseWormhole(_ index: Int, for ship: EntityID) -> Bool {
        guard wormholes.indices.contains(index), let unit = units[ship],
              (unit.wormholeRetryAfter ?? 0) <= tick else { return false }
        let radius = archetypes[Int(unit.archetype)].radius
        let preferred = Float(ship.index % 7)
        if let link = wormholes[index].link, wormholes.indices.contains(link) {
            return wormholeLanding(at: wormholes[link], preferred: preferred, radius: radius, staticOnly: true) != nil
        }
        return wormholes.indices.contains { exit in
            exit != index && wormholeLanding(at: wormholes[exit], preferred: preferred, radius: radius, staticOnly: true) != nil
        }
    }

    /// Where a unit using wormhole `index` comes out, and when. Stable: its pair. Unstable: a seeded draw.
    mutating func plannedExit(from index: Int, for ship: EntityID) -> (exit: Int, seconds: Float)? {
        guard canUseWormhole(index, for: ship), let unit = units[ship] else { return nil }
        let w = wormholes[index]
        if let link = w.link, wormholes.indices.contains(link) { return (link, w.transitTime) }
        let radius = archetypes[Int(unit.archetype)].radius
        let others = wormholes.indices.filter {
            $0 != index && wormholeLanding(at: wormholes[$0], preferred: Float(ship.index % 7),
                                          radius: radius, staticOnly: true) != nil
        }
        guard !others.isEmpty else { return nil }
        let exit = others[Int(rng.next() % UInt64(others.count))]
        let seconds = rng.range(Simulation.unstableTransit.lowerBound, Simulation.unstableTransit.upperBound)
        return (exit, seconds)
    }

    mutating func wormholeSystem() {
        guard !wormholes.isEmpty else { return }
        if let cooldowns = wormholeExitCooldowns {
            let active = cooldowns.filter { $0.value > tick }
            wormholeExitCooldowns = active.isEmpty ? nil : active
        }
        // Arrivals: units with a transit order that reached the mouth leave the map.
        var entering: [(EntityID, Int)] = []
        for d in 0..<transitOrders.count {
            let id = transitOrders.entities[d]
            let w = transitOrders.values[d].wormhole
            guard let t = transforms[id], wormholes.indices.contains(w) else { continue }
            if SimMath.length(t.position - wormholes[w].position) <= wormholes[w].radius { entering.append((id, w)) }
        }
        for (id, w) in entering.sorted(by: { $0.0 < $1.0 }) {
            transitOrders.remove(id)
            guard let entry = transforms[id], let plan = plannedExit(from: w, for: id) else {
                moveOrders.remove(id)
                continue
            }
            transforms.remove(id); previousTransforms.remove(id); motions.remove(id)
            moveOrders.remove(id); attackOrders.remove(id); abilityOrders.remove(id); stances.remove(id)
            buildOrders.remove(id); scanOrders.remove(id)
            miners.withValue(id) { $0.phase = .idle }
            transits.set(id, Transit(exit: plan.exit, due: tick + UInt64(plan.seconds * Float(Simulation.ticksPerSecond)),
                                     entrance: w, entry: entry))
            for craft in hangars[id]?.launched ?? [] where crafts[craft]?.carrier == id && (units[craft]?.hull ?? 0) > 0 {
                hideCraftInTransit(craft)
            }
            events.append(.enteredWormhole(unit: id, wormhole: w))
        }
        // Each mouth releases its oldest waiting ship into a clear radial lane.
        var waiting: [(id: EntityID, transit: Transit)] = []
        for d in 0..<transits.count where transits.values[d].due <= tick {
            waiting.append((transits.entities[d], transits.values[d]))
        }
        var considered: Set<Int> = []
        var blockedExits: Set<Int> = []
        var emerged: [(point: SIMD2<Float>, radius: Float)] = []
        for (id, savedTransit) in waiting.sorted(by: {
            $0.transit.due != $1.transit.due ? $0.transit.due < $1.transit.due : $0.id < $1.id
        }) {
            guard let unit = units[id] else {
                transits.remove(id)
                continue
            }
            guard unit.hull > 0 else { continue }
            var transit = savedTransit
            let radius = archetypes[Int(unit.archetype)].radius
            let preferred = Float(id.index % 7)
            let exit = transit.exit
            // Start the wait for the whole ready queue when its mouth is blocked. Ordinary metering never starts it.
            if transit.blockedSince == nil, blockedExits.contains(exit) {
                transit.blockedSince = tick
                transits.set(id, transit)
            }
            let returnToEntrance = !wormholes.indices.contains(exit)
                || (transit.blockedSince.map { $0 <= tick && tick - $0 >= Self.wormholeBlockedWait } ?? false)
            let mouth: Int
            let t: Transform
            if returnToEntrance {
                mouth = recoveryMouth(for: transit)
                guard wormholeExitReadyTick(mouth) == tick, considered.insert(mouth).inserted else { continue }
                guard let safe = wormholeLanding(at: wormholes[mouth], preferred: preferred, radius: radius, emerged: emerged)
                    ?? recoveryLanding(for: transit, at: wormholes[mouth], radius: radius, emerged: emerged) else {
                    // A completely obstructed map may have no legal position for this hull.
                    transforms.set(id, transit.entry ?? Transform(position: wormholes[mouth].position))
                    scriptDestroy(id)
                    continue
                }
                t = safe
                units.withValue(id) { $0.wormholeRetryAfter = tick + Self.wormholeBlockedWait }
            } else {
                mouth = exit
                guard wormholeExitReadyTick(mouth) == tick, considered.insert(mouth).inserted else { continue }
                guard let landing = wormholeLanding(at: wormholes[mouth], preferred: preferred, radius: radius,
                                                    emerged: emerged) else {
                    blockedExits.insert(mouth)
                    if transit.blockedSince == nil { transits.withValue(id) { $0.blockedSince = tick } }
                    continue
                }
                t = landing
            }
            transits.remove(id)
            transforms.set(id, t)
            previousTransforms.set(id, t)
            motions.set(id, Motion())
            restoreTransitWing(of: id, at: t, includingVisible: true)
            emerged.append((t.position, radius))
            var cooldowns = wormholeExitCooldowns ?? [:]
            cooldowns[mouth] = tick + Self.wormholeExitInterval
            wormholeExitCooldowns = cooldowns
            events.append(.exitedWormhole(unit: id, wormhole: mouth))
        }
        if !entering.isEmpty || !emerged.isEmpty { rebuildGrid() }
    }

    private func recoveryMouth(for transit: Transit) -> Int {
        if let entrance = transit.entrance, wormholes.indices.contains(entrance) { return entrance }
        if wormholes.indices.contains(transit.exit), let link = wormholes[transit.exit].link,
           wormholes.indices.contains(link) { return link }
        return wormholes.indices.first { $0 != transit.exit } ?? 0
    }

    private func recoveryLanding(for transit: Transit, at mouth: Wormhole, radius: Float,
                                 emerged: [(point: SIMD2<Float>, radius: Float)]) -> Transform? {
        let anchor = transit.entry ?? Transform(position: mouth.position)
        func clear(_ point: SIMD2<Float>, traffic: Bool) -> Bool {
            landingClear(from: point, to: point, radius: radius, staticOnly: false,
                         emerged: emerged, allowMobileOverlap: !traffic)
        }
        if clear(anchor.position, traffic: true) { return anchor }
        // Search nearby first, then cover the map with a bounded, evenly spaced grid.
        let step = max(12, radius)
        for ring in 1...8 {
            for lane in 0..<16 {
                let angle = Float(lane) * (.pi / 8)
                let point = anchor.position + SIMD2(SimMath.cos(angle), SimMath.sin(angle)) * (step * Float(ring))
                if clear(point, traffic: true) { return Transform(position: point, heading: angle) }
            }
        }
        guard let size = mapSize else {
            var edge = anchor.position.x
            for obstacle in terrain ?? [] { edge = max(edge, obstacle.position.x + obstacle.radius) }
            for (id, unit) in zip(units.entities, units.values) {
                if let position = transforms[id]?.position {
                    edge = max(edge, position.x + archetypes[Int(unit.archetype)].radius)
                }
            }
            for ship in emerged { edge = max(edge, ship.point.x + ship.radius) }
            let point = SIMD2(edge + 2 * Self.personalSpace * (radius + grid.maxRadius) + 4, anchor.position.y)
            return clear(point, traffic: true) ? Transform(position: point, heading: anchor.heading) : nil
        }
        // If only mobile traffic blocks the map, separation can make room after the return.
        let extent = size / 2 - SIMD2(repeating: radius)
        guard extent.x >= 0, extent.y >= 0 else { return nil }
        for traffic in [true, false] {
            if clear(anchor.position, traffic: traffic) { return anchor }
            for y in 0...32 {
                for x in 0...32 {
                    let point = extent * (SIMD2(Float(x), Float(y)) / 16 - SIMD2(repeating: 1))
                    if clear(point, traffic: traffic) { return Transform(position: point, heading: anchor.heading) }
                }
            }
        }
        return nil
    }

    private func wormholeLanding(at mouth: Wormhole, preferred: Float, radius: Float, staticOnly: Bool = false,
                                 emerged: [(point: SIMD2<Float>, radius: Float)] = []) -> Transform? {
        let laneLength = max(12, radius * 1.55)
        let ringSpacing = max(24, radius * 2.6)
        for ring in 0..<4 {
            let offset = mouth.radius + radius + 6 + Float(ring) * ringSpacing
            for lane in 0..<12 {
                let turn = (lane + 1) / 2 * (lane.isMultiple(of: 2) ? -1 : 1)
                let heading = preferred + Float(turn) * (.pi / 6)
                let direction = SIMD2<Float>(SimMath.cos(heading), SimMath.sin(heading))
                let position = mouth.position + direction * offset
                let end = position + direction * laneLength
                if landingClear(from: position, to: end, radius: radius, staticOnly: staticOnly, emerged: emerged) {
                    return Transform(position: position, heading: heading)
                }
            }
        }
        return nil
    }

    private func landingClear(from position: SIMD2<Float>, to end: SIMD2<Float>, radius: Float, staticOnly: Bool,
                              emerged: [(point: SIMD2<Float>, radius: Float)], allowMobileOverlap: Bool = false) -> Bool {
        if let size = mapSize {
            for point in [position, end] where abs(point.x) + radius > size.x / 2 || abs(point.y) + radius > size.y / 2 {
                return false
            }
        }
        let segment = end - position
        let lengthSquared = (segment * segment).sum()
        func clears(_ point: SIMD2<Float>, by minimum: Float) -> Bool {
            let relative = point - position
            let progress = lengthSquared > 0 ? SimMath.clamp((relative * segment).sum() / lengthSquared, 0, 1) : 0
            let gap = relative - segment * progress
            return (gap * gap).sum() >= minimum * minimum
        }
        guard (terrain ?? []).allSatisfy({ clears($0.position, by: $0.radius + radius + 2) }) else { return false }
        if staticOnly { return true }
        guard emerged.allSatisfy({ clears($0.point, by: Self.personalSpace * ($0.radius + radius) + 2) }) else { return false }
        let queryRadius = lengthSquared.squareRoot() / 2 + radius * Self.personalSpace + (Self.personalSpace - 1) * grid.maxRadius + 2
        var occupied = false
        grid.query(center: (position + end) / 2, radius: queryRadius) { other, _ in
            guard !occupied, !allowMobileOverlap || other.immobile, let current = transforms[other.id] else { return }
            occupied = !clears(current.position, by: Self.personalSpace * (radius + other.radius) + 2)
        }
        return !occupied
    }
}

// MARK: - Teams

extension Simulation {
    /// Setup: put players on teams (index = PlayerID). Same number = allies.
    /// Setup: allow deals between players (free-for-all).
    public mutating func setDiplomacy(_ enabled: Bool) { diplomacyEnabled = enabled }

    public mutating func setTeams(_ teams: [Int]) {
        precondition(teams.count == players.count)
        self.teams = teams
    }

    /// Same team, or allied by diplomacy (including an alliance on notice).
    public func allied(_ a: PlayerID, _ b: PlayerID) -> Bool { sameTeam(a, b) || relation(a, b).allied }

    /// At war: neither allied nor in a ceasefire.
    public func hostile(_ a: PlayerID, _ b: PlayerID) -> Bool { !allied(a, b) && !inCeasefire(a, b) }

    /// The team still standing once every other team is out; nil while two or more teams remain. With alliances, the
    /// winners can span teams: use `winners`.
    public var winningTeam: Int? {
        guard let w = winners else { return nil }
        let standing = Set(w.map { teams[Int($0)] })
        return standing.count == 1 ? standing.first : teams[Int(w[0])]
    }
}
