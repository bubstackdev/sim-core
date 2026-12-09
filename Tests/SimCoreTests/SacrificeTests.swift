import Testing
@testable import SimCore

private let ore: ResourceID = 0
private enum A { static let yard: ArchetypeID = 0, builder: ArchetypeID = 1, frigate: ArchetypeID = 2 }

private func world() -> Simulation {
    var yard = UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 2000, shields: 0, visualID: 0,
                             isStructure: true, buildTime: 40, cost: [ResourceAmount(ore, 1000)], builds: [A.frigate])
    yard.sacrificeInto = A.builder
    let builder = UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 4, radius: 6, hull: 300, shields: 0, visualID: 1,
                                builds: [A.yard])
    let frigate = UnitArchetype(maxSpeed: 50, acceleration: 50, turnRate: 4, radius: 6, hull: 200, shields: 0, visualID: 2,
                                buildTime: 20, cost: [ResourceAmount(ore, 100)])
    var sim = Simulation(archetypes: [yard, builder, frigate], resources: [.stockpile], seed: 5)
    sim.setStock(player: 0, resource: ore, amount: 500)
    return sim
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

@Suite struct SacrificeTests {
    @Test func aStationBecomesOneConstructorWithPartOfItsCostBack() {
        var sim = world()
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
        sim.schedule(Command(player: 0, kind: .produce(structure: yard, unit: A.frigate)), at: sim.tick)
        sim.schedule(Command(player: 0, kind: .sacrifice(structure: yard)), at: sim.tick)
        var events = run(&sim, seconds: 5)
        // A quarter of 40 s: still there at 5 s, building nothing meanwhile.
        #expect(sim.sacrifice(of: yard)?.total == 10)
        #expect(sim.units[yard] != nil)
        #expect(sim.productionQueues[yard]?.progress.first == 0)
        events += run(&sim, seconds: 5.2)
        #expect(sim.units[yard] == nil)
        let builders = sim.unitViews().filter { $0.archetype == A.builder && $0.owner == 0 }
        #expect(builders.count == 1)
        // 500 − 100 (frigate) + 100 (queue refunded) + 250 (a quarter of the yard).
        #expect(sim.stock(player: 0, resource: ore) == 750)
        #expect(events.contains { if case .sacrificed = $0 { return true } else { return false } })
        #expect(!events.contains { if case .destroyed = $0 { return true } else { return false } })
        #expect(sim.salvageViews().isEmpty) // no wreck
        #expect(!sim.eliminated[0])         // the constructor keeps the player in
    }

    @Test func aSacrificeCanBeCancelledAndNeedsAFinishedStation() {
        var sim = world()
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
        sim.schedule(Command(player: 0, kind: .sacrifice(structure: yard)), at: sim.tick)
        _ = run(&sim, seconds: 4)
        sim.schedule(Command(player: 0, kind: .cancelSacrifice(structure: yard)), at: sim.tick)
        _ = run(&sim, seconds: 10)
        #expect(sim.units[yard] != nil)
        #expect(sim.sacrifice(of: yard) == nil)
        // Someone else's station, or a site, can't be sacrificed.
        #expect(sim.sacrificeBlocker(player: 1, station: yard) == .notBuildable)
    }
}
