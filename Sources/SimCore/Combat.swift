extension Simulation {
    /// Homing projectiles turn at most this fast (radians / second).
    static let projectileTurnRate: Float = 2.5

    // MARK: Weapons

    mutating func weaponSystem() {
        let dt = Simulation.dt
        let deflectors = activeDeflectors()
        for d in 0..<armaments.count {
            let id = armaments.entities[d]
            guard var unit = units[id], let t = transforms[id], !constructions.has(id), !hulks.has(id) else { continue }
            let a = archetypes[Int(unit.archetype)]
            var armament = armaments.values[d]
            let fireRate = subsystemFactor(unit, .weapons) * statMultiplier(unit, .fireRate) * crewFactor(unit)
            guard fireRate > 0 else { continue } // weapons offline: nothing fires or reloads
            let rangeScale = rangeFactor(unit) * zoneRange(at: t.position)
            let maxRange = (a.weapons.map { weapons[Int($0)].range * techRange(unit.owner, unit.archetype, $0) }.max() ?? 0)
                * rangeScale
            let order = attackOrders[id]
            let swarm = craftDoctrine(for: id) == .swarm
            // A cloaked ship only fires on explicit orders (and decloaks to do it).
            let cloaked = unit.status.isCloaked

            // Artillery: nothing inside every weapon's dead zone is worth picking as the primary.
            let deadZone = deadZone(a)

            // Primary target: explicit attack order, else keep or re-acquire an auto target.
            var primary = order?.target
            if primary == nil && !cloaked {
                if let current = unit.autoTarget, isValidTarget(current, for: unit.owner),
                   case let edge = edgeDistance(from: t.position, to: current), edge <= maxRange, edge >= deadZone {
                    primary = current
                } else {
                    primary = nearestTarget(from: t, owner: unit.owner, within: maxRange, minRange: deadZone)
                }
                unit.autoTarget = primary
            }

            for m in armament.mounts.indices {
                armament.mounts[m].cooldown = max(0, armament.mounts[m].cooldown - dt * fireRate)
                guard armament.mounts[m].cooldown == 0 else { continue }
                // Motes wait for the next shared firing beat, including after reacquiring a target.
                if swarm && tick % UInt64(2 * Simulation.ticksPerSecond) >= 3 { continue }
                let weaponID = armament.mounts[m].weapon
                let w = weapons[Int(weaponID)]
                let range = w.range * rangeScale * techRange(unit.owner, unit.archetype, weaponID)

                // Prefer the primary; otherwise take any enemy this mount can reach.
                var target: EntityID?
                let facing = armament.mounts[m].facing
                var scale = statMultiplier(unit, .damage) * techDamage(unit.owner, unit.archetype, weaponID)
                if w.pointDefense {
                    // Point defence: projectiles, then decoys, then small craft; ships last, at reduced effect.
                    guard !cloaked else { continue }
                    switch pointDefenseTarget(from: t, owner: unit.owner, weapon: w, range: range, facing: facing,
                                              primary: primary) {
                    case let .projectile(index):
                        intercept(index, by: id)
                    case let .decoy(index):
                        shootDecoy(index, by: id)
                    case let .unit(victim, small):
                        target = victim
                        if !small { scale *= Simulation.pointDefenseShipFactor }
                    case nil:
                        continue
                    }
                    if target == nil {
                        armament.mounts[m].cooldown = w.cooldown
                        unit.firedTick = tick
                        continue
                    }
                } else if let p = primary, canEngage(p, from: t, owner: unit.owner, weapon: w, range: range, facing: facing) {
                    target = p
                } else if !cloaked && !(swarm && order != nil) {
                    target = nearestTarget(from: t, owner: unit.owner, within: range, minRange: w.minRange,
                                           arc: w.arc, facing: facing)
                }
                guard let target else { continue }

                if unit.status.isCloaked {
                    unit.status.cloakRemaining = 0
                    events.append(.decloaked(unit: id))
                }
                armament.mounts[m].cooldown = w.cooldown
                unit.firedTick = tick
                let aimed = order?.target == target ? order?.subsystem : nil
                fire(weaponID, w, from: id, at: target, shooter: t, owner: unit.owner, scale: scale, aimed: aimed,
                     deflectors: deflectors)
            }

            armaments.withValue(at: d) { $0 = armament }
            units.withValue(id) {
                $0.autoTarget = unit.autoTarget
                $0.status.cloakRemaining = unit.status.cloakRemaining
                $0.firedTick = unit.firedTick
            }
        }
    }

    /// The nearest valid enemy within `range` of `t`, outside `minRange` (edge distance) and inside the firing arc.
    /// Non-mutating on purpose: a filter closure written inside the mutating `weaponSystem` captured `self` there,
    /// and the optimizer could copy the whole simulation for every candidate it tested (10x the step in big battles).
    func nearestTarget(from t: Transform, owner: PlayerID, within range: Float, minRange: Float = 0,
                       arc: Float = SimMath.twoPi, facing: Float = 0) -> EntityID? {
        grid.nearest(to: t.position, within: range) { e in
            isValidTarget(e.id, for: owner) && (arc >= SimMath.twoPi || inArc(t, e.position, arc, facing: facing))
                && (minRange == 0 || SimMath.length(e.position - t.position) - e.radius >= minRange)
        }?.id
    }

    func isValidTarget(_ id: EntityID, for owner: PlayerID) -> Bool {
        guard let u = units[id] else { return false }
        return hostile(u.owner, owner) && u.hull > 0 && !u.status.isCloaked && !hulks.has(id) && canSee(owner, id)
    }

    func edgeDistance(from p: SIMD2<Float>, to id: EntityID) -> Float {
        guard let t = transforms[id], let u = units[id] else { return .infinity }
        return SimMath.length(t.position - p) - archetypes[Int(u.archetype)].radius
    }

    private func canEngage(_ target: EntityID, from t: Transform, owner: PlayerID, weapon w: WeaponArchetype,
                           range: Float, facing: Float = 0) -> Bool {
        guard isValidTarget(target, for: owner), let tt = transforms[target] else { return false }
        let edge = edgeDistance(from: t.position, to: target)
        return edge <= range && edge >= w.minRange && inArc(t, tt.position, w.arc, facing: facing)
    }

    func inArc(_ t: Transform, _ point: SIMD2<Float>, _ arc: Float, facing: Float = 0) -> Bool {
        if arc >= SimMath.twoPi { return true }
        let to = point - t.position
        let bearing = SimMath.wrapAngle(SimMath.atan2(to.y, to.x) - t.heading - facing)
        return abs(bearing) <= arc / 2
    }

    private mutating func fire(_ weaponID: WeaponID, _ w: WeaponArchetype, from shooter: EntityID,
                               at target: EntityID, shooter t: Transform, owner: PlayerID,
                               scale: Float, aimed: Subsystem?, deflectors: [EntityID]) {
        switch w.delivery {
        case .beam:
            if !deflectors.isEmpty, let center = transforms[target]?.position, let victim = units[target] {
                let ray = center - t.position
                let length = SimMath.length(ray)
                let radius = archetypes[Int(victim.archetype)].radius
                let end = t.position + ray * max(0, 1 - radius / max(length, 0.001))
                if interceptShot(from: t.position, to: end, by: owner, weapon: weaponID,
                                 damage: w.damage * scale, beamSource: shooter, shields: deflectors) { return }
            }
            events.append(.beamFired(shooter: shooter, target: target, weapon: weaponID))
            applyDamage(to: target, weapon: weaponID, from: t.position, scale: scale, aimed: aimed)
        case let .projectile(speed):
            guard let tt = transforms[target] else { return }
            let radius = archetypes[Int(units[shooter]!.archetype)].radius
            let forward = SIMD2<Float>(SimMath.cos(t.heading), SimMath.sin(t.heading))
            let origin = t.position + forward * radius * 0.6
            let to = tt.position - origin
            let len = SimMath.length(to)
            let dir = len > 0 ? to / len : forward
            let id = nextProjectileID
            nextProjectileID &+= 1
            projectiles.append(Projectile(
                id: id, owner: owner, shooter: shooter, target: target, weapon: weaponID,
                position: origin, previousPosition: origin, velocity: dir * speed,
                timeToLive: w.range * 1.6 / speed + 0.5, damageScale: scale, subsystem: aimed))
            events.append(.projectileLaunched(id: id, shooter: shooter, weapon: weaponID))
        }
    }

    // MARK: Projectiles

    mutating func projectileSystem() {
        let dt = Simulation.dt
        let deflectors = projectiles.isEmpty ? [] : activeDeflectors()
        var survivors: [Projectile] = []
        survivors.reserveCapacity(projectiles.count)
        for var p in projectiles {
            p.timeToLive -= dt
            let speed = SimMath.length(p.velocity)

            if let tt = transforms[p.target], let victim = units[p.target] {
                // Home in with a limited turn rate.
                let to = tt.position - p.position
                let current = SimMath.atan2(p.velocity.y, p.velocity.x)
                let desired = SimMath.atan2(to.y, to.x)
                let maxTurn = Simulation.projectileTurnRate * dt
                let heading = current + SimMath.clamp(SimMath.wrapAngle(desired - current), -maxTurn, maxTurn)
                p.velocity = SIMD2(SimMath.cos(heading), SimMath.sin(heading)) * speed

                // Swept hit test against the target circle over this tick's travel.
                let radius = archetypes[Int(victim.archetype)].radius
                let start = p.position
                let step = p.velocity * dt
                let lengthSquared = (step * step).sum()
                let along = lengthSquared > 0 ? SimMath.clamp(((tt.position - start) * step).sum() / lengthSquared, 0, 1) : 0
                let closest = start + step * along
                let gap = SimMath.length(tt.position - closest)
                if gap <= radius {
                    if !deflectors.isEmpty {
                        let chord = max(0, radius * radius - gap * gap).squareRoot()
                        let entry = max(0, along - chord / max(0.001, speed * dt))
                        if interceptShot(from: start, to: start + step * entry, by: p.owner, weapon: p.weapon,
                                         damage: weapons[Int(p.weapon)].damage * p.damageScale, shields: deflectors) {
                            events.append(.projectileExpired(id: p.id))
                            continue
                        }
                    }
                    p.position = closest
                    applyDamage(to: p.target, weapon: p.weapon, from: start, scale: p.damageScale, aimed: p.subsystem)
                    continue
                }
            }

            if !deflectors.isEmpty,
               interceptShot(from: p.position, to: p.position + p.velocity * dt, by: p.owner, weapon: p.weapon,
                             damage: weapons[Int(p.weapon)].damage * p.damageScale, shields: deflectors) {
                events.append(.projectileExpired(id: p.id))
                continue
            }
            p.position += p.velocity * dt
            if p.timeToLive > 0 {
                survivors.append(p)
            } else {
                events.append(.projectileExpired(id: p.id))
            }
        }
        projectiles = survivors
    }

    // MARK: Damage

    /// Debug screenshot scenarios can stage a hit without changing the combat rules.
    public mutating func scriptWeaponHit(_ target: EntityID, weapon: WeaponID, from origin: SIMD2<Float>,
                                         scale: Float, aimed: Subsystem?) {
        applyDamage(to: target, weapon: weapon, from: origin, scale: scale, aimed: aimed)
    }

    /// Time a scripted unit's opening volley using its existing mount cooldowns.
    public mutating func scriptSetOpeningCooldown(_ id: EntityID, seconds: Float) {
        guard var armament = armaments[id] else { return }
        for index in armament.mounts.indices {
            armament.mounts[index].cooldown = max(0, seconds)
        }
        armaments[id] = armament
    }

    /// A weapon hit: the shooter's damage modifiers and aimed subsystem are carried in.
    mutating func applyDamage(to target: EntityID, weapon weaponID: WeaponID, from origin: SIMD2<Float>,
                              scale: Float = 1, aimed: Subsystem? = nil) {
        let w = weapons[Int(weaponID)]
        let structure = units[target].map { archetypes[Int($0.archetype)].isStructure } ?? false
        dealDamage(to: target, amount: w.damage * scale * (structure ? w.structureMultiplier : 1), shieldMultiplier: w.shieldMultiplier,
                   hullMultiplier: w.hullMultiplier, subsystemMultiplier: w.subsystemMultiplier,
                   aimed: aimed, from: origin, weapon: weaponID)
    }

    /// Shields absorb first (scaled by the shield multiplier); damage that gets past them hits the
    /// hull (scaled by the hull multiplier) and wears down a subsystem. `weapon` nil = ability damage
    /// (no hit event; the ability's own event drives the VFX).
    mutating func dealDamage(to target: EntityID, amount: Float, shieldMultiplier: Float, hullMultiplier: Float,
                             subsystemMultiplier: Float, aimed: Subsystem?, from origin: SIMD2<Float>, weapon: WeaponID?) {
        guard var u = units[target], let tt = transforms[target] else { return }
        let a = archetypes[Int(u.archetype)]
        let kind: DamageKind = weapon.map { if case .beam = weapons[Int($0)].delivery { return .beam } else { return .projectile } } ?? .special
        let amount = adapt(&u, amount: amount * statMultiplier(u, .damageTaken), kind: kind)

        var absorbed = false
        var remaining: Float = 1 // fraction of the shot still to apply
        // Offline shields (disabled or damaged out) keep their charge but absorb nothing.
        if u.shields > 0 && !isOffline(u, .shields) {
            let shieldDamage = amount * shieldMultiplier
            absorbed = true
            if u.shields >= shieldDamage {
                u.shields -= shieldDamage
                remaining = 0
            } else {
                remaining = (shieldDamage - u.shields) / shieldDamage
                u.shields = 0
            }
        }
        if remaining > 0 {
            let hullDamage = amount * hullMultiplier * remaining * (aimed != nil ? Simulation.aimedHullPenalty : 1)
            u.hull -= hullDamage
            crewCasualties(&u, id: target, hullDamage: hullDamage)
            if !a.isStructure {
                damageSubsystems(&u, id: target, hullFraction: hullDamage / a.hull, weaponMultiplier: subsystemMultiplier,
                                 aimed: aimed)
            }
        }
        u.lastDamagedTick = tick

        if let weapon {
            let toOrigin = origin - tt.position
            let len = SimMath.length(toOrigin)
            let impact = tt.position + (len > 0 ? toOrigin / len : .zero) * a.radius
            events.append(.hit(target: target, weapon: weapon, at: impact, shieldsAbsorbed: absorbed && remaining == 0))
        }

        if u.hull <= 0 {
            u.hull = 0
            if !pendingDeaths.contains(target) { pendingDeaths.append(target) }
        }
        units[target] = u
    }

    mutating func shieldSystem() {
        let delayTicks = UInt64(Simulation.shieldRegenDelay * Float(Simulation.ticksPerSecond))
        for d in 0..<units.count {
            var u = units.values[d]
            let inDrain = transforms[units.entities[d]].flatMap { nebula(at: $0.position) }.map { $0.shieldDrain > 0 } ?? false
            let id = units.entities[d]
            let cap = maxShields(id, u)
            guard !inDrain, !constructions.has(id), u.shields < cap, u.hull > 0, tick >= u.lastDamagedTick + delayTicks else { continue }
            let zone = transforms[id].flatMap { t in nebula(at: t.position).map { $0.scaled($0.shieldRegenMultiplier, at: t.position) } } ?? 1
            let rate = shieldRegenRate(id, u) * (isOffline(u, .shields) ? 0 : u.subsystems[Subsystem.shields.rawValue])
                * statMultiplier(u, .shieldRegen) * zone
            u.shields = min(cap, u.shields + rate * Simulation.dt)
            units.withValue(at: d) { $0 = u }
        }
    }

    mutating func resolveDeaths() {
        guard !pendingDeaths.isEmpty else { return }
        var lostDoctrine: Set<PlayerID> = []
        for id in pendingDeaths.sorted() {
            let transit = transits[id]
            guard let u = units[id], let t = transforms[id] ?? transit?.entry else { continue }
            if transit != nil { restoreTransitWing(of: id, at: t, includingVisible: false) }
            if !archetypes[Int(u.archetype)].doctrine.isEmpty && !constructions.has(id) { lostDoctrine.insert(u.owner) }
            if quietRemovals.contains(id) {
                quietRemovals.remove(id) // sacrificed: taken apart, not destroyed
            } else {
                var flight: ShipDeath?
                if !archetypes[Int(u.archetype)].isStructure {
                    let prior = previousTransforms[id] ?? t
                    let turnRate = SimMath.wrapAngle(t.heading - prior.heading) / Self.dt
                    let pose = WreckPose(unit: id, owner: u.owner, heading: t.heading, altitude: t.altitude,
                                         bank: max(-0.45, min(0.45, -turnRate * 0.35)),
                                         createdTick: tick, forwardSpeed: motions[id]?.speed)
                    let wreck = spawnWreck(of: u, transform: t, pose: pose)
                    let velocity = transit == nil ? (t.position - prior.position) / Self.dt : .zero
                    flight = ShipDeath(pose: pose, velocity: velocity, salvage: wreck)
                }
                events.append(.destroyed(id: id, archetype: u.archetype, owner: u.owner, at: t.position, flight: flight))
            }
            sacrifices.remove(id)
            hulks.remove(id)
            boardOrders.remove(id)
            boardings.remove(id)
            scanOrders.remove(id)
            stances.remove(id)
            hangars.remove(id)
            crafts.remove(id)
            transitOrders.remove(id)
            transits.remove(id)
            loseAssimilationCaster(id, owner: u.owner)
            broods.remove(id)
            ferries.remove(id)
            charges.remove(id)
            devourOrders.remove(id)
            transforms.remove(id)
            previousTransforms.remove(id)
            motions.remove(id)
            units.remove(id)
            moveOrders.remove(id)
            attackOrders.remove(id)
            armaments.remove(id)
            miners.remove(id)
            constructions.remove(id)
            buildOrders.remove(id)
            productionQueues.remove(id)
            abilityOrders.remove(id)
            abilityCooldowns.remove(id)
            stationUpgrades.remove(id)
            entities.destroy(id)
        }
        pendingDeaths.removeAll()
        for p in lostDoctrine.sorted() { refreshModifiers(p) }
        rebuildGrid()
        checkElimination()
    }

    /// Whether a surviving unit counts toward keeping its owner in the match.
    public func countsTowardSurvival(_ id: EntityID) -> Bool {
        guard let unit = units[id], !hulks.has(id) else { return false }
        let archetype = archetypes[Int(unit.archetype)]
        return archetype.isStructure || !archetype.builds.isEmpty
    }

    /// A player is out when they have no stations, constructors, or mobile production.
    mutating func checkElimination() {
        var alive = Array(repeating: false, count: eliminated.count)
        for d in 0..<units.count {
            let u = units.values[d]
            guard Int(u.owner) < alive.count, !alive[Int(u.owner)] else { continue }
            if countsTowardSurvival(units.entities[d]) {
                alive[Int(u.owner)] = true
            }
        }
        for p in eliminated.indices where !eliminated[p] && !alive[p] {
            eliminated[p] = true
            events.append(.playerEliminated(player: PlayerID(p)))
        }
    }
}
