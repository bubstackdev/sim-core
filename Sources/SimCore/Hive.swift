/// Hive mechanics (the Chorus, but any pack can use them): assimilation, adaptive armour, hull regrowth, breeding.

/// Stations that breed free units over time, up to a cap alive per station.
public struct BreedSpec: Sendable, Codable, Equatable {
    public var unit: ArchetypeID
    /// Seconds per unit at rate 1.
    public var interval: Float
    public var cap: Int
    /// Bred units stay within this distance of their station (free home guards, not free raiders).
    public var leash: Float

    public init(unit: ArchetypeID, interval: Float, cap: Int, leash: Float = 600) {
        self.unit = unit
        self.interval = interval
        self.cap = cap
        self.leash = leash
    }
}

/// On a breeding station.
public struct Brood: Sendable, Codable, Equatable {
    public var progress: Float = 0
    public var bred: [EntityID] = []
}

/// On a caster channelling an assimilation.
public struct Channel: Sendable, Codable, Equatable {
    public var target: EntityID
    public var remaining: Float
    /// The target must stay under this fraction of its max hull, and within `range` (edge distance).
    public var threshold: Float
    public var range: Float
}

public enum AssimilationBlocker: Sendable, Codable, Equatable {
    case targetLost
    case invalidTarget
    case structureOrCraft
    case capitalOrCarrier
    case hullTooHigh(threshold: Float)
    case outOfRange
    case casterLost
}

extension AbilityArchetype {
    public var assimilationThreshold: Float? {
        for case let .assimilate(threshold, _) in effects { return threshold }
        return nil
    }
}

/// Damage kinds adaptive armour learns: beams, projectiles, specials.
public enum DamageKind: Int, Sendable, Codable { case beam = 0, projectile = 1, special = 2 }

extension Simulation {
    /// Resistance gained per hit, and how long a full resistance takes to fade.
    static let adaptationStep: Float = 0.04
    static let adaptationFade: Float = 20

    // MARK: Assimilation

    /// Can the caster assimilate this target, ignoring range and visibility?
    public func canAssimilate(_ caster: EntityID, _ target: EntityID, threshold: Float) -> Bool {
        guard let c = units[caster], c.hull > 0, !hulks.has(caster) else { return false }
        return assimilationBlocker(owner: c.owner, target: target, threshold: threshold) == nil
    }

    /// Check eligibility for a targeted order without exposing a hidden unit's status.
    public func assimilationTargetBlocker(player: PlayerID, target: EntityID,
                                          threshold: Float) -> AssimilationBlocker? {
        guard canSee(player, target), units[target]?.status.isCloaked == false else { return .targetLost }
        return assimilationBlocker(owner: player, target: target, threshold: threshold)
    }

    private func assimilationBlocker(owner: PlayerID, target: EntityID, threshold: Float) -> AssimilationBlocker? {
        guard let t = units[target], t.hull > 0 else { return .targetLost }
        let a = archetypes[Int(t.archetype)]
        guard !a.isStructure, !crafts.has(target) else { return .structureOrCraft }
        // A derelict can be taken at any hull level, regardless of its former owner.
        if hulks.has(target) { return nil }
        guard hostile(owner, t.owner) else { return .invalidTarget }
        guard a.limitGroup == nil, a.hangar == nil else { return .capitalOrCarrier }
        return t.hull < maxHull(target, t) * threshold ? nil : .hullTooHigh(threshold: threshold)
    }

    public func channel(of caster: EntityID) -> Channel? { channels[caster] }

    mutating func loseAssimilationCaster(_ caster: EntityID, owner: PlayerID) {
        guard channels.has(caster) else { return }
        channels.remove(caster)
        events.append(.assimilationInterrupted(player: owner, reason: .casterLost))
    }

