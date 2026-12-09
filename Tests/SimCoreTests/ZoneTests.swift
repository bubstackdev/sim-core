import Testing
@testable import SimCore

private let gun = WeaponArchetype(delivery: .beam, damage: 10, range: 150, cooldown: 1)
private let archetypes: [UnitArchetype] = [
    UnitArchetype(maxSpeed: 40, acceleration: 400, turnRate: 6, radius: 6, hull: 500, shields: 200, shieldRegen: 10,
                  sensorRange: 300, weapons: [0], visualID: 0),
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 1000, shields: 0, visualID: 1,
                  isStructure: true),
]

private func world(_ zones: [NebulaZone], fog: Bool = false) -> Simulation {
    Simulation(archetypes: archetypes, weapons: [gun], mapSize: SIMD2(2000, 2000), nebulae: zones, fogOfWar: fog, seed: 4)
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

@Suite struct ZoneTests {
    @Test func beltsAreCapsulesThatSlowAndForbidBuilding() {
        let belt = NebulaZone(center: SIMD2(-300, 0), radius: 50, end: SIMD2(300, 0), speedMultiplier: 0.5, noBuild: true)
        #expect(belt.contains(SIMD2(250, 40)))
        #expect(!belt.contains(SIMD2(250, 60)))
        #expect(!belt.contains(SIMD2(380, 0)))
        var sim = world([belt])
        #expect(!sim.canPlace(1, at: SIMD2(0, 60)))  // footprint overlaps the belt
        #expect(sim.canPlace(1, at: SIMD2(0, 100)))
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(0, 0))
        sim.schedule(Command(player: 0, kind: .move(units: [ship], target: SIMD2(0, -1000))), at: 0)
        _ = run(&sim, seconds: 0.5)
        #expect(sim.motions[ship]!.speed <= 20.5)
    }

    @Test func dustHidesShipsFromAfar() {
        let dust = NebulaZone(center: .zero, radius: 150, hidesInside: true)
        var sim = world([dust], fog: true)
        let hidden = sim.spawnUnit(archetype: 0, owner: 1, position: .zero)
        let watcher = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(250, 0))
        _ = run(&sim, seconds: 1)
        #expect(!sim.canSee(0, hidden))
        // Out of sight means out of the gunsight too: no damage taken from the watcher's beam (range 150 < 250 anyway),
        // so move the watcher close enough to fire but still outside the reveal range.
        sim.transforms.withValue(watcher) { $0.position = SIMD2(130, 0) }
        sim.units.withValue(hidden) { $0.shields = 0 }
        _ = run(&sim, seconds: 2)
        #expect(sim.units[hidden]!.hull == 500)
        // Within 100: spotted.
        sim.transforms.withValue(watcher) { $0.position = SIMD2(90, 0) }
        _ = run(&sim, seconds: 1)
        #expect(sim.canSee(0, hidden))
    }

    @Test func radiationBurnsHulls() {
        var sim = world([NebulaZone(center: .zero, radius: 100, hullDamage: 20)])
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let base = sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(50, 50))
        _ = run(&sim, seconds: 5)
        #expect(abs(sim.units[ship]!.hull - 400) < 2)
        #expect(sim.units[base]!.hull == 1000) // stations are spared
    }

    @Test func gravityPullsAndShortensRangeTowardTheCentre() {
        let well = NebulaZone(center: .zero, radius: 300, speedMultiplier: 0.2, falloff: true, pull: 10,
                              weaponRangeMultiplier: 0.75)
        var sim = world([well])
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(150, 0))
        _ = run(&sim, seconds: 2)
        #expect(sim.transforms[ship]!.position.x < 150)  // pulled in
        #expect(abs(sim.zoneRange(at: .zero) - 0.75) < 0.001)
        #expect(abs(sim.zoneRange(at: SIMD2(150, 0)) - 0.875) < 0.001)
        #expect(sim.zoneRange(at: SIMD2(400, 0)) == 1)
    }

    @Test func plasmaFlickersSubsystemsDeterministically() {
        let storm = NebulaZone(center: .zero, radius: 200, blocksCloak: true, shieldRegenMultiplier: 2, flickerChance: 0.5)
        var a = world([storm]), b = world([storm])
        for i in 0..<6 {
            a.spawnUnit(archetype: 0, owner: 0, position: SIMD2(Float(i) * 20, 0))
            b.spawnUnit(archetype: 0, owner: 0, position: SIMD2(Float(i) * 20, 0))
        }
        let ea = run(&a, seconds: 10), eb = run(&b, seconds: 10)
        let offA = ea.filter { if case .subsystemOffline = $0 { return true } else { return false } }.count
        #expect(offA > 5)
        #expect(a.stateHash() == b.stateHash())
        #expect(offA == eb.filter { if case .subsystemOffline = $0 { return true } else { return false } }.count)
    }
}
