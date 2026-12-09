import Testing
@testable import SimCore

private let gun = WeaponArchetype(delivery: .beam, damage: 30, range: 120, cooldown: 1)

private let archetypes: [UnitArchetype] = [
    // 0: warship
    UnitArchetype(maxSpeed: 50, acceleration: 50, turnRate: 4, radius: 6, hull: 400, shields: 0, sensorRange: 300,
                  weapons: [0], visualID: 0),
    // 1: unarmed target ship
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 6, hull: 90, shields: 0, visualID: 1),
    // 2: station
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 2000, shields: 0, visualID: 2, isStructure: true),
]

private func world() -> Simulation { Simulation(archetypes: archetypes, weapons: [gun], seed: 5) }

private func run(_ sim: inout Simulation, seconds: Float) {
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step() }
}

private func order(_ sim: inout Simulation, _ kind: CommandKind) {
    sim.schedule(Command(player: 0, kind: kind), at: sim.tick)
    sim.step()
}

@Suite struct StanceTests {
    @Test func attackMoveFightsOnTheWayThenArrives() {
        var sim = world()
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-400, 0))
        let victim = sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(0, 60))
        order(&sim, .attackMove(units: [ship], target: SIMD2(400, 0)))
        run(&sim, seconds: 30)
        #expect(sim.units[victim] == nil)
        #expect(SimMath.length(sim.transforms[ship]!.position - SIMD2(400, 0)) < 8)
        #expect(sim.stance(of: ship) == nil)
    }

    @Test func plainMoveIgnoresEnemiesOffThePath() {
        var sim = world()
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-400, 0))
        let victim = sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(0, 160)) // outside weapon range of the line
        order(&sim, .move(units: [ship], target: SIMD2(400, 0)))
        run(&sim, seconds: 30)
        #expect(sim.units[victim] != nil)
    }

    @Test func patrolShuttlesBetweenTwoPoints() {
        var sim = world()
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(0, 0))
        order(&sim, .patrol(units: [ship], target: SIMD2(200, 0)))
        var visitedFar = false, cameBack = false
        for _ in 0..<(20 * 40) {
            sim.step()
            let x = sim.transforms[ship]!.position.x
            if x > 190 { visitedFar = true }
            if visitedFar && x < 10 { cameBack = true }
        }
        #expect(visitedFar && cameBack)
        if case .patrol? = sim.stance(of: ship) {} else { Issue.record("patrol ended") }
    }

    @Test func guardFollowsAndDefends() {
        var sim = world()
        let base = sim.spawnUnit(archetype: 2, owner: 0, position: SIMD2(0, 0))
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-500, 0))
        order(&sim, .guard(units: [ship], target: base))
        run(&sim, seconds: 15)
        #expect(SimMath.length(sim.transforms[ship]!.position) < 120)
        // An enemy shows up near what it guards: engaged.
        let raider = sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(200, 100))
        run(&sim, seconds: 15)
        #expect(sim.units[raider] == nil)
        // Something far away is left alone (beyond the guard radius).
        let far = sim.spawnUnit(archetype: 1, owner: 1, position: SIMD2(700, 0))
        run(&sim, seconds: 15)
        #expect(sim.units[far] != nil)
        #expect(SimMath.length(sim.transforms[ship]!.position) < 200)
    }

    @Test func guardEndsWhenTheGuardedIsGone() {
        var sim = world()
        let escort = sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(0, 0))
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-100, 0))
        order(&sim, .guard(units: [ship], target: escort))
        sim.pendingDeaths.append(escort)
        run(&sim, seconds: 1)
        #expect(sim.stance(of: ship) == nil)
    }

    @Test func aNewOrderReplacesTheStance() {
        var sim = world()
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        order(&sim, .patrol(units: [ship], target: SIMD2(200, 0)))
        order(&sim, .stop(units: [ship]))
        #expect(sim.stance(of: ship) == nil)
    }
}