    mutating func channelSystem() {
        guard channels.count > 0 else { return }
        let dt = Simulation.dt
        var done: [EntityID] = []
        var converted: [(EntityID, EntityID)] = []
        for d in 0..<channels.count {
            let caster = channels.entities[d]
            var ch = channels.values[d]
            guard let c = units[caster], let ct = transforms[caster] else { done.append(caster); continue }
            // Death cleanup reports the interruption and removes the channel.
            guard c.hull > 0 else { continue }
            let failure: AssimilationBlocker?
            if let blocker = assimilationBlocker(owner: c.owner, target: ch.target, threshold: ch.threshold) {
                failure = blocker
            } else if let tt = transforms[ch.target], let target = units[ch.target] {
                let reach = ch.range + archetypes[Int(c.archetype)].radius + archetypes[Int(target.archetype)].radius + 30
                failure = SimMath.length(tt.position - ct.position) > reach ? .outOfRange : nil
            } else {
                failure = .targetLost
            }
            if let failure {
                let reason = canSee(c.owner, ch.target) ? failure : .targetLost
                events.append(.assimilationInterrupted(player: c.owner, reason: reason))
                done.append(caster)
                continue
            }
            ch.remaining -= hulks.has(ch.target) ? ch.remaining : dt // a hulk is taken at once
            if ch.remaining <= 0 { converted.append((caster, ch.target)); done.append(caster) }
            channels.withValue(at: d) { $0 = ch }
        }
        for id in done { channels.remove(id) }
        for (caster, target) in converted {
            guard let owner = units[caster]?.owner, let targetUnit = units[target],
                  hulks.has(target) || hostile(owner, targetUnit.owner) else { continue }
            let old = hulks[target]?.formerOwner ?? targetUnit.owner
            // The Chorus has no crew: an assimilated ship is run by the hive (its crew is gone).
            changeOwner(target, to: owner)
            units.withValue(target) { $0.crew = 0 }
            events.append(.assimilated(unit: target, by: owner, from: old))
        }
        if !converted.isEmpty {
            rebuildGrid()
            checkElimination()
        }
    }

    // MARK: Adaptive armour and regrowth

    /// Scales incoming damage by the target's resistance to its kind, then hardens it a little more.
    mutating func adapt(_ u: inout Unit, amount: Float, kind: DamageKind) -> Float {
        let a = archetypes[Int(u.archetype)]
        guard a.adaptiveMax > 0 else { return amount }
        let cap = min(0.9, a.adaptiveMax * mod(u.owner, .adaptation, u.archetype))
        let resist = min(cap, u.adaptation[kind.rawValue])
        u.adaptation[kind.rawValue] = min(cap, u.adaptation[kind.rawValue] + Simulation.adaptationStep)
        return amount * (1 - resist)
    }

    /// Adaptation fades; hulls regrow out of combat.
    mutating func hiveSystem() {
        let dt = Simulation.dt
        let delay = UInt64(Simulation.shieldRegenDelay * Float(Simulation.ticksPerSecond))
        for d in 0..<units.count {
            let a = archetypes[Int(units.values[d].archetype)]
            guard a.adaptiveMax > 0 || a.hullRegen > 0 else { continue }
            let id = units.entities[d]
            let owner = units.values[d].owner
            let cap = maxHull(id, units.values[d])
            let regen = a.hullRegen * mod(owner, .hullRegen, units.values[d].archetype)
            let building = constructions.has(id)
            units.withValue(at: d) { u in
                if a.adaptiveMax > 0, u.adaptation != .zero {
                    u.adaptation = pointwiseMax(u.adaptation - SIMD3(repeating: a.adaptiveMax / Simulation.adaptationFade * dt), .zero)
                }
                if regen > 0, !building, u.hull > 0, u.hull < cap, tick >= u.lastDamagedTick + delay {
                    u.hull = min(cap, u.hull + regen * dt)
                }
            }
        }
    }

    // MARK: Breeding

    public func brood(of station: EntityID) -> Brood? { broods[station] }

