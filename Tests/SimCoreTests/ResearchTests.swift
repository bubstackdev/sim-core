import Testing
@testable import SimCore

private let ore: ResourceID = 0
private let beam = WeaponArchetype(delivery: .beam, damage: 20, range: 150, cooldown: 1)

private enum A { static let lab: ArchetypeID = 0, yard: ArchetypeID = 1, frigate: ArchetypeID = 2, cruiser: ArchetypeID = 3 }
private enum T { static let doctrine: TechID = 0, armour: TechID = 1, guns: TechID = 2, speed: TechID = 3, late: TechID = 4, fast: TechID = 5 }

private let archetypes: [UnitArchetype] = [
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 16, hull: 800, shields: 0, visualID: 0,
                  isStructure: true, buildTime: 10, researches: true),
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 1000, shields: 0, visualID: 1,
                  isStructure: true, buildTime: 10, builds: [A.frigate, A.cruiser]),
    UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 3, radius: 6, hull: 200, shields: 100, weapons: [0],
                  visualID: 2, buildTime: 10, cost: [ResourceAmount(ore, 100)]),
    UnitArchetype(maxSpeed: 30, acceleration: 20, turnRate: 2, radius: 10, hull: 600, shields: 0, visualID: 3,
                  buildTime: 20, cost: [ResourceAmount(ore, 300)], requiresTechs: [[T.doctrine]]),
]

private let techs: [TechArchetype] = [
    // Unlocks the cruiser (via its requiresTechs).
    TechArchetype(cost: [ResourceAmount(ore, 200)], researchTime: 10, requires: [A.lab]),
    // +50% frigate hull. Exclusive with `guns`.
    TechArchetype(cost: [ResourceAmount(ore, 100)], researchTime: 5, exclusiveGroup: 0,
                  modifiers: [TechModifier(stat: .hull, value: 1.5, archetypes: [A.frigate])]),
    // ×2 damage for the beam. Exclusive with `armour`.
    TechArchetype(cost: [ResourceAmount(ore, 100)], researchTime: 5, exclusiveGroup: 0,
                  modifiers: [TechModifier(stat: .damage, value: 2, weapons: [0])]),
    // Frigates 25% faster and cheaper.
    TechArchetype(researchTime: 5, modifiers: [TechModifier(stat: .speed, value: 1.25, archetypes: [A.frigate]),
                                               TechModifier(stat: .cost, value: 0.5, archetypes: [A.frigate])]),
    // Needs doctrine, or either side of the exclusive pair.
    TechArchetype(researchTime: 5, requiresTechs: [[T.doctrine], [T.armour, T.guns]]),
    // Shipyards produce twice as fast.
    TechArchetype(researchTime: 5, modifiers: [TechModifier(stat: .productionSpeed, value: 2, archetypes: [A.yard])]),
]

