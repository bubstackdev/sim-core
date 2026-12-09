/// A passive effect on friendly ships around a unit (command ships), refreshed every second.
public struct Aura: Sendable, Codable, Equatable {
    public var radius: Float
    /// Timed stat factors kept on friends inside the radius.
    public var modifiers: [(stat: ModifiableStat, factor: Float)]
    /// Hull restored per second to friends inside (up to their max).
    public var repairPerSecond: Float

    public init(radius: Float, modifiers: [(stat: ModifiableStat, factor: Float)] = [], repairPerSecond: Float = 0) {
        self.radius = radius
        self.modifiers = modifiers
        self.repairPerSecond = repairPerSecond
    }

    private enum CodingKeys: String, CodingKey { case radius, stats, factors, repairPerSecond }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        radius = try c.decode(Float.self, forKey: .radius)
        let stats = try c.decode([ModifiableStat].self, forKey: .stats), factors = try c.decode([Float].self, forKey: .factors)
        modifiers = zip(stats, factors).map { ($0, $1) }
        repairPerSecond = try c.decode(Float.self, forKey: .repairPerSecond)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(radius, forKey: .radius)
        try c.encode(modifiers.map(\.stat), forKey: .stats)
        try c.encode(modifiers.map(\.factor), forKey: .factors)
        try c.encode(repairPerSecond, forKey: .repairPerSecond)
    }

    public static func == (a: Aura, b: Aura) -> Bool {
        a.radius == b.radius && a.repairPerSecond == b.repairPerSecond
            && a.modifiers.map(\.stat) == b.modifiers.map(\.stat) && a.modifiers.map(\.factor) == b.modifiers.map(\.factor)
    }
}

public enum CraftDoctrine: String, Codable, Sendable {
    case attackRuns, swarm
}

/// Carriers: small craft they hold, launch at enemies and rebuild.
public struct HangarSpec: Sendable, Codable, Equatable {
    public var craft: ArchetypeID
    public var capacity: Int
    /// Seconds to rebuild one missing craft.
    public var rebuildTime: Float
    /// Craft launch when an enemy the owner can see is this close to the carrier.
    public var launchRange: Float
    /// Craft fight within this distance of the carrier, then come home.
    public var leash: Float
    public var craftSpacing: Float?
    public var craftDoctrine: CraftDoctrine?
    /// Grows its craft from nothing (a Spawn-Hive): starts empty and grows one every `rebuildTime`.
    public var startsEmpty: Bool = false

    public init(craft: ArchetypeID, capacity: Int, rebuildTime: Float, launchRange: Float = 450, leash: Float = 600,
                craftSpacing: Float? = nil, craftDoctrine: CraftDoctrine? = nil, startsEmpty: Bool = false) {
        self.startsEmpty = startsEmpty
        self.craft = craft
        self.capacity = capacity
        self.rebuildTime = rebuildTime
        self.launchRange = launchRange
        self.leash = leash
        self.craftSpacing = craftSpacing
        self.craftDoctrine = craftDoctrine
    }
}

/// On a carrier.
public struct Hangar: Sendable, Codable, Equatable {
    public var docked: Int
    public var rebuild: Float = 0  // 0...1 toward the next craft
    public var launched: [EntityID] = []
}

/// On a launched small craft. Not commandable; fights near its carrier.
public struct Craft: Sendable, Codable, Equatable {
    public var carrier: EntityID
    /// Counts down once the carrier is gone; the craft is lost at zero.
    public var orphanTime: Float?
}

extension Simulation {
    /// Seconds orphaned craft keep fighting after their carrier dies.
    static let orphanSeconds: Float = 20
    static let auraInterval = 20 // ticks

    // MARK: Build limits

    /// Setup: how many units of a limit group a player may have (live, building and queued).
    public mutating func setLimit(player: PlayerID, group: Int32, cap: Int) {
        players[Int(player)].limits[group] = cap
    }

