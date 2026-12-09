import Foundation
import Testing
@testable import SimCore

// Weapons: 0 artillery (range 300, dead zone 100), 1 slow interceptable torpedo, 2 point defence (range 120),
// 3 bombard (×2 against structures).
private let weaponTable = [
    WeaponArchetype(delivery: .beam, damage: 40, range: 300, cooldown: 1, minRange: 100),
    WeaponArchetype(delivery: .projectile(speed: 60), damage: 100, range: 300, cooldown: 5, interceptable: true),
    WeaponArchetype(delivery: .beam, damage: 10, range: 120, cooldown: 1, pointDefense: true),
    WeaponArchetype(delivery: .beam, damage: 50, range: 200, cooldown: 1, structureMultiplier: 2),
]

/// 0 artillery (sensors 100), 1 torpedo boat, 2 point-defence escort, 3 unarmed hull, 4 unarmed spotter that
/// identifies (sensors 200), 5 unarmed spotter that doesn't, 6 a station.
private func archetypes() -> [UnitArchetype] {
    func ship(_ weapons: [WeaponID], sensors: Float = 200, visual: Int32) -> UnitArchetype {
        var a = UnitArchetype(maxSpeed: 30, acceleration: 30, turnRate: 3, radius: 5, hull: 1000, shields: 0,
                              sensorRange: sensors, weapons: weapons, visualID: visual)
        a.detection = DetectionSpec(signature: 1)
        return a
    }
    var spotter = ship([], visual: 4)
    spotter.detection = DetectionSpec(signature: 1, identifies: true)
    var station = UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 10, hull: 1000, shields: 0,
                                sensorRange: 100, visualID: 6, isStructure: true)
    station.detection = DetectionSpec(signature: 1)
    return [ship([0], sensors: 100, visual: 0), ship([1], visual: 1), ship([2], visual: 2), ship([], visual: 3),
            spotter, ship([], visual: 5), station]
}

private func world(fog: Bool = false) -> Simulation {
    Simulation(archetypes: archetypes(), weapons: weaponTable, playerCount: 2,
               mapSize: fog ? SIMD2(4000, 4000) : nil, fogOfWar: fog, seed: 3)
}

private func run(_ sim: inout Simulation, _ ticks: Int, _ onEvent: (SimEvent) -> Void = { _ in }) {
    for _ in 0..<ticks {
        sim.step()
        sim.events.forEach(onEvent)
    }
}

@Suite struct ArtilleryPointDefenseTests {
    @Test func artilleryCantFireInsideItsDeadZone() {
        var sim = world()
        let gun = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let close = sim.spawnUnit(archetype: 3, owner: 1, position: SIMD2(60, 0))
        run(&sim, 60)
        #expect(sim.units[close]!.hull == 1000)
        // Beyond the dead zone (edge 195): it fires.
        let far = sim.spawnUnit(archetype: 3, owner: 1, position: SIMD2(0, 200))
        run(&sim, 30)
        #expect(sim.units[far]!.hull < 1000)
        #expect(sim.units[close]!.hull == 1000)
        _ = gun
    }

    @Test func artilleryBacksOutOfTheDeadZoneToFire() {
        var sim = world()
        let gun = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let close = sim.spawnUnit(archetype: 3, owner: 1, position: SIMD2(60, 0))
        sim.schedule(Command(player: 0, kind: .attack(units: [gun], target: close)), at: sim.tick)
        run(&sim, 400)
        #expect(SimMath.length(sim.transforms[gun]!.position - sim.transforms[close]!.position) > 100)
        #expect(sim.units[close].map { $0.hull < 1000 } ?? true)
    }

    @Test func pointDefenceInterceptsATorpedo() {
        // Without an escort the torpedo lands.
        var bare = world()
        let bareTarget = bare.spawnUnit(archetype: 3, owner: 0, position: .zero)
        bare.spawnUnit(archetype: 1, owner: 1, position: SIMD2(250, 0))
        run(&bare, 140)
        #expect(bare.units[bareTarget]!.hull < 1000)

        var sim = world()
        let target = sim.spawnUnit(archetype: 3, owner: 0, position: .zero)
        let escort = sim.spawnUnit(archetype: 2, owner: 0, position: SIMD2(0, 20))
        sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(250, 0))
        var intercepted = 0
        run(&sim, 140) { e in if case let .projectileIntercepted(_, by, _) = e, by == escort { intercepted += 1 } }
        #expect(intercepted >= 1)
        #expect(sim.units[target]!.hull == 1000)
    }

    @Test func pointDefencePrefersProjectilesOverShips() {
        var sim = world()
        let escort = sim.spawnUnit(archetype: 2, owner: 0, position: .zero)
        let boat = sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(100, 0))
        // The escort's first shot comes once the boat's torpedo is in the air (and still well short of it).
        sim.scriptSetOpeningCooldown(escort, seconds: 0.5)
        var firstShot: SimEvent?
        run(&sim, 12) { e in
            guard firstShot == nil else { return }
            switch e {
            case let .projectileIntercepted(_, by, _) where by == escort: firstShot = e
            case let .beamFired(shooter, _, _) where shooter == escort: firstShot = e
            default: break
            }
        }
        guard case .projectileIntercepted? = firstShot else {
            Issue.record("expected an interception first, got \(String(describing: firstShot))")
            return
        }
        #expect(sim.units[boat]!.hull == 1000)
        #expect(sim.projectiles.isEmpty)
        // Nothing left in the air: it turns on the boat, at reduced effect.
        run(&sim, 21)
        #expect(sim.units[boat]!.hull == 1000 - 10 * Simulation.pointDefenseShipFactor)
    }

    @Test func artilleryFiresOnIdentifiedContactsBeyondItsOwnSensors() {
        var sim = world(fog: true)
        sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let target = sim.spawnUnit(archetype: 3, owner: 1, position: SIMD2(250, 0))
        run(&sim, 40)
        #expect(sim.contactLevel(0, target) == ContactLevel.none)
        #expect(sim.units[target]!.hull == 1000)
        // A friendly ship that only detects it: a blip, still not a target.
        sim.spawnUnit(archetype: 5, owner: 0, position: SIMD2(100, 0))
        run(&sim, 40)
        #expect(sim.contactLevel(0, target) == .detected)
        #expect(sim.units[target]!.hull == 1000)
        // A sensor ship identifies it for the side: the artillery, 250 away with sensors of 100, opens fire.
        sim.spawnUnit(archetype: 4, owner: 0, position: SIMD2(100, 30))
        run(&sim, 40)
        #expect(sim.contactLevel(0, target) == .identified)
        #expect(sim.units[target]!.hull < 1000)
    }

    @Test func bombardHitsStationsHarder() {
        var sim = world()
        let ship = sim.spawnUnit(archetype: 3, owner: 1, position: SIMD2(100, 0))
        let station = sim.spawnUnit(archetype: 6, owner: 1, position: SIMD2(0, 100))
        sim.scriptWeaponHit(ship, weapon: 3, from: .zero, scale: 1, aimed: nil)
        sim.scriptWeaponHit(station, weapon: 3, from: .zero, scale: 1, aimed: nil)
        #expect(sim.units[ship]!.hull == 950)
        #expect(sim.units[station]!.hull == 900)
    }
}
