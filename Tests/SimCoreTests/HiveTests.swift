import Testing
@testable import SimCore

private let barb = WeaponArchetype(delivery: .projectile(speed: 400), damage: 20, range: 150, cooldown: 1)
private let ray = WeaponArchetype(delivery: .beam, damage: 20, range: 150, cooldown: 1)

private enum A { static let hiveShip: ArchetypeID = 0, prey: ArchetypeID = 1, pool: ArchetypeID = 2, mote: ArchetypeID = 3, capital: ArchetypeID = 4 }

private let archetypes: [UnitArchetype] = [
    UnitArchetype(maxSpeed: 30, acceleration: 30, turnRate: 3, radius: 10, hull: 1000, shields: 0, visualID: 0,
                  abilities: [0], maxEnergy: 100, adaptiveMax: 0.4, hullRegen: 20),
    UnitArchetype(maxSpeed: 30, acceleration: 30, turnRate: 3, radius: 8, hull: 400, shields: 0, weapons: [1], visualID: 1),
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 2000, shields: 0, visualID: 2,
                  isStructure: true, breeds: BreedSpec(unit: A.mote, interval: 10, cap: 2)),
    UnitArchetype(maxSpeed: 60, acceleration: 60, turnRate: 5, radius: 4, hull: 100, shields: 0, visualID: 3),
    UnitArchetype(maxSpeed: 20, acceleration: 20, turnRate: 1, radius: 30, hull: 5000, shields: 0, visualID: 4, limitGroup: 0),
]
private let abilities = [AbilityArchetype(target: .enemy, range: 150, energy: 30, cooldown: 30,
                                         effects: [.assimilate(threshold: 0.25, seconds: 5)])]