    /// Bred units out past their station's leash drop what they're doing and head home.
    mutating func leashBred() {
        var home: [(EntityID, SIMD2<Float>)] = []
        for d in 0..<broods.count {
            let station = broods.entities[d]
            guard let s = units[station], let st = transforms[station], let spec = archetypes[Int(s.archetype)].breeds else { continue }
            for id in broods.values[d].bred {
                guard units[id]?.owner == s.owner, let t = transforms[id] else { continue }
                // Heading somewhere outside the leash, or already past it: come back.
                let goingOut = moveOrders[id].map { SimMath.length($0.target - st.position) > spec.leash } ?? false
                if goingOut || SimMath.length(t.position - st.position) > spec.leash { home.append((id, st.position)) }
            }
        }
        for (id, at) in home {
            attackOrders.remove(id); abilityOrders.remove(id); stances.remove(id); transitOrders.remove(id)
            units.withValue(id) { $0.autoTarget = nil }
            if moveOrders[id].map({ SimMath.length($0.target - at) > 1 }) ?? true { moveOrders.set(id, MoveOrder(target: at)) }
        }
    }

    /// A bred unit whose station is gone joins the nearest other station of its owner that breeds the same unit (and
    /// counts toward its cap), so it stays leashed. With none left, it roams free.
    mutating func adoptOrphans() {
        var owned: Set<EntityID> = []
        var stations: [(id: EntityID, owner: PlayerID, unit: ArchetypeID, at: SIMD2<Float>)] = []
        for d in 0..<broods.count {
            let station = broods.entities[d]
            owned.formUnion(broods.values[d].bred)
            if let s = units[station], !constructions.has(station), let spec = archetypes[Int(s.archetype)].breeds,
               let t = transforms[station] { stations.append((station, s.owner, spec.unit, t.position)) }
        }
        let bredKinds = Set(stations.map(\.unit))
        guard !bredKinds.isEmpty else { return }
        var adopt: [(EntityID, EntityID)] = []
        for d in 0..<units.count where bredKinds.contains(units.values[d].archetype) {
            let id = units.entities[d]
            guard !owned.contains(id), let t = transforms[id] else { continue }
            let u = units.values[d]
            if let near = stations.filter({ $0.owner == u.owner && $0.unit == u.archetype })
                .min(by: { (SimMath.length($0.at - t.position), $0.id) < (SimMath.length($1.at - t.position), $1.id) }) {
                adopt.append((id, near.id))
            }
        }
        for (id, station) in adopt { broods.withValue(station) { $0.bred.append(id) } }
    }

    mutating func breedSystem() {
        guard broods.count > 0 else { return }
        adoptOrphans()
        leashBred()
        let dt = Simulation.dt
        var births: [(station: EntityID, unit: ArchetypeID, owner: PlayerID)] = []
        for d in 0..<broods.count {
            let station = broods.entities[d]
            guard let s = units[station], !constructions.has(station), let spec = archetypes[Int(s.archetype)].breeds else { continue }
            var b = broods.values[d]
            b.bred = b.bred.filter { units[$0]?.owner == s.owner }
            let cap = spec.cap + Int(mod(s.owner, .broodCap, s.archetype))
            if b.bred.count < cap {
                b.progress += dt * mod(s.owner, .breedSpeed, s.archetype) / max(spec.interval, dt)
                if b.progress >= 1 { b.progress = 0; births.append((station, spec.unit, s.owner)) }
            } else {
                b.progress = 0
            }
            broods.withValue(at: d) { $0 = b }
        }
        for birth in births {
            guard let t = transforms[birth.station], let s = units[birth.station] else { continue }
            let rally = productionQueues[birth.station]?.rally
            let aim = (rally ?? .zero) - t.position
            let len = SimMath.length(aim)
            let dir = len > 1e-3 ? aim / len : SIMD2(SimMath.cos(t.heading), SimMath.sin(t.heading))
            let offset = archetypes[Int(s.archetype)].radius + archetypes[Int(birth.unit)].radius + Simulation.dockGap
            let id = spawnUnit(archetype: birth.unit, owner: birth.owner, position: t.position + dir * offset,
                               heading: SimMath.atan2(dir.y, dir.x))
            if let rally { moveOrders.set(id, MoveOrder(target: rally)) }
            broods.withValue(birth.station) { $0.bred.append(id) }
            events.append(.unitProduced(id: id, by: birth.station, owner: birth.owner))
        }
    }
}