    /// Live units, construction sites and queued builds of a limit group, for a player.
    func limitCount(player: PlayerID, group: Int32) -> Int {
        var n = 0
        for d in 0..<units.count where units.values[d].owner == player {
            if archetypes[Int(units.values[d].archetype)].limitGroup == group { n += 1 }
            for case let .unit(a) in productionQueues[units.entities[d]]?.items ?? [] where archetypes[Int(a)].limitGroup == group {
                n += 1
            }
        }
        return n
    }

    /// Why this player can't start another of `archetype` because of limits, or nil.
    func limitBlocker(player: PlayerID, archetype: ArchetypeID) -> RejectReason? {
        let a = archetypes[Int(archetype)]
        if a.unique {
            if players[Int(player)].uniqueBuilt[Int(archetype)] { return .alreadyBuilt }
            for d in 0..<units.count where units.values[d].owner == player {
                if units.values[d].archetype == archetype { return .alreadyBuilt }
                if productionQueues[units.entities[d]]?.items.contains(.unit(archetype)) == true { return .alreadyBuilt }
            }
        }
        if let group = a.limitGroup, let cap = players[Int(player)].limits[group],
           limitCount(player: player, group: group) >= cap {
            return .limitReached
        }
        return nil
    }

    /// Whether `structure` can produce `unit` given its installed upgrades (e.g. a capital drydock).
    public func stationAllows(_ structure: EntityID, _ unit: ArchetypeID) -> Bool {
        guard let needed = archetypes[Int(unit)].requiresStationUpgrade else { return true }
        if let s = units[structure], archetypes[Int(s.archetype)].providesUpgrades.contains(needed) { return true }
        return upgradeLevel(structure, needed) > 0
    }

    // MARK: Auras

    mutating func auraSystem() {
        guard tick % UInt64(Simulation.auraInterval) == 0 else { return }
        let seconds = Float(Simulation.auraInterval) / Float(Simulation.ticksPerSecond)
        var sources: [(id: EntityID, owner: PlayerID, position: SIMD2<Float>, aura: Aura)] = []
        for d in 0..<units.count {
            let u = units.values[d]
            guard let aura = archetypes[Int(u.archetype)].aura, !constructions.has(units.entities[d]),
                  let t = transforms[units.entities[d]] else { continue }
            sources.append((units.entities[d], u.owner, t.position, aura))
        }
        for s in sources {
            var hit: [EntityID] = []
            var visibleRepair: (target: EntityID, health: Float)?
            grid.query(center: s.position, radius: s.aura.radius) { e, _ in
                if allied(e.owner, s.owner) && !e.immobile { hit.append(e.id) }
            }
            for id in hit.sorted() {
                guard var u = units[id] else { continue }
                for m in s.aura.modifiers {
                    // Slightly longer than the refresh interval so the buff never flickers off.
                    u.status.modifiers.append(StatModifier(stat: m.stat, factor: m.factor, remaining: seconds * 1.1))
                }
                if s.aura.repairPerSecond > 0 {
                    let limit = maxHull(id, u)
                    let prior = u.hull
                    u.hull = min(limit, prior + s.aura.repairPerSecond * seconds)
                    if id != s.id, prior > 0, u.hull > prior, !u.status.isCloaked {
                        let health = prior / limit
                        if health < (visibleRepair?.health ?? 1) { visibleRepair = (id, health) }
                    }
                }
                units[id] = u
            }
            if let repair = visibleRepair, units[s.id]?.status.isCloaked == false {
                events.append(.fieldRepair(source: s.id, target: repair.target))
            }
        }
    }

    // MARK: Hangars and craft

    public func hangar(of carrier: EntityID) -> Hangar? { hangars[carrier] }
    public func isCraft(_ id: EntityID) -> Bool { crafts.has(id) }

    public func craftSpacing(for id: EntityID) -> Float? {
        guard let craft = crafts[id], let carrier = units[craft.carrier] else { return nil }
        return archetypes[Int(carrier.archetype)].hangar?.craftSpacing
    }

    public func craftDoctrine(for id: EntityID) -> CraftDoctrine? {
        guard let craft = crafts[id], let carrier = units[craft.carrier] else { return nil }
        return archetypes[Int(carrier.archetype)].hangar?.craftDoctrine
    }

