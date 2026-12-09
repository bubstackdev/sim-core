import Testing
@testable import SimCore

private let ore: ResourceID = 0
private let dock: UpgradeID = 0
private let hqGroup: Int32 = 1

private enum A { static let hq: ArchetypeID = 0, frigate: ArchetypeID = 1, capital: ArchetypeID = 2, builder: ArchetypeID = 3, scout: ArchetypeID = 4 }
private enum Ab { static let strike: AbilityID = 0 }

private let archetypes: [UnitArchetype] = [
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 40, hull: 10_000, shields: 0, sensorRange: 300,
                  visualID: 0, isStructure: true, buildTime: 10, cost: [ResourceAmount(ore, 1000)], builds: [A.capital],
                  abilities: [Ab.strike], limitGroup: hqGroup,
                  doctrine: [TechModifier(stat: .hull, value: 1.5, archetypes: [A.frigate])], providesUpgrades: [dock]),
    UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 3, radius: 6, hull: 200, shields: 0, visualID: 1),
    UnitArchetype(maxSpeed: 20, acceleration: 10, turnRate: 1, radius: 20, hull: 3000, shields: 0, visualID: 2,
                  buildTime: 5, requiresStationUpgrade: dock),
    UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 3, radius: 8, hull: 300, shields: 0, visualID: 3,
                  builds: [A.hq]),
    UnitArchetype(maxSpeed: 80, acceleration: 80, turnRate: 6, radius: 5, hull: 100, shields: 0, sensorRange: 250, visualID: 4),
]

private let abilities = [
    AbilityArchetype(target: .point, range: 100_000, cooldown: 240, effects: [
        .delayed(seconds: 3, radius: 100, effects: [.area(radius: 100, affects: .enemies,
                                                           effects: [.damage(amount: 150, shieldMultiplier: 1, hullMultiplier: 1)])]),
    ], needsVision: true),
]

private func world(fog: Bool = false) -> Simulation {
    var sim = Simulation(archetypes: archetypes, abilities: abilities,
                         upgrades: [UpgradeArchetype(appliesTo: [], effects: UpgradeEffects(hullMultiplier: 1.1))],
                         resources: [.stockpile], mapSize: SIMD2(3000, 3000), fogOfWar: fog, seed: 6)
    sim.setStock(player: 0, resource: ore, amount: 5000)
    sim.setLimit(player: 0, group: hqGroup, cap: 1)
    return sim
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

private func issue(_ sim: inout Simulation, _ kind: CommandKind) -> [RejectReason] {
    sim.schedule(Command(player: 0, kind: kind), at: sim.tick)
    sim.step()
    return sim.events.compactMap { if case let .commandRejected(_, r) = $0 { return r } else { return nil } }
}

@Suite struct HeadquartersTests {
    @Test func doctrineAppliesWhileItStandsAndGoesWithIt() {
        var sim = world()
        let frigate = sim.spawnUnit(archetype: A.frigate, owner: 0, position: SIMD2(300, 0))
        let builder = sim.spawnUnit(archetype: A.builder, owner: 0, position: SIMD2(-60, 0))
        #expect(issue(&sim, .build(units: [builder], structure: A.hq, position: .zero, heading: 0)).isEmpty)
        // A site doesn't count.
        #expect(sim.unitView(frigate)!.maxHull == 200)
        _ = run(&sim, seconds: 12)
        #expect(sim.unitView(frigate)!.maxHull == 300)
        #expect(sim.units[frigate]!.hull == 300)
        let hq = sim.unitViews().first { $0.archetype == A.hq }!.id
        sim.pendingDeaths.append(hq)
        _ = run(&sim, seconds: 0.1)
        #expect(sim.unitView(frigate)!.maxHull == 200)
        #expect(sim.units[frigate]!.hull == 200)
    }

    @Test func oneHeadquartersAtATimeSitesIncluded() {
        var sim = world()
        let builder = sim.spawnUnit(archetype: A.builder, owner: 0, position: SIMD2(-60, 0))
        #expect(issue(&sim, .build(units: [builder], structure: A.hq, position: .zero, heading: 0)).isEmpty)
        #expect(issue(&sim, .build(units: [builder], structure: A.hq, position: SIMD2(500, 0), heading: 0)) == [.limitReached])
    }

    @Test func headquartersBuildsCapitalsWithoutADrydock() {
        var sim = world()
        let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        #expect(sim.stationAllows(hq, A.capital))
        #expect(issue(&sim, .produce(structure: hq, unit: A.capital)).isEmpty)
    }

    @Test func superweaponMarksThenLandsAfterTheDelay() {
        var sim = world()
        let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        let victim = sim.spawnUnit(archetype: A.frigate, owner: 1, position: SIMD2(1500, 0))
        sim.schedule(Command(player: 0, kind: .useAbility(units: [hq], ability: Ab.strike, target: .point(SIMD2(1500, 0)))), at: sim.tick)
        sim.step()
        sim.step()
        #expect(sim.strikes.count == 1)
        #expect(sim.units[victim]!.hull == 200)
        let events = run(&sim, seconds: 3.1)
        #expect(events.contains { if case .strikeLanded = $0 { return true } else { return false } })
        #expect(sim.units[victim]!.hull == 50)
    }

    @Test func superweaponNeedsVision() {
        var sim = world(fog: true)
        let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: SIMD2(-1200, 0))
        _ = sim.spawnUnit(archetype: A.frigate, owner: 1, position: SIMD2(1200, 0))
        _ = run(&sim, seconds: 0.5)
        #expect(issue(&sim, .useAbility(units: [hq], ability: Ab.strike, target: .point(SIMD2(1200, 0)))) == [.notVisible])
        // A scout spots it: now it can fire.
        _ = sim.spawnUnit(archetype: A.scout, owner: 0, position: SIMD2(1100, 0))
        _ = run(&sim, seconds: 0.5)
        #expect(issue(&sim, .useAbility(units: [hq], ability: Ab.strike, target: .point(SIMD2(1200, 0)))).isEmpty)
    }
}
