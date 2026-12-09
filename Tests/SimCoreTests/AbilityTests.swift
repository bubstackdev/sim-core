import Testing
@testable import SimCore

private let gun = WeaponArchetype(delivery: .beam, damage: 40, range: 120, cooldown: 1)

private enum Ab {
    static let tractor: AbilityID = 0, shieldTransfer: AbilityID = 1, cloak: AbilityID = 2
    static let ionStrike: AbilityID = 3, overcharge: AbilityID = 4, nova: AbilityID = 5
}

private let abilityTable: [AbilityArchetype] = [
    AbilityArchetype(target: .enemy, range: 150, energy: 50, cooldown: 20, effects: [.tractor(duration: 6, pull: 20)]),
    AbilityArchetype(target: .friend, range: 150, energy: 30, cooldown: 10, effects: [.transferShields(amount: 80)]),
    AbilityArchetype(target: .caster, energy: 20, cooldown: 15, effects: [.cloak(duration: 20)]),
    AbilityArchetype(target: .enemy, range: 150, energy: 60, cooldown: 30,
                     effects: [.disableSubsystem(.shields, duration: 5), .damage(amount: 100, shieldMultiplier: 1, hullMultiplier: 1)]),
    AbilityArchetype(target: .caster, energy: 10, cooldown: 10, effects: [.modifyStat(.damage, factor: 2, duration: 5)]),
    AbilityArchetype(target: .point, range: 200, energy: 10, cooldown: 10,
                     effects: [.area(radius: 60, affects: .enemies, effects: [.damage(amount: 50, shieldMultiplier: 1, hullMultiplier: 1)])]),
]

/// 0 = armed caster with every ability, 1 = unarmed tough target, 2 = armed escort.
private let table: [UnitArchetype] = [
    UnitArchetype(maxSpeed: 50, acceleration: 50, turnRate: 3, radius: 8, hull: 1000, shields: 200, shieldRegen: 20,
                  weapons: [0], visualID: 0, abilities: [0, 1, 2, 3, 4, 5], maxEnergy: 200, energyRegen: 5, repairRate: 0.1),
    UnitArchetype(maxSpeed: 50, acceleration: 50, turnRate: 3, radius: 8, hull: 1000, shields: 200, shieldRegen: 20,
                  visualID: 1, repairRate: 0.1),
    UnitArchetype(maxSpeed: 50, acceleration: 50, turnRate: 3, radius: 8, hull: 1000, shields: 0,
                  weapons: [0], visualID: 2),
]

private func world() -> Simulation {
    Simulation(archetypes: table, weapons: [gun], abilities: abilityTable, seed: 3)
}

@discardableResult
private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) {
        sim.step()
        all += sim.events
    }
    return all
}

private func order(_ sim: inout Simulation, _ kind: CommandKind, player: PlayerID = 0) -> [SimEvent] {
    sim.schedule(Command(player: player, kind: kind), at: sim.tick)
    sim.step()
    return sim.events
}

@Suite struct Subsystems {
    @Test func hullHitsWearSubsystemsAndEnginesOfflineStopAShip() {
        var sim = world()
        let target = sim.spawnUnit(archetype: 1, owner: 1, position: .zero)
        for i in 0..<4 { sim.spawnUnit(archetype: 2, owner: 0, position: SIMD2(80, Float(i) * 20 - 30)) }
        run(&sim, seconds: 4)
        let u = sim.units[target]!
        #expect(u.subsystems.min() < 1)

        // Knock engines out directly and try to move.
        sim.units.withValue(target) { $0.subsystems[Subsystem.engines.rawValue] = 0.1 }
        let start = sim.transforms[target]!.position
        _ = order(&sim, .move(units: [target], target: SIMD2(-300, 0)), player: 1)
        run(&sim, seconds: 1)
        #expect(sim.unitView(target)!.offline[Subsystem.engines.rawValue])
        #expect(SimMath.length(sim.transforms[target]!.position - start) < 15) // only nudged by separation
    }