    public mutating func restoreCraftFlightSettings(from definitions: [UnitArchetype]) {
        for index in archetypes.indices where definitions.indices.contains(index) {
            archetypes[index].hangar?.craftSpacing = definitions[index].hangar?.craftSpacing
            archetypes[index].hangar?.craftDoctrine = definitions[index].hangar?.craftDoctrine
        }
    }

    mutating func refillHangar(_ carrier: EntityID) {
        guard var h = hangars[carrier], let u = units[carrier], let spec = archetypes[Int(u.archetype)].hangar else { return }
        h.launched = h.launched.filter { units[$0] != nil }
        h.docked = max(h.docked, spec.capacity - h.launched.count)
        h.rebuild = 0
        hangars[carrier] = h
    }

    /// Removes a unit without a death (a craft docking): no wreck, no event, nothing to elimination.
    mutating func despawn(_ id: EntityID) {
        transforms.remove(id); previousTransforms.remove(id); motions.remove(id); units.remove(id)
        moveOrders.remove(id); attackOrders.remove(id); armaments.remove(id); abilityOrders.remove(id)
        abilityCooldowns.remove(id); stances.remove(id); crafts.remove(id); ferries.remove(id)
        entities.destroy(id)
    }

    /// The nearest visible enemy within `leash` that is attacking `carrier`. Non-mutating so the filter borrows the
    /// simulation instead of copying it per candidate (see `nearestTarget`).
    func swarmThreat(to carrier: EntityID, owner: PlayerID, at p: SIMD2<Float>, leash: Float) -> EntityID? {
        grid.nearest(to: p, within: leash) { enemy in
            guard hostile(owner, enemy.owner), let attacker = units[enemy.id], attacker.hull > 0,
                  !attacker.status.isCloaked, !hulks.has(enemy.id), canSee(owner, enemy.id) else { return false }
            return (attackOrders[enemy.id]?.target ?? attacker.autoTarget) == carrier
        }?.id
    }

    /// Travel is owned by the carrier. The launched craft keep their entities, hulls, and hangar slots.
    mutating func hideCraftInTransit(_ id: EntityID) {
        transforms.remove(id); previousTransforms.remove(id); motions.remove(id)
        moveOrders.remove(id); attackOrders.remove(id); abilityOrders.remove(id); stances.remove(id)
        units.withValue(id) { $0.autoTarget = nil }
        crafts.withValue(id) { $0.orphanTime = nil }
    }

    mutating func restoreTransitWing(of carrier: EntityID, at landing: Transform, includingVisible: Bool) {
        guard let unit = units[carrier], let hangar = hangars[carrier] else { return }
        let radius = archetypes[Int(unit.archetype)].radius
        let wing = hangar.launched.filter { id in
            crafts[id]?.carrier == carrier && units[id] != nil && (includingVisible || !transforms.has(id))
        }
        let side = SIMD2<Float>(-SimMath.sin(landing.heading), SimMath.cos(landing.heading))
        for (index, id) in wing.enumerated() {
            let craftRadius = archetypes[Int(units[id]!.archetype)].radius
            let space = max(0, radius - craftRadius)
            let offset = wing.count > 1 ? (Float(index) / Float(wing.count - 1) - 0.5) * space : 0
            let position = landing.position + side * offset
            let t = Transform(position: position, heading: landing.heading, altitude: transforms[id]?.altitude ?? 0)
            hideCraftInTransit(id)
            transforms.set(id, t); previousTransforms.set(id, t); motions.set(id, Motion())
        }
    }