private func world(ore amount: Float = 5000) -> Simulation {
    var sim = Simulation(archetypes: archetypes, weapons: [beam], techs: techs, resources: [.stockpile], seed: 9)
    sim.setStock(player: 0, resource: ore, amount: amount)
    return sim
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

private func issue(_ sim: inout Simulation, _ kind: CommandKind, player: PlayerID = 0) -> [SimEvent] {
    sim.schedule(Command(player: player, kind: kind), at: sim.tick)
    sim.step()
    return sim.events
}

private func rejections(_ events: [SimEvent]) -> [RejectReason] {
    events.compactMap { if case let .commandRejected(_, r) = $0 { return r } else { return nil } }
}

@Suite struct ResearchTests {
    @Test func researchIsPaidQueuedAndCompletes() {
        var sim = world()
        let lab = sim.spawnUnit(archetype: A.lab, owner: 0, position: .zero)
        #expect(rejections(issue(&sim, .research(structure: lab, tech: T.doctrine))).isEmpty)
        #expect(sim.stock(player: 0, resource: ore) == 4800)
        #expect(sim.productionQueues[lab]?.items == [.research(T.doctrine)])
        // Can't queue the same tech twice.
        #expect(rejections(issue(&sim, .research(structure: lab, tech: T.doctrine))) == [.maxLevel])
        let events = run(&sim, seconds: 10)
        #expect(events.contains(.researchCompleted(player: 0, tech: T.doctrine)))
        #expect(sim.isResearched(player: 0, tech: T.doctrine))
        #expect(!sim.isResearched(player: 1, tech: T.doctrine))
    }

    @Test func onlyResearchStationsResearch() {
        var sim = world()
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
        #expect(rejections(issue(&sim, .research(structure: yard, tech: T.speed))) == [.notBuildable])
    }

    @Test func techGatesUnits() {
        var sim = world()
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
        #expect(rejections(issue(&sim, .produce(structure: yard, unit: A.cruiser))) == [.missingTech(T.doctrine)])
        sim.grantTech(T.doctrine, player: 0)
        #expect(rejections(issue(&sim, .produce(structure: yard, unit: A.cruiser))).isEmpty)
    }

    @Test func exclusivePairLocksTheOtherSide() {
        var sim = world()
        let lab = sim.spawnUnit(archetype: A.lab, owner: 0, position: .zero)
        let lab2 = sim.spawnUnit(archetype: A.lab, owner: 0, position: SIMD2(200, 0))
        _ = issue(&sim, .research(structure: lab, tech: T.armour))
        // While one side is queued, the other can't be started elsewhere.
        #expect(rejections(issue(&sim, .research(structure: lab2, tech: T.guns))) == [.lockedOut])
        _ = run(&sim, seconds: 5)
        #expect(sim.techStatus(player: 0, tech: T.armour) == .researched)
        #expect(sim.techStatus(player: 0, tech: T.guns) == .locked)
        #expect(rejections(issue(&sim, .research(structure: lab2, tech: T.guns))) == [.lockedOut])
    }

    @Test func requirementGroupsAcceptAnyAlternative() {
        var sim = world()
        let lab = sim.spawnUnit(archetype: A.lab, owner: 0, position: .zero)
        #expect(rejections(issue(&sim, .research(structure: lab, tech: T.late))) == [.missingTech(T.doctrine)])
        sim.grantTech(T.doctrine, player: 0)
        #expect(rejections(issue(&sim, .research(structure: lab, tech: T.late))) == [.missingTech(T.armour)])
        sim.grantTech(T.guns, player: 0)
        #expect(rejections(issue(&sim, .research(structure: lab, tech: T.late))).isEmpty)
    }

    @Test func hullBonusRaisesExistingAndNewUnits() {
        var sim = world()
        let old = sim.spawnUnit(archetype: A.frigate, owner: 0, position: .zero)
        sim.units.withValue(old) { $0.hull = 150 } // 50 damage taken
        sim.grantTech(T.armour, player: 0)
        #expect(sim.unitView(old)?.maxHull == 300)
        #expect(sim.units[old]?.hull == 250) // damage taken is kept
        let fresh = sim.spawnUnit(archetype: A.frigate, owner: 0, position: SIMD2(50, 0))
        #expect(sim.units[fresh]?.hull == 300)
        // The other player is unaffected.
        let theirs = sim.spawnUnit(archetype: A.frigate, owner: 1, position: SIMD2(0, 50))
        #expect(sim.units[theirs]?.hull == 200)
    }

    @Test func damageBonusAppliesToTheWeapon() {
        var sim = world()
        sim.grantTech(T.guns, player: 0)
        let shooter = sim.spawnUnit(archetype: A.frigate, owner: 0, position: .zero)
        let victim = sim.spawnUnit(archetype: A.lab, owner: 1, position: SIMD2(60, 0))
        _ = shooter
        _ = run(&sim, seconds: 0.2)
        #expect(sim.units[victim]!.hull == 800 - 40)
    }

    @Test func costSpeedAndProductionBonuses() {
        var sim = world()
        sim.grantTech(T.speed, player: 0)
        sim.grantTech(T.fast, player: 0)
        #expect(sim.effectiveCost(player: 0, archetype: A.frigate) == [ResourceAmount(ore, 50)])
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
        _ = issue(&sim, .produce(structure: yard, unit: A.frigate))
        #expect(sim.stock(player: 0, resource: ore) == 4950)
        // 10 s build time at double production speed.
        let events = run(&sim, seconds: 5.1)
        #expect(events.contains { if case .unitProduced = $0 { return true } else { return false } })
        // Cancelling refunds the discounted price.
        _ = issue(&sim, .produce(structure: yard, unit: A.frigate))
        _ = issue(&sim, .cancelProduction(structure: yard, index: 0))
        #expect(sim.stock(player: 0, resource: ore) == 4950)
    }

    @Test func losingTheStationLosesQueuedResearchWithoutRefund() {
        var sim = world()
        let lab = sim.spawnUnit(archetype: A.lab, owner: 0, position: .zero)
        _ = issue(&sim, .research(structure: lab, tech: T.doctrine))
        sim.units.withValue(lab) { $0.hull = 0 }
        sim.pendingDeaths.append(lab)
        _ = run(&sim, seconds: 12)
        #expect(!sim.isResearched(player: 0, tech: T.doctrine))
        #expect(sim.stock(player: 0, resource: ore) == 4800)
        #expect(sim.techStatus(player: 0, tech: T.doctrine) == .available)
    }

    @Test func researchIsInTheStateHash() {
        var a = world(), b = world()
        _ = a.spawnUnit(archetype: A.lab, owner: 0, position: .zero)
        _ = b.spawnUnit(archetype: A.lab, owner: 0, position: .zero)
        #expect(a.stateHash() == b.stateHash())
        a.grantTech(T.speed, player: 0)
        #expect(a.stateHash() != b.stateHash())
    }
}

@Suite struct StructureAvoidance {
    /// Regression: ships flew straight into stations and stuck against them (separation pushed back as
    /// steering pushed in), so a miner behind a packed base never got home.
    @Test func shipsGoAroundAPackedBase() {
        let wall = UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 26, hull: 1000, shields: 0,
                                 visualID: 0, isStructure: true)
        let ship = UnitArchetype(maxSpeed: 40, acceleration: 30, turnRate: 3, radius: 9, hull: 100, shields: 0, visualID: 1)
        var sim = Simulation(archetypes: [wall, ship], seed: 2)
        // Three touching stations across the direct line.
        for y: Float in [-50, 0, 50] { sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(0, y)) }
        let s = sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(-150, 5))
        sim.schedule(Command(player: 0, kind: .move(units: [s], target: SIMD2(150, 0))), at: 0)
        for _ in 0..<(20 * 30) { sim.step() }
        #expect(SimMath.length(sim.transforms[s]!.position - SIMD2(150, 0)) < 5)
    }

    /// Regression: a constructor heading for a site inside a packed base circled the whole cluster forever, and
    /// one boxed in by its own stations never got out.
    @Test func constructorsReachSitesInsideAPackedBase() {
        let station = UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 26, hull: 1000, shields: 0,
                                    visualID: 0, isStructure: true, buildTime: 30)
        let builder = UnitArchetype(maxSpeed: 30, acceleration: 15, turnRate: 3, radius: 9, hull: 300, shields: 0,
                                    visualID: 1, builds: [0])
        var sim = Simulation(archetypes: [station, builder], seed: 3)
        // A row of stations with 24-unit gaps (the placement minimum), the site beyond them.
        for x: Float in [-76, 0, 76] { sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(x, 0)) }
        let site = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(0, 76), underConstruction: true)
        let b = sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(10, -120))
        sim.schedule(Command(player: 0, kind: .assist(units: [b], site: site)), at: 0)
        for _ in 0..<(20 * 40) { sim.step() }
        #expect((sim.constructions[site]?.progress ?? 1) > 0.2)
    }
}