    @Test func aimedFireTradesHullForSubsystemDamage() {
        func play(aimed: Bool) -> Unit {
            var sim = world()
            let target = sim.spawnUnit(archetype: 1, owner: 1, position: .zero)
            sim.units.withValue(target) { $0.shields = 0 }
            let shooter = sim.spawnUnit(archetype: 2, owner: 0, position: SIMD2(80, 0), heading: SimMath.pi)
            let kind: CommandKind = aimed ? .attackSubsystem(units: [shooter], target: target, subsystem: .weapons)
                                          : .attack(units: [shooter], target: target)
            _ = order(&sim, kind)
            run(&sim, seconds: 3)
            return sim.units[target]!
        }
        let plain = play(aimed: false), aimed = play(aimed: true)
        #expect(aimed.hull > plain.hull)
        #expect(aimed.subsystems[Subsystem.weapons.rawValue] < plain.subsystems[Subsystem.weapons.rawValue])
    }

    @Test func engineeringRepairsAfterADelay() {
        var sim = world()
        let ship = sim.spawnUnit(archetype: 1, owner: 1, position: .zero)
        sim.units.withValue(ship) { $0.subsystems = SIMD4(0.1, 0.5, 1, 1); $0.lastSubsystemDamageTick = 0 }
        run(&sim, seconds: 3) // inside the delay
        #expect(sim.units[ship]!.subsystems.x < 0.11)
        run(&sim, seconds: 6)
        #expect(sim.units[ship]!.subsystems.x > 0.4)
    }
}