    mutating func hangarSystem() {
        guard hangars.count > 0 || crafts.count > 0 else { return }
        let dt = Simulation.dt
        var swarmThreats: [EntityID: EntityID] = [:]
        // Carriers: rebuild, launch.
        for d in 0..<hangars.count {
            let carrier = hangars.entities[d]
            guard let u = units[carrier], let t = transforms[carrier], let spec = archetypes[Int(u.archetype)].hangar else { continue }
            var h = hangars.values[d]
            h.launched = h.launched.filter { units[$0] != nil }
            if spec.craftDoctrine == .swarm, !h.launched.isEmpty {
                swarmThreats[carrier] = swarmThreat(to: carrier, owner: u.owner, at: t.position, leash: spec.leash)
            }
            if h.docked + h.launched.count < spec.capacity {
                h.rebuild += dt / max(spec.rebuildTime, dt)
                if h.rebuild >= 1 {
                    h.rebuild = 0; h.docked += 1
                    if spec.startsEmpty { ensureLogistics(); logistics[Int(u.owner)].craftsGrown += 1 }
                }
            } else {
                h.rebuild = 0
            }
            if h.docked > 0, nearestVisibleEnemy(of: u.owner, around: t.position, within: spec.launchRange) != nil {
                let radius = archetypes[Int(u.archetype)].radius
                for k in 0..<h.docked {
                    let angle = t.heading + SimMath.pi + (Float(k) - Float(h.docked - 1) / 2) * 0.35
                    let p = t.position + SIMD2(SimMath.cos(angle), SimMath.sin(angle)) * (radius + 8)
                    let craft = spawnUnit(archetype: spec.craft, owner: u.owner, position: p, heading: t.heading)
                    crafts.set(craft, Craft(carrier: carrier))
                    h.launched.append(craft)
                    events.append(.unitProduced(id: craft, by: carrier, owner: u.owner))
                }
                h.docked = 0
            }
            hangars.withValue(at: d) { $0 = h }
        }
        // Craft: fight near the carrier, go home and dock when it's quiet, die once orphaned too long.
        var docking: [(craft: EntityID, carrier: EntityID)] = []
        var lost: [EntityID] = []
        for d in 0..<crafts.count {
            let id = crafts.entities[d]
            var c = crafts.values[d]
            guard let u = units[id] else { continue }
            if units[c.carrier] != nil && transits.has(c.carrier) {
                // Saves made before wings followed their carrier may still show craft at the entrance.
                if u.hull > 0, transforms.has(id) { hideCraftInTransit(id) }
                continue
            }
            guard let t = transforms[id] else { continue }
            guard let carrier = units[c.carrier], let spec = archetypes[Int(carrier.archetype)].hangar else {
                let left = (c.orphanTime ?? Simulation.orphanSeconds) - dt
                c.orphanTime = left
                if left <= 0 { lost.append(id) }
                if attackOrders[id] == nil, let enemy = nearestVisibleEnemy(of: u.owner, around: t.position, within: 500) {
                    attackOrders.set(id, AttackOrder(target: enemy))
                }
                crafts.withValue(at: d) { $0 = c }
                continue
            }
            if c.orphanTime != nil { crafts.withValue(at: d) { $0.orphanTime = nil } }
            guard let home = transforms[c.carrier]?.position else { continue }
            let leash = spec.leash
            if let threat = swarmThreats[c.carrier] {
                moveOrders.remove(id)
                if attackOrders[id]?.target != threat { attackOrders.set(id, AttackOrder(target: threat)) }
                continue
            }
            if let order = attackOrders[id], let target = transforms[order.target]?.position,
               SimMath.length(target - home) <= leash {
                continue // keep fighting
            }
            attackOrders.remove(id)
            if let enemy = nearestVisibleEnemy(of: u.owner, around: home, within: leash) {
                moveOrders.remove(id)
                attackOrders.set(id, AttackOrder(target: enemy))
                continue
            }
            let dockAt = archetypes[Int(carrier.archetype)].radius + 10
            if SimMath.length(home - t.position) <= dockAt {
                docking.append((id, c.carrier))
            } else {
                moveOrders.set(id, MoveOrder(target: home))
            }
        }
        for (craft, carrier) in docking {
            despawn(craft)
            hangars.withValue(carrier) { h in
                h.launched.removeAll { $0 == craft }
                h.docked += 1
            }
        }
        for id in lost where units[id] != nil {
            units.withValue(id) { $0.hull = 0 }
            pendingDeaths.append(id)
        }
    }
}
