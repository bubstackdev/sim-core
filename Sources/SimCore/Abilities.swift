extension Simulation {
    /// A subsystem below this health is offline.
    static let offlineThreshold: Float = 0.2
    /// Subsystem damage per unit of hull fraction lost (a hit taking 10% hull costs 20% of a subsystem).
    static let subsystemSensitivity: Float = 2
    /// Aimed attacks: subsystem damage ×, hull damage ×.
    static let aimedSubsystemBonus: Float = 2.5
    static let aimedHullPenalty: Float = 0.6
    /// Seconds without subsystem damage before engineering starts repairs.
    static let repairDelay: Float = 4

    // MARK: Queries

    func isOffline(_ u: Unit, _ s: Subsystem) -> Bool {
        u.status.disabled[s.rawValue] > 0 || u.subsystems[s.rawValue] < Simulation.offlineThreshold
    }

    /// 0 when offline, otherwise scales from 0.5 (barely working) to 1 (intact).
    func subsystemFactor(_ u: Unit, _ s: Subsystem) -> Float {
        isOffline(u, s) ? 0 : 0.5 + 0.5 * u.subsystems[s.rawValue]
    }

    func statMultiplier(_ u: Unit, _ stat: ModifiableStat) -> Float {
        u.status.modifiers.reduce(1) { $1.stat == stat ? $0 * $1.factor : $0 }
    }

    /// Effective speed multiplier from engines, modifiers and tractor beams.
    func speedFactor(_ u: Unit) -> Float {
        if u.status.tractoredBy != nil { return 0 }
        let deployed = u.status.deflector.map { 1 - 0.36 * $0.openness } ?? 1
        return subsystemFactor(u, .engines) * statMultiplier(u, .speed) * deployed
    }

    /// Weapon range multiplier from sensors and modifiers (blind ships still see 60%).
    func rangeFactor(_ u: Unit) -> Float {
        (isOffline(u, .sensors) ? 0.6 : 0.8 + 0.2 * u.subsystems[Subsystem.sensors.rawValue]) * statMultiplier(u, .weaponRange)
    }

    func canCast(_ id: EntityID, slot: Int) -> Bool {
        guard let u = units[id], let cd = abilityCooldowns[id], slot < cd.remaining.count else { return false }
        let ability = abilities[Int(slotAbility(u, slot))]
        return cd.remaining[slot] <= 0 && u.energy >= ability.energy && meetsTechs(player: u.owner, ability.requiresTechs)
    }

    /// The ability in a unit's slot after the owner's research swaps.
    public func slotAbility(_ u: Unit, _ slot: Int) -> AbilityID {
        resolvedAbility(owner: u.owner, archetypes[Int(u.archetype)].abilities[slot])
    }

    func abilityRange(_ id: EntityID, slot: Int) -> Float {
        guard let u = units[id] else { return 0 }
        return abilities[Int(slotAbility(u, slot))].range
    }

    /// Where an ability order is aimed and how close the caster must be (edge distance for units).
    func abilityAim(_ order: AbilityOrder, caster: EntityID) -> (point: SIMD2<Float>, reach: Float)? {
        let range = abilityRange(caster, slot: order.slot)
        switch order.target {
        case .none: return nil
        case let .point(p): return (p, range)
        case let .unit(t):
            guard let tt = transforms[t], let tu = units[t] else { return nil }
            return (tt.position, range + archetypes[Int(tu.archetype)].radius)
        }
    }

    // MARK: Damage to subsystems

    mutating func damageSubsystems(_ u: inout Unit, id: EntityID, hullFraction: Float, weaponMultiplier: Float,
                                   aimed: Subsystem?) {
        guard hullFraction > 0 else { return }
        let target = aimed ?? Subsystem(rawValue: Int(rng.next() % 4))!
        let amount = hullFraction * Simulation.subsystemSensitivity * weaponMultiplier
            * (aimed != nil ? Simulation.aimedSubsystemBonus : 1)
        let wasOffline = u.subsystems[target.rawValue] < Simulation.offlineThreshold
        u.subsystems[target.rawValue] = max(0, u.subsystems[target.rawValue] - amount)
        u.lastSubsystemDamageTick = tick
        if !wasOffline && u.subsystems[target.rawValue] < Simulation.offlineThreshold {
            events.append(.subsystemOffline(unit: id, subsystem: target))
        }
    }

    // MARK: Systems

    /// Cooldowns, energy, casting.
    mutating func abilitySystem() {
        let dt = Simulation.dt
        for d in 0..<abilityCooldowns.count {
            abilityCooldowns.withValue(at: d) { cd in
                for i in cd.remaining.indices { cd.remaining[i] = max(0, cd.remaining[i] - dt) }
            }
        }
        for d in 0..<units.count {
            let a = archetypes[Int(units.values[d].archetype)]
            guard a.maxEnergy > 0 else { continue }
            units.withValue(at: d) { $0.energy = min(a.maxEnergy, $0.energy + a.energyRegen * dt) }
        }

        var done: [EntityID] = []
        for d in 0..<abilityOrders.count {
            let id = abilityOrders.entities[d]
            let order = abilityOrders.values[d]
            guard let u = units[id], let t = transforms[id] else { done.append(id); continue }
            let abilityID = slotAbility(u, order.slot)
            let ability = abilities[Int(abilityID)]
            // Recheck assimilation while closing in, before spending energy or starting the cooldown.
            if let threshold = ability.assimilationThreshold {
                guard u.hull > 0, !hulks.has(id) else { done.append(id); continue }
                guard case let .unit(target) = order.target else { done.append(id); continue }
                if let failure = assimilationTargetBlocker(player: u.owner, target: target, threshold: threshold) {
                    reject(u.owner, .assimilation(failure))
                    done.append(id)
                    continue
                }
            } else if case let .unit(target) = order.target {
                guard let tu = units[target] else { done.append(id); continue }
                let hostile = self.hostile(tu.owner, u.owner)
                if (ability.target == .enemy && (!hostile || tu.status.isCloaked || !canSee(u.owner, target))) || (ability.target == .friend && !allied(tu.owner, u.owner)) {
                    done.append(id)
                    continue
                }
            }
            if ability.target != .caster {
                guard let aim = abilityAim(order, caster: id) else { done.append(id); continue }
                if SimMath.length(aim.point - t.position) > aim.reach { continue } // still closing in
            }
            guard canCast(id, slot: order.slot) else { continue } // wait for cooldown/energy
            cast(abilityID, slot: order.slot, caster: id, target: order.target)
            done.append(id)
        }
        for id in done { abilityOrders.remove(id) }
    }

    private mutating func cast(_ abilityID: AbilityID, slot: Int, caster: EntityID, target: AbilityTarget) {
        let ability = abilities[Int(abilityID)]
        units.withValue(caster) { $0.energy -= ability.energy }
        abilityCooldowns.withValue(caster) { $0.remaining[slot] = ability.cooldown }
        // Using an ability reveals a cloaked ship (cloaking itself excepted).
        if !ability.effects.contains(where: { if case .cloak = $0 { return true } else { return false } }) {
            decloak(caster)
        }
        let resolved: AbilityTarget = ability.target == .caster ? .unit(caster) : target
        for effect in ability.effects { apply(effect, caster: caster, target: resolved) }
        events.append(.abilityUsed(caster: caster, ability: abilityID, target: resolved))
    }

    mutating func decloak(_ id: EntityID) {
        guard units[id]?.status.isCloaked == true else { return }
        units.withValue(id) { $0.status.cloakRemaining = 0 }
        events.append(.decloaked(unit: id))
    }

    mutating func apply(_ effect: Effect, caster: EntityID, target: AbilityTarget, owner forcedOwner: PlayerID? = nil) {
        let targetID: EntityID? = { if case let .unit(t) = target { return t } else { return nil } }()
        switch effect {
        case let .damage(amount, shieldMultiplier, hullMultiplier):
            guard let t = targetID else { return }
            dealDamage(to: t, amount: amount, shieldMultiplier: shieldMultiplier, hullMultiplier: hullMultiplier,
                       subsystemMultiplier: 1, aimed: nil, from: transforms[caster]?.position ?? .zero, weapon: nil)

        case let .modifyStat(stat, factor, duration):
            guard let t = targetID else { return }
            units.withValue(t) { $0.status.modifiers.append(StatModifier(stat: stat, factor: factor, remaining: duration)) }

        case let .disableSubsystem(subsystem, duration):
            guard let t = targetID, var u = units[t] else { return }
            let wasOffline = isOffline(u, subsystem)
            u.status.disabled[subsystem.rawValue] = max(u.status.disabled[subsystem.rawValue], duration)
            units[t] = u
            if !wasOffline { events.append(.subsystemOffline(unit: t, subsystem: subsystem)) }

        case let .transferShields(amount):
            guard let t = targetID, t != caster, var from = units[caster], var to = units[t] else { return }
            let room = maxShields(t, to) - to.shields
            let moved = max(0, min(amount, from.shields, room))
            from.shields -= moved
            to.shields += moved
            units[caster] = from
            units[t] = to

        case let .tractor(duration, pull):
            guard let t = targetID, t != caster, !archetypes[Int(units[t]?.archetype ?? 0)].isStructure else { return }
            units.withValue(t) {
                $0.status.tractoredBy = caster
                $0.status.tractorRemaining = duration
                $0.status.tractorPull = pull
            }

        case let .cloak(duration):
            guard let t = targetID else { return }
            units.withValue(t) { $0.status.cloakRemaining = max($0.status.cloakRemaining, duration) }
            // Enemies lose their lock.
            let owner = units[t]?.owner
            let hunters = (0..<attackOrders.count).filter {
                attackOrders.values[$0].target == t && units[attackOrders.entities[$0]].map { hostile($0.owner, owner ?? 0) } ?? false
            }.map { attackOrders.entities[$0] }
            for h in hunters { attackOrders.remove(h) }

        case let .deflector(duration, capacity, halfLength, offset):
            guard case let .point(point) = target, let t = transforms[caster] else { return }
            let port = SIMD2(-SimMath.sin(t.heading), SimMath.cos(t.heading))
            let side: Float = ((point - t.position) * port).sum() >= 0 ? 1 : -1
            units.withValue(caster) {
                $0.status.deflector = DeflectorScreen(side: side, remaining: duration, duration: duration,
                                                     charge: capacity, capacity: capacity, halfLength: halfLength, offset: offset)
            }

        case let .repair(amount):
            guard let t = targetID, var u = units[t] else { return }
            u.hull = min(maxHull(t, u), u.hull + amount)
            units[t] = u

        case .refillHangar:
            refillHangar(caster)

        case let .ping(radius, duration, bloom):
            startPing(caster: caster, radius: radius, duration: duration, bloom: bloom)

        case let .decoys(count, duration, speed, signature):
            let point: SIMD2<Float>
            switch target {
            case let .point(p): point = p
            case let .unit(t): point = transforms[t]?.position ?? .zero
            case .none: point = transforms[caster]?.position ?? .zero
            }
            spawnDecoys(caster: caster, at: point, count: count, duration: duration, speed: speed, signature: signature)

        case let .charge(speed, duration, impact, selfDamage, stun, boards):
            guard let t = targetID, t != caster, units[t] != nil, units[caster] != nil,
                  !archetypes[Int(units[caster]!.archetype)].isStructure else { return }
            moveOrders.remove(caster)
            charges.set(caster, Charge(target: t, remaining: duration, speed: speed, impact: impact,
                                       selfDamage: selfDamage, stun: stun, boards: boards))

        case let .restoreShields(amount):
            guard let t = targetID, var u = units[t] else { return }
            u.shields = min(maxShields(t, u), u.shields + amount)
            units[t] = u

        case let .assimilate(threshold, seconds):
            guard let t = targetID, canAssimilate(caster, t, threshold: threshold) else { return }
            let range = units[caster].map { u in abilities[Int(abilityOrders[caster].map { slotAbility(u, $0.slot) } ?? 0)].range } ?? 150
            channels.set(caster, Channel(target: t, remaining: seconds, threshold: threshold, range: max(range, 150)))

        case let .delayed(seconds, radius, effects):
            let point: SIMD2<Float>
            switch target {
            case let .point(p): point = p
            case let .unit(t): point = transforms[t]?.position ?? .zero
            case .none: point = transforms[caster]?.position ?? .zero
            }
            guard let owner = forcedOwner ?? units[caster]?.owner else { return }
            strikes.append(PendingStrike(due: tick + UInt64(seconds * Float(Simulation.ticksPerSecond)), caster: caster,
                                         owner: owner, point: point, radius: radius, effects: effects))
            events.append(.strikeIncoming(owner: owner, at: point, radius: radius, seconds: seconds))

        case let .area(radius, affects, effects):
            let center: SIMD2<Float>
            switch target {
            case let .point(p): center = p
            case let .unit(t): center = transforms[t]?.position ?? .zero
            case .none: center = transforms[caster]?.position ?? .zero
            }
            guard let owner = forcedOwner ?? units[caster]?.owner else { return }
            var hit: [EntityID] = []
            grid.query(center: center, radius: radius) { e, _ in
                let enemy = hostile(e.owner, owner)
                switch affects {
                case .enemies: if enemy { hit.append(e.id) }
                case .friends: if !enemy { hit.append(e.id) }
                case .all: hit.append(e.id)
                }
            }
            for id in hit.sorted() {
                for nested in effects { apply(nested, caster: caster, target: .unit(id), owner: owner) }
            }
        }
    }

    /// Lands delayed strikes that are due (even if the caster is gone).
    mutating func strikeSystem() {
        guard !strikes.isEmpty else { return }
        let due = strikes.filter { $0.due <= tick }
        strikes.removeAll { $0.due <= tick }
        for s in due {
            for e in s.effects { apply(e, caster: s.caster, target: .point(s.point), owner: s.owner) }
            events.append(.strikeLanded(owner: s.owner, at: s.point, radius: s.radius))
        }
    }

    /// Ticks timed statuses, keeps disabled shields down, repairs subsystems.
    mutating func statusSystem() {
        let dt = Simulation.dt
        let repairDelayTicks = UInt64(Simulation.repairDelay * Float(Simulation.ticksPerSecond))
        var decloaked: [EntityID] = []
        for d in 0..<units.count {
            let id = units.entities[d]
            let a = archetypes[Int(units.values[d].archetype)]
            let before = units.values[d]
            units.withValue(at: d) { u in
                if !u.status.modifiers.isEmpty {
                    for i in u.status.modifiers.indices { u.status.modifiers[i].remaining -= dt }
                    u.status.modifiers.removeAll { $0.remaining <= 0 }
                }
                u.status.disabled = pointwiseMax(u.status.disabled - dt, .zero)
                if u.status.tractorRemaining > 0 {
                    u.status.tractorRemaining -= dt
                    if u.status.tractorRemaining <= 0 { u.status.tractoredBy = nil }
                }
                if u.status.cloakRemaining > 0 {
                    u.status.cloakRemaining -= dt
                    if u.status.cloakRemaining <= 0 { u.status.cloakRemaining = 0; decloaked.append(id) }
                }
                if var shield = u.status.deflector {
                    shield.remaining -= dt
                    u.status.deflector = shield.remaining > 0 ? shield : nil
                }
                if tick >= u.lastSubsystemDamageTick + repairDelayTicks, u.subsystems.min() < 1 {
                    u.subsystems = pointwiseMin(u.subsystems + a.repairRate * dt, SIMD4(repeating: 1))
                }
            }
            if !a.isStructure && driveBankRestored(before: before, after: units.values[d]) {
                events.append(.enginesRestored(unit: id))
            }
            if let by = units.values[d].status.tractoredBy, units[by] == nil {
                units.withValue(at: d) { $0.status.tractoredBy = nil; $0.status.tractorRemaining = 0 }
            }
        }
        for id in decloaked { events.append(.decloaked(unit: id)) }
    }
}
