import Testing
@testable import SimCore

private let frigate = UnitArchetype(maxSpeed: 50, acceleration: 25, turnRate: 1.5, radius: 8,
                                    hull: 400, shields: 300, visualID: 0)

private func skirmish(seed: UInt64 = 42) -> (Simulation, [EntityID], [EntityID]) {
    var sim = Simulation(archetypes: [frigate], seed: seed)
    let a = (0..<6).map { i in sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-300, Float(i) * 30)) }
    let b = (0..<6).map { i in sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(300, Float(i) * 30), heading: .pi) }
    return (sim, a, b)
}

private func scriptedRun(_ sim: inout Simulation, _ a: [EntityID], _ b: [EntityID], ticks: Int) -> [UInt64] {
    var hashes: [UInt64] = []
    for t in 0..<ticks {
        if t == 0 {
            sim.schedule(Command(player: 0, kind: .move(units: a, target: SIMD2(100, 50))), at: sim.tick)
            sim.schedule(Command(player: 1, kind: .move(units: b, target: SIMD2(-100, -40))), at: sim.tick)
        }
        if t == 90 {
            sim.schedule(Command(player: 0, kind: .move(units: Array(a.prefix(3)), target: SIMD2(-200, 200))), at: sim.tick)
        }
        if t == 150 { sim.schedule(Command(player: 1, kind: .stop(units: b)), at: sim.tick) }
        sim.step()
        hashes.append(sim.stateHash())
    }
    return hashes
}

@Suite struct Determinism {
    @Test func identicalRunsProduceIdenticalHashes() {
        var (s1, a1, b1) = skirmish()
        var (s2, a2, b2) = skirmish()
        let h1 = scriptedRun(&s1, a1, b1, ticks: 400)
        let h2 = scriptedRun(&s2, a2, b2, ticks: 400)
        #expect(h1 == h2)
    }

    @Test func forkedSimulationStaysInLockstep() {
        var (sim, a, b) = skirmish()
        _ = scriptedRun(&sim, a, b, ticks: 60)
        var fork = sim
        for _ in 0..<200 { sim.step(); fork.step() }
        #expect(sim.stateHash() == fork.stateHash())
    }

    @Test func differentCommandsDiverge() {
        var (s1, a1, b1) = skirmish()
        var (s2, _, _) = skirmish()
        _ = scriptedRun(&s1, a1, b1, ticks: 100)
        for _ in 0..<100 { s2.step() }
        #expect(s1.stateHash() != s2.stateHash())
    }
}

@Suite struct Movement {
    @Test func unitArrivesAndStops() {
        var sim = Simulation(archetypes: [frigate], seed: 1)
        let id = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        sim.schedule(Command(player: 0, kind: .move(units: [id], target: SIMD2(0, 200))), at: 0)
        for _ in 0..<(Simulation.ticksPerSecond * 20) { sim.step() }
        let t = sim.transforms[id]!
        #expect(SimMath.length(t.position - SIMD2(0, 200)) < 0.01)
        #expect(sim.motions[id]!.speed == 0)
        #expect(!sim.moveOrders.has(id))
    }

    @Test func cannotCommandEnemyUnits() {
        var sim = Simulation(archetypes: [frigate], seed: 1)
        let enemy = sim.spawnUnit(archetype: 0, owner: 1, position: .zero)
        sim.schedule(Command(player: 0, kind: .move(units: [enemy], target: SIMD2(100, 0))), at: 0)
        sim.step()
        #expect(!sim.moveOrders.has(enemy))
    }

    @Test func groupMoveKeepsUnitsApart() {
        var (sim, a, _) = skirmish()
        sim.schedule(Command(player: 0, kind: .move(units: a, target: SIMD2(0, 0))), at: 0)
        for _ in 0..<(Simulation.ticksPerSecond * 30) { sim.step() }
        let positions = a.map { sim.transforms[$0]!.position }
        for i in positions.indices {
            for j in positions.indices where j > i {
                #expect(SimMath.length(positions[i] - positions[j]) > frigate.radius)
            }
        }
    }