@Suite struct AbilityEffects {
    @Test func casterClosesToRangeThenCastsAndPays() {
        var sim = world()
        let caster = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let victim = sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(400, 0))
        let events = order(&sim, .useAbility(units: [caster], ability: Ab.tractor, target: .unit(victim)))
        #expect(!events.contains { if case .abilityUsed = $0 { return true } else { return false } })
        let later = run(&sim, seconds: 8)
        #expect(later.contains { if case .abilityUsed(caster, Ab.tractor, _) = $0 { return true } else { return false } })
        #expect(sim.units[caster]!.energy < 200)
        #expect(sim.abilityCooldowns[caster]!.remaining[0] > 0)
    }

    @Test func tractorHoldsAndDragsTheTarget() {
        var sim = world()
        let caster = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let victim = sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(140, 0))
        _ = order(&sim, .useAbility(units: [caster], ability: Ab.tractor, target: .unit(victim)))
        _ = order(&sim, .move(units: [victim], target: SIMD2(600, 0)), player: 1)
        run(&sim, seconds: 2)
        #expect(sim.units[victim]!.status.tractoredBy == caster)
        #expect(sim.transforms[victim]!.position.x < 140) // pulled in despite trying to flee
        run(&sim, seconds: 6)
        #expect(sim.units[victim]!.status.tractoredBy == nil)
    }

    @Test func shieldTransferMovesShieldsToAnAlly() {
        var sim = world()
        let caster = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let ally = sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(60, 0))
        sim.units.withValue(ally) { $0.shields = 20; $0.lastDamagedTick = 0 }
        sim.units.withValue(ally) { $0.lastDamagedTick = 1_000_000 } // keep regen out of the picture
        _ = order(&sim, .useAbility(units: [caster], ability: Ab.shieldTransfer, target: .unit(ally)))
        #expect(sim.units[ally]!.shields == 100)
        #expect(sim.units[caster]!.shields == 120)
    }

    @Test func cloakHidesFromAutoTargetingUntilTheShipFires() {
        var sim = world()
        let raider = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let escort = sim.spawnUnit(archetype: 2, owner: 1, position: SIMD2(80, 0))
        _ = order(&sim, .useAbility(units: [raider], ability: Ab.cloak, target: .none))
        #expect(sim.unitView(raider)!.cloaked)
        let quiet = run(&sim, seconds: 4)
        #expect(!quiet.contains { if case let .beamFired(s, _, _) = $0 { return s == escort } else { return false } })
        #expect(sim.units[raider]!.hull == 1000)
        // Ordering an attack breaks the cloak.
        let loud = order(&sim, .attack(units: [raider], target: escort)) + run(&sim, seconds: 3)
        #expect(loud.contains(.decloaked(unit: raider)))
        #expect(!sim.unitView(raider)!.cloaked)
    }

    @Test func ionStrikeTakesShieldsOfflineWithoutEmptyingThem() {
        var sim = world()
        let caster = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        // Outside gun range (120) but inside strike range (150): only the strike lands at first.
        let victim = sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(140, 0))
        sim.units.withValue(victim) { $0.shields = 150; $0.lastDamagedTick = 0 }
        _ = order(&sim, .useAbility(units: [caster], ability: Ab.ionStrike, target: .unit(victim)))
        #expect(sim.units[victim]!.hull == 900)                  // the strike went straight to the hull
        #expect(sim.units[victim]!.shields == 150)               // charge kept
        #expect(sim.unitView(victim)!.offline[Subsystem.shields.rawValue])
        let hullBefore = sim.units[victim]!.hull
        _ = order(&sim, .attack(units: [caster], target: victim))
        run(&sim, seconds: 3)
        #expect(sim.units[victim]!.shields == 150)               // no absorption, no regeneration
        #expect(sim.units[victim]!.hull < hullBefore)            // the caster's gun hits hull directly
        run(&sim, seconds: 2)
        #expect(!sim.unitView(victim)!.offline[Subsystem.shields.rawValue])
    }

    @Test func modifyStatDoublesDamageForItsDuration() {
        func damageDealt(boost: Bool) -> Float {
            var sim = world()
            let caster = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
            let victim = sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(100, 0))
            sim.units.withValue(victim) { $0.shields = 0 }
            if boost { _ = order(&sim, .useAbility(units: [caster], ability: Ab.overcharge, target: .none)) }
            _ = order(&sim, .attack(units: [caster], target: victim))
            run(&sim, seconds: 3)
            return 1000 - sim.units[victim]!.hull
        }
        #expect(damageDealt(boost: true) > damageDealt(boost: false) * 1.6)
    }

    @Test func areaDamageHitsOnlyEnemiesInTheRadius() {
        var sim = world()
        let caster = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        // Unarmed and unshielded, out of the caster's gun range.
        let near = sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(150, 0))
        let far = sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(150, 120))
        let friend = sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(150, -30))
        for id in [near, far, friend] { sim.units.withValue(id) { $0.shields = 0 } }
        _ = order(&sim, .useAbility(units: [caster], ability: Ab.nova, target: .point(SIMD2(150, 0))))
        #expect(sim.units[near]!.hull == 950)
        #expect(sim.units[far]!.hull == 1000)
        #expect(sim.units[friend]!.hull == 1000)
    }

    @Test func notEnoughEnergyWaits() {
        var sim = world()
        let caster = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let victim = sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(100, 0))
        sim.units.withValue(caster) { $0.energy = 10 }
        func cast(_ events: [SimEvent]) -> Bool {
            events.contains { if case .abilityUsed = $0 { return true } else { return false } }
        }
        #expect(!cast(order(&sim, .useAbility(units: [caster], ability: Ab.ionStrike, target: .unit(victim)))))
        #expect(!cast(run(&sim, seconds: 9)))  // 10 + 5/s × 9 s = 55 < 60
        #expect(cast(run(&sim, seconds: 2)))
    }

    @Test func abilityBattlesAreDeterministic() {
        func play() -> UInt64 {
            var sim = world()
            let a = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
            let b = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(200, 30))
            sim.schedule(Command(player: 0, kind: .useAbility(units: [a], ability: Ab.tractor, target: .unit(b))), at: 2)
            sim.schedule(Command(player: 1, kind: .useAbility(units: [b], ability: Ab.ionStrike, target: .unit(a))), at: 5)
            sim.schedule(Command(player: 0, kind: .attackSubsystem(units: [a], target: b, subsystem: .engines)), at: 9)
            for _ in 0..<600 { sim.step() }
            return sim.stateHash()
        }
        #expect(play() == play())
    }
}
