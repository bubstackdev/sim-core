import Testing
@testable import SimCore

private let scout = UnitArchetype(maxSpeed: 60, acceleration: 60, turnRate: 4, radius: 6, hull: 300, shields: 200,
                                  shieldRegen: 50, sensorRange: 150, visualID: 0)

private func world(nebulae: [NebulaZone] = []) -> Simulation {
    Simulation(archetypes: [scout], mapSize: SIMD2(1000, 1000), nebulae: nebulae, fogOfWar: true, seed: 5)
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

@Suite struct FogOfWar {
    @Test func sensorsRevealAndFogRemembersExploredGround() {
        var sim = world()
        let mine = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-300, 0))
        let theirs = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(300, 0))
        _ = run(&sim, seconds: 1)
        let fog = sim.fogGrid(for: 0)!
        #expect(fog.isVisible(SIMD2(-300, 100)))
        #expect(!fog.isExplored(SIMD2(300, 0)))
        #expect(!sim.canSee(0, theirs))
        #expect(sim.canSee(0, mine))

        // Fly over, then leave: the ground stays explored but not visible.
        sim.schedule(Command(player: 0, kind: .move(units: [mine], target: SIMD2(200, 0))), at: sim.tick)
        _ = run(&sim, seconds: 12)
        #expect(sim.canSee(0, theirs))
        sim.schedule(Command(player: 0, kind: .move(units: [mine], target: SIMD2(-300, 0))), at: sim.tick)
        _ = run(&sim, seconds: 12)
        let after = sim.fogGrid(for: 0)!
        #expect(after.isExplored(SIMD2(300, 0)))
        #expect(!after.isVisible(SIMD2(300, 0)))
        #expect(!sim.canSee(0, theirs))
    }

    /// Regression: a circle's top/bottom row could compute sqrt(-ε) = NaN and trap on Int(NaN).
    @Test func revealSurvivesAwkwardCirclesAndEdges() {
        var grid = FogGrid(mapSize: SIMD2(1600, 1000), cellSize: 20)
        var rng = SimRandom(seed: 99)
        for _ in 0..<20_000 {
            let center = SIMD2(rng.range(-900, 900), rng.range(-600, 600))
            grid.reveal(center: center, radius: rng.range(0, 500))
        }
        grid.reveal(center: SIMD2(-790, 490), radius: 20)  // exactly on cell boundaries
        grid.reveal(center: .zero, radius: 0)
        #expect(grid.cells.contains(FogGrid.visible | FogGrid.explored))
    }

    @Test func noMapMeansNoFog() {
        var sim = Simulation(archetypes: [scout], seed: 1)
        let theirs = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(5000, 0))
        sim.step()
        #expect(sim.canSee(0, theirs))
    }
}

@Suite struct Nebulae {
    private let ion = NebulaZone(center: .zero, radius: 100, shieldDrain: 0.25, sensorMultiplier: 0.5,
                                 speedMultiplier: 0.5, blocksCloak: true)

    @Test func ionNebulaDrainsShieldsAndBlocksRegen() {
        var sim = world(nebulae: [ion])
        let inside = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(10, 0))
        let outside = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(400, 0))
        _ = run(&sim, seconds: 2)
        #expect(sim.units[inside]!.shields < 120)     // 25%/s for 2 s
        #expect(sim.units[outside]!.shields == 200)
    }

    @Test func ionNebulaHalvesSensorsAndSlowsShips() {
        var sim = world(nebulae: [ion])
        let inside = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-50, 0))
        _ = run(&sim, seconds: 0.5)
        let fog = sim.fogGrid(for: 0)!
        #expect(fog.isVisible(SIMD2(-50, 60)))
        #expect(!fog.isVisible(SIMD2(-50, 120)))      // 150 × 0.5 = 75
        sim.schedule(Command(player: 0, kind: .move(units: [inside], target: SIMD2(-50, 300))), at: sim.tick)
        _ = run(&sim, seconds: 1)
        #expect(sim.motions[inside]!.speed <= 30.01)
    }

    @Test func ionNebulaStripsCloaks() {
        let cloak = AbilityArchetype(target: .caster, effects: [.cloak(duration: 30)])
        var cloaker = scout
        cloaker.abilities = [0]
        var sim = Simulation(archetypes: [cloaker], abilities: [cloak], mapSize: SIMD2(1000, 1000),
                             nebulae: [ion], fogOfWar: true, seed: 2)
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(300, 0))
        sim.schedule(Command(player: 0, kind: .useAbility(units: [ship], ability: 0, target: .none)), at: 0)
        _ = run(&sim, seconds: 0.2)
        #expect(sim.units[ship]!.status.isCloaked)
        sim.schedule(Command(player: 0, kind: .move(units: [ship], target: .zero)), at: sim.tick)
        let events = run(&sim, seconds: 8)
        #expect(events.contains(.decloaked(unit: ship)))
        #expect(!sim.units[ship]!.status.isCloaked)
    }
}