    @Test func opposingShipsPassAndReachTheirDestinations() {
        let hull = UnitArchetype(maxSpeed: 72, acceleration: 40, turnRate: 1.2, radius: 15,
                                 hull: 100, shields: 0, visualID: 0)
        var sim = Simulation(archetypes: [hull], seed: 1)
        let left = SIMD2<Float>(-150, 0), right = SIMD2<Float>(150, 0)
        let outbound = sim.spawnUnit(archetype: 0, owner: 0, position: left)
        let inbound = sim.spawnUnit(archetype: 0, owner: 1, position: right, heading: .pi)
        sim.schedule(Command(player: 0, kind: .move(units: [outbound], target: right)), at: 0)
        sim.schedule(Command(player: 1, kind: .move(units: [inbound], target: left)), at: 0)
        var minimum = Float.infinity
        for _ in 0..<(Simulation.ticksPerSecond * 15) {
            sim.step()
            minimum = min(minimum, SimMath.length(sim.transforms[outbound]!.position - sim.transforms[inbound]!.position))
        }
        #expect(minimum > 2.3 * hull.radius)
        #expect(SimMath.length(sim.transforms[outbound]!.position - right) < 0.01)
        #expect(SimMath.length(sim.transforms[inbound]!.position - left) < 0.01)
    }

    @Test func trafficGoesAroundAnIdleShip() {
        let hull = UnitArchetype(maxSpeed: 62, acceleration: 32, turnRate: 1.1, radius: 18,
                                 hull: 100, shields: 0, visualID: 0)
        var sim = Simulation(archetypes: [hull], seed: 1)
        let parked = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let moving = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-150, 0))
        let goal = SIMD2<Float>(150, 0)
        sim.schedule(Command(player: 0, kind: .move(units: [moving], target: goal)), at: 0)
        var minimum = Float.infinity
        for _ in 0..<(Simulation.ticksPerSecond * 15) {
            sim.step()
            minimum = min(minimum, SimMath.length(sim.transforms[moving]!.position - sim.transforms[parked]!.position))
        }
        #expect(minimum > 2.3 * hull.radius)
        #expect(sim.transforms[parked]!.position == .zero)
        #expect(SimMath.length(sim.transforms[moving]!.position - goal) < 0.01)
    }

    @Test func crossingTrafficKeepsLanesMoving() {
        let hull = UnitArchetype(maxSpeed: 64, acceleration: 35, turnRate: 1.4, radius: 11,
                                 hull: 100, shields: 0, visualID: 0)
        var sim = Simulation(archetypes: [hull], seed: 1)
        var routes: [(EntityID, SIMD2<Float>)] = []
        for offset: Float in [-42, 0, 42] {
            let east = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-165, offset))
            let north = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(offset, -165), heading: .pi / 2)
            routes.append((east, SIMD2(165, offset)))
            routes.append((north, SIMD2(offset, 165)))
        }
        for (ship, goal) in routes {
            sim.schedule(Command(player: 0, kind: .move(units: [ship], target: goal)), at: 0)
        }
        var minimum = Float.infinity
        for _ in 0..<(Simulation.ticksPerSecond * 20) {
            sim.step()
            for (index, route) in routes.enumerated() {
                for other in routes.dropFirst(index + 1) {
                    minimum = min(minimum, SimMath.length(sim.transforms[route.0]!.position - sim.transforms[other.0]!.position))
                }
            }
        }
        // Separation is soft (a rigid one swung balance): hulls may graze for a moment in the crossing, never pass
        // through each other, and a ship nudged off its spot by passing traffic stays within a hull's width of it.
        #expect(minimum >= 0.9 * 2 * hull.radius)
        for (ship, goal) in routes {
            #expect(SimMath.length(sim.transforms[ship]!.position - goal) < hull.radius)
        }
    }

    @Test func crowdedSeparationBoundsDisplacement() {
        var sim = Simulation(archetypes: [frigate], seed: 1)
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        for _ in 0..<12 {
            _ = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(1, 0))
        }
        sim.rebuildGrid()
        sim.separationSystem()
        let displacement = SimMath.length(sim.transforms[ship]!.position)
        #expect(displacement > 0)
        #expect(displacement < 1.5)
    }

    @Test func alliesWithTheSameTargetReserveSeparateFiringPositions() throws {
        let gun = WeaponArchetype(delivery: .beam, damage: 1, range: 100, cooldown: 2)
        let ship = UnitArchetype(maxSpeed: 55, acceleration: 30, turnRate: 2, radius: 9,
                                 hull: 100, shields: 0, weapons: [0], visualID: 0)
        let station = UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20,
                                     hull: 2000, shields: 0, visualID: 1, isStructure: true)
        var sim = Simulation(archetypes: [ship, station], weapons: [gun], playerCount: 3, seed: 1)
        sim.setTeams([0, 0, 1])
        let target = sim.spawnUnit(archetype: 1, owner: 2, position: .zero)
        let front = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-100, 0))
        let back = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(-135, 0))
        sim.schedule(Command(player: 0, kind: .attack(units: [front], target: target)), at: 0)
        sim.schedule(Command(player: 1, kind: .attack(units: [back], target: target)), at: 0)

        sim.step()
        let approach = try #require(sim.attackOrders[back]?.approach)
        #expect(abs(approach.y) > 0.2)
        for _ in 0..<(Simulation.ticksPerSecond * 10) { sim.step() }

        let frontPosition = try #require(sim.transforms[front]?.position)
        let backPosition = try #require(sim.transforms[back]?.position)
        #expect(sim.attackOrders[back]?.approach == approach)
        #expect(SimMath.length(frontPosition - SIMD2(-100, 0)) < 2)
        #expect(SimMath.length(backPosition) < 114)
        #expect(SimMath.length(backPosition - frontPosition) >= 2 * ship.radius)
    }
}

