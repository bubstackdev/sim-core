import Testing
@testable import SimCore

private let ore: ResourceID = 0
private enum A { static let base: ArchetypeID = 0, yard: ArchetypeID = 1, lab: ArchetypeID = 2, frigate: ArchetypeID = 3, cruiser: ArchetypeID = 4 }

private let archetypes: [UnitArchetype] = [
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 30, hull: 5000, shields: 0, visualID: 0, isStructure: true,
                  builds: [A.frigate], advancesEpoch: true),
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 2000, shields: 0, visualID: 1, isStructure: true,
                  builds: [A.frigate, A.cruiser]),
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 16, hull: 1000, shields: 0, visualID: 2, isStructure: true,
                  researches: true),
    UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 3, radius: 6, hull: 200, shields: 0, visualID: 3, buildTime: 5),
    UnitArchetype(maxSpeed: 30, acceleration: 30, turnRate: 2, radius: 10, hull: 800, shields: 0, visualID: 4, buildTime: 5, minEpoch: 2),
]

private func world() -> Simulation {
    var tech = TechArchetype(researchTime: 5)
    tech.minEpoch = 2
    var sim = Simulation(archetypes: archetypes, techs: [tech], resources: [.stockpile], seed: 1)
    sim.setStock(player: 0, resource: ore, amount: 10_000)
    sim.setEpochRules(player: 0, [
        EpochRule(cost: [ResourceAmount(ore, 3000)], time: 10,
                  options: [EpochRequirement(archetypes: [A.yard]), EpochRequirement(archetypes: [A.lab])], need: 2,
                  modifiers: [TechModifier(stat: .hull, value: 1.5, archetypes: [A.frigate])]),
    ])
    return sim
}

private func issue(_ sim: inout Simulation, _ kind: CommandKind) -> [RejectReason] {
    sim.schedule(Command(player: 0, kind: kind), at: sim.tick)
    sim.step()
    return sim.events.compactMap { if case let .commandRejected(_, r) = $0 { return r } else { return nil } }
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

@Suite struct EpochTests {
    @Test func advancingNeedsTheStationsThenTakesTimeAndUnlocks() {
        var sim = world()
        let base = sim.spawnUnit(archetype: A.base, owner: 0, position: .zero)
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: SIMD2(200, 0))
        let lab = sim.spawnUnit(archetype: A.lab, owner: 0, position: SIMD2(-200, 0))
        #expect(sim.epoch(of: 0) == 1)
        // Gated: cruisers and tier-2 research need epoch 2.
        #expect(issue(&sim, .produce(structure: yard, unit: A.cruiser)) == [.needsEpoch(2)])
        #expect(issue(&sim, .research(structure: lab, tech: 0)) == [.needsEpoch(2)])
        // Missing one of the two required stations.
        sim.pendingDeaths.append(lab)
        sim.step()
        #expect(issue(&sim, .advance(structure: base)) == [.epochRequirements])
        _ = sim.spawnUnit(archetype: A.lab, owner: 0, position: SIMD2(-200, 0))
        #expect(issue(&sim, .advance(structure: base)).isEmpty)
        #expect(sim.stock(player: 0, resource: ore) == 7000)
        // The starbase builds nothing else while advancing.
        _ = issue(&sim, .produce(structure: base, unit: A.frigate))
        _ = run(&sim, seconds: 6)
        #expect(sim.unitViews().filter { $0.archetype == A.frigate }.isEmpty)
        let events = run(&sim, seconds: 5)
        #expect(events.contains(.epochAdvanced(player: 0, epoch: 2)))
        #expect(events.contains(.epochCommissioned(station: base, player: 0, epoch: 2)))
        #expect(sim.epoch(of: 0) == 2)
        #expect(issue(&sim, .produce(structure: yard, unit: A.cruiser)).isEmpty)
        // The epoch's bonus applies.
        _ = run(&sim, seconds: 6)
        let frigate = sim.unitViews().first { $0.archetype == A.frigate }
        #expect(frigate?.maxHull == 300)
        // No further epochs defined.
        #expect(issue(&sim, .advance(structure: base)) == [.maxLevel])
    }

    @Test func losingTheStationMidAdvanceLosesIt() {
        var sim = world()
        let base = sim.spawnUnit(archetype: A.base, owner: 0, position: .zero)
        _ = sim.spawnUnit(archetype: A.yard, owner: 0, position: SIMD2(200, 0))
        _ = sim.spawnUnit(archetype: A.lab, owner: 0, position: SIMD2(-200, 0))
        _ = issue(&sim, .advance(structure: base))
        sim.pendingDeaths.append(base)
        _ = run(&sim, seconds: 12)
        #expect(sim.epoch(of: 0) == 1)
        #expect(sim.stock(player: 0, resource: ore) == 7000)
    }
}