private func world() -> Simulation {
    Simulation(archetypes: archetypes, weapons: [barb, ray], abilities: abilities, seed: 3)
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

@Suite struct HiveTests {
    @Test func assimilationTakesACrippledShipAfterTheChannel() {
        var sim = world()
        let hive = sim.spawnUnit(archetype: A.hiveShip, owner: 0, position: .zero)
        let prey = sim.spawnUnit(archetype: A.prey, owner: 1, position: SIMD2(100, 0))
        sim.units.withValue(prey) { $0.hull = 80 } // 20%
        sim.armaments.remove(prey)                 // keep it from shooting back during the test
        sim.schedule(Command(player: 0, kind: .useAbility(units: [hive], ability: 0, target: .unit(prey))), at: 0)
        _ = run(&sim, seconds: 3)
        #expect(sim.units[prey]!.owner == 1)
        #expect(sim.channel(of: hive) != nil)
        let events = run(&sim, seconds: 3)
        #expect(sim.units[prey]!.owner == 0)
        #expect(events.contains(.assimilated(unit: prey, by: 0, from: 1)))
    }

    @Test func assimilationNeedsACrippledNonCapitalTarget() {
        var sim = world()
        let hive = sim.spawnUnit(archetype: A.hiveShip, owner: 0, position: .zero)
        let healthy = sim.spawnUnit(archetype: A.prey, owner: 1, position: SIMD2(100, 0))
        let capital = sim.spawnUnit(archetype: A.capital, owner: 1, position: SIMD2(-100, 0))
        sim.units.withValue(capital) { $0.hull = 100 }
        #expect(!sim.canAssimilate(hive, healthy, threshold: 0.25))
        #expect(!sim.canAssimilate(hive, capital, threshold: 0.25))
        // A channel breaks if the target is repaired above the threshold.
        sim.units.withValue(healthy) { $0.hull = 50 }
        sim.armaments.remove(healthy)
        sim.schedule(Command(player: 0, kind: .useAbility(units: [hive], ability: 0, target: .unit(healthy))), at: 0)
        _ = run(&sim, seconds: 1)
        #expect(sim.channel(of: hive) != nil)
        sim.units.withValue(healthy) { $0.hull = 400 }
        let events = run(&sim, seconds: 6)
        #expect(sim.units[healthy]!.owner == 1)
        #expect(events.contains(.assimilationInterrupted(player: 0, reason: .hullTooHigh(threshold: 0.25))))
    }

    @Test func ineligibleAssimilationDoesNotSpendEnergyOrStartCooldown() {
        var sim = world()
        let hive = sim.spawnUnit(archetype: A.hiveShip, owner: 0, position: .zero)
        let prey = sim.spawnUnit(archetype: A.prey, owner: 1, position: SIMD2(100, 0))
        sim.schedule(Command(player: 0, kind: .useAbility(units: [hive], ability: 0, target: .unit(prey))), at: 0)
        let events = run(&sim, seconds: 1)
        #expect(events.contains(.commandRejected(player: 0, reason: .assimilation(.hullTooHigh(threshold: 0.25)))))
        #expect(!events.contains(.abilityUsed(caster: hive, ability: 0, target: .unit(prey))))
        #expect(sim.units[hive]!.energy == 100)
        #expect(sim.abilityCooldowns[hive]!.remaining[0] == 0)
        #expect(sim.channel(of: hive) == nil)
    }

    @Test func assimilationChecksAgainWhenTheTargetHealsWhileClosing() {
        var sim = world()
        let hive = sim.spawnUnit(archetype: A.hiveShip, owner: 0, position: .zero)
        let prey = sim.spawnUnit(archetype: A.prey, owner: 1, position: SIMD2(350, 0))
        sim.units.withValue(prey) { $0.hull = 80 }
        sim.schedule(Command(player: 0, kind: .useAbility(units: [hive], ability: 0, target: .unit(prey))), at: 0)
        _ = run(&sim, seconds: 1)
        #expect(sim.abilityOrders[hive] != nil)

        sim.units.withValue(prey) { $0.hull = 400 }
        let events = run(&sim, seconds: 1)
        #expect(events.contains(.commandRejected(player: 0, reason: .assimilation(.hullTooHigh(threshold: 0.25)))))
        #expect(sim.abilityOrders[hive] == nil)
        #expect(sim.units[hive]!.energy == 100)
        #expect(sim.abilityCooldowns[hive]!.remaining[0] == 0)
    }

    @Test func adaptiveArmourHardensPerKindAndFades() {
        var sim = world()
        let hive = sim.spawnUnit(archetype: A.hiveShip, owner: 0, position: .zero)
        func hit(_ weapon: WeaponID?) -> Float {
            sim.units.withValue(hive) { $0.hull = 1000 }
            let before = sim.units[hive]!.hull
            sim.dealDamage(to: hive, amount: 100, shieldMultiplier: 1, hullMultiplier: 1, subsystemMultiplier: 0,
                           aimed: nil, from: SIMD2(50, 0), weapon: weapon)
            return before - sim.units[hive]!.hull
        }
        #expect(hit(0) == 100)
        for _ in 0..<12 { _ = hit(0) }
        #expect(abs(hit(0) - 60) < 0.01) // capped at 40% against projectiles
        #expect(hit(1) == 100)            // beams: not adapted yet
        _ = run(&sim, seconds: 25)
        #expect(sim.units[hive]!.adaptation.x == 0 && sim.units[hive]!.adaptation.y == 0)
    }

    @Test func hullsRegrowOutOfCombat() {
        var sim = world()
        let hive = sim.spawnUnit(archetype: A.hiveShip, owner: 0, position: .zero)
        sim.units.withValue(hive) { $0.hull = 500; $0.lastDamagedTick = 0 }
        _ = run(&sim, seconds: 10)
        #expect(sim.units[hive]!.hull > 600)
        _ = run(&sim, seconds: 60)
        #expect(sim.units[hive]!.hull == 1000)
    }

    @Test func stationsBreedUpToTheirCap() {
        var sim = world()
        let pool = sim.spawnUnit(archetype: A.pool, owner: 0, position: .zero)
        _ = run(&sim, seconds: 35)
        #expect(sim.brood(of: pool)!.bred.count == 2)
        #expect(sim.unitViews().filter { $0.archetype == A.mote }.count == 2)
        // Lose one: it's replaced.
        sim.pendingDeaths.append(sim.brood(of: pool)!.bred[0])
        _ = run(&sim, seconds: 11)
        #expect(sim.unitViews().filter { $0.archetype == A.mote }.count == 2)
    }

    @Test func bredUnitsStayLeashedAndOrphansFindANewStation() {
        var sim = world()
        let pool = sim.spawnUnit(archetype: A.pool, owner: 0, position: .zero)
        _ = run(&sim, seconds: 25)
        let motes = sim.brood(of: pool)!.bred
        #expect(motes.count == 2)
        // Sent far away: they turn back at the leash (600).
        sim.schedule(Command(player: 0, kind: .move(units: motes, target: SIMD2(2000, 0))), at: sim.tick)
        _ = run(&sim, seconds: 40)
        for m in motes { #expect(SimMath.length(sim.transforms[m]!.position) < 700) }
        // Their pool dies: the other pool adopts them (and breeds no more of its own while they live).
        let other = sim.spawnUnit(archetype: A.pool, owner: 0, position: SIMD2(-1500, 0))
        sim.pendingDeaths.append(pool)
        _ = run(&sim, seconds: 60)
        #expect(Set(sim.brood(of: other)!.bred) == Set(motes))
        for m in motes { #expect(SimMath.length(sim.transforms[m]!.position - SIMD2(-1500, 0)) < 700) }
    }
}
