import Testing
@testable import SimCore

private let beam = WeaponArchetype(delivery: .beam, damage: 10, range: 100, cooldown: 1)
private let torpedo = WeaponArchetype(delivery: .projectile(speed: 150), damage: 30, range: 160, cooldown: 4,
                                      hullMultiplier: 2, arc: SimMath.pi / 2)
private let gunship = UnitArchetype(maxSpeed: 50, acceleration: 25, turnRate: 1.5, radius: 8,
                                    hull: 100, shields: 50, shieldRegen: 10, sensorRange: 250,
                                    weapons: [0], visualID: 0)
private let bomber = UnitArchetype(maxSpeed: 50, acceleration: 25, turnRate: 1.5, radius: 8,
                                   hull: 100, shields: 0, weapons: [1], visualID: 1)
private let hulk = UnitArchetype(maxSpeed: 20, acceleration: 10, turnRate: 1, radius: 10,
                                 hull: 1000, shields: 100, shieldRegen: 50, visualID: 2)

private func world() -> Simulation {
    Simulation(archetypes: [gunship, bomber, hulk], weapons: [beam, torpedo], seed: 7)
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) {
        sim.step()
        all += sim.events
    }
    return all
}

@Suite struct Combat {
    @Test func shieldsAbsorbBeforeHull() {
        var sim = world()
        sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let target = sim.spawnUnit(archetype: 2, owner: 1, position: SIMD2(60, 0))
        _ = run(&sim, seconds: 3.5) // gunship fires ~4 shots of 10
        let u = sim.units[target]!
        #expect(u.shields < hulk.shields)
        #expect(u.hull == hulk.hull)
    }

    @Test func overflowDamageReachesHull() {
        var sim = world()
        sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let target = sim.spawnUnit(archetype: 2, owner: 1, position: SIMD2(60, 0))
        _ = run(&sim, seconds: 15)
        let u = sim.units[target]!
        #expect(u.shields == 0)
        #expect(u.hull < hulk.hull)
    }

    @Test func unitsOutOfRangeDoNotFire() {
        var sim = world()
        sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let target = sim.spawnUnit(archetype: 2, owner: 1, position: SIMD2(400, 0))
        let events = run(&sim, seconds: 5)
        #expect(!events.contains { if case .beamFired = $0 { return true } else { return false } })
        #expect(sim.units[target]!.shields == hulk.shields)
    }

    @Test func attackOrderPursuesAndDestroys() {
        var sim = world()
        let hunter = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let prey = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(400, 0))
        sim.schedule(Command(player: 0, kind: .attack(units: [hunter], target: prey)), at: 0)
        let events = run(&sim, seconds: 40)
        #expect(!sim.isAlive(prey))
        #expect(events.contains { if case .destroyed(let id, _, _, _, _) = $0 { return id == prey } else { return false } })
        #expect(!sim.attackOrders.has(hunter)) // order cleared once the target is gone
    }

    @Test func cannotAttackOwnUnits() {
        var sim = world()
        let a = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let b = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(50, 0))
        sim.schedule(Command(player: 0, kind: .attack(units: [a], target: b)), at: 0)
        _ = run(&sim, seconds: 3)
        #expect(!sim.attackOrders.has(a))
        #expect(sim.units[b]!.shields == gunship.shields)
    }

    @Test func projectilesTravelThenHit() {
        var sim = world()
        sim.spawnUnit(archetype: 1, owner: 0, position: .zero, heading: 0)
        let target = sim.spawnUnit(archetype: 2, owner: 1, position: SIMD2(150, 0))
        var launchedTick: UInt64?
        var hitTick: UInt64?
        for _ in 0..<60 {
            sim.step()
            for e in sim.events {
                if case .projectileLaunched = e, launchedTick == nil { launchedTick = sim.tick }
                if case .hit = e, hitTick == nil { hitTick = sim.tick }
            }
        }
        let launched = try! #require(launchedTick)
        let hit = try! #require(hitTick)
        #expect(hit > launched + 10) // ~140 units at 150/s takes most of a second
        #expect(sim.units[target]!.shields < hulk.shields)
    }

    @Test func firingArcIsRespected() {
        var sim = world()
        // Bomber faces +X; the target is directly behind it, outside the 90° arc.
        sim.spawnUnit(archetype: 1, owner: 0, position: .zero, heading: 0)
        sim.spawnUnit(archetype: 2, owner: 1, position: SIMD2(-100, 0))
        let events = run(&sim, seconds: 5)
        #expect(!events.contains { if case .projectileLaunched = $0 { return true } else { return false } })
    }

    @Test func shieldsRegenerateAfterDelay() {
        var sim = world()
        let shooter = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let target = sim.spawnUnit(archetype: 2, owner: 1, position: SIMD2(60, 0))
        _ = run(&sim, seconds: 2.5)
        let damaged = sim.units[target]!.shields
        #expect(damaged < hulk.shields)
        // Move the shooter away so it stops firing, then wait out the regen delay.
        sim.schedule(Command(player: 0, kind: .move(units: [shooter], target: SIMD2(-600, 0))), at: sim.tick)
        _ = run(&sim, seconds: 2)
        let beforeRegen = sim.units[target]!.shields
        _ = run(&sim, seconds: Simulation.shieldRegenDelay + 2)
        #expect(sim.units[target]!.shields > beforeRegen)
    }

    @Test func battleIsDeterministic() {
        func battle() -> [UInt64] {
            var sim = world()
            var a: [EntityID] = [], b: [EntityID] = []
            for i in 0..<5 {
                a.append(sim.spawnUnit(archetype: ArchetypeID(i % 2), owner: 0, position: SIMD2(-200, Float(i) * 25)))
                b.append(sim.spawnUnit(archetype: ArchetypeID(i % 2), owner: 1, position: SIMD2(200, Float(i) * 25), heading: SimMath.pi))
            }
            sim.schedule(Command(player: 0, kind: .attack(units: a, target: b[2])), at: 0)
            sim.schedule(Command(player: 1, kind: .move(units: b, target: SIMD2(-50, 40))), at: 0)
            var hashes: [UInt64] = []
            for _ in 0..<1200 { sim.step(); hashes.append(sim.stateHash()) }
            return hashes
        }
        let first = battle()
        #expect(first == battle())
    }
}

@Suite struct Separation {
    @Test func stackedShipsSpreadApart() {
        var sim = world()
        let ids = (0..<4).map { _ in sim.spawnUnit(archetype: 2, owner: 0, position: SIMD2(10, 10)) }
        for _ in 0..<60 { sim.step() }
        let positions = ids.map { sim.transforms[$0]!.position }
        for i in positions.indices {
            for j in positions.indices where j > i {
                #expect(SimMath.length(positions[i] - positions[j]) > hulk.radius * 1.5)
            }
        }
    }
}