@Suite struct Math {
    @Test(arguments: stride(from: Float(-20), through: 20, by: 0.37).map { $0 })
    func trigMatchesLibm(_ x: Float) {
        #expect(abs(SimMath.sin(x) - Foundation_sin(x)) < 1e-5)
        #expect(abs(SimMath.cos(x) - Foundation_cos(x)) < 1e-5)
    }

    @Test func atan2MatchesLibm() {
        for i in 0..<720 {
            let a = Float(i) / 720 * 2 * .pi
            for r: Float in [0.01, 1, 500] {
                let y = r * Foundation_sin(a), x = r * Foundation_cos(a)
                #expect(abs(SimMath.wrapAngle(SimMath.atan2(y, x) - Foundation_atan2(y, x))) < 2e-5)
            }
        }
    }

    @Test func entityRecyclingBumpsGeneration() {
        var alloc = EntityAllocator()
        let a = alloc.create()
        alloc.destroy(a)
        let b = alloc.create()
        #expect(a.index == b.index)
        #expect(a.generation != b.generation)
        #expect(!alloc.isAlive(a))
        #expect(alloc.isAlive(b))
    }

    @Test func componentStoreSwapRemove() {
        var alloc = EntityAllocator()
        var store = ComponentStore<Int>()
        let ids = (0..<5).map { _ in alloc.create() }
        for (i, id) in ids.enumerated() { store.set(id, i * 10) }
        store.remove(ids[1])
        #expect(store.count == 4)
        #expect(store[ids[1]] == nil)
        for (i, id) in ids.enumerated() where i != 1 { #expect(store[id] == i * 10) }
    }
}

// libm reference values for tests only (the sim itself never uses these).
import Foundation
private func Foundation_sin(_ x: Float) -> Float { Foundation.sin(x) }
private func Foundation_cos(_ x: Float) -> Float { Foundation.cos(x) }
private func Foundation_atan2(_ y: Float, _ x: Float) -> Float { Foundation.atan2(y, x) }
