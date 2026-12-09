import Foundation
import Testing
@testable import SimCore

// Resources: 0 = ore (stockpile), 1 = crew (stockpile), 2 = officers (supply).
private let ore: ResourceID = 0, crew: ResourceID = 1, officers: ResourceID = 2

private enum A {
    static let miner: ArchetypeID = 0, hq: ArchetypeID = 1, yard: ArchetypeID = 2
    static let frigate: ArchetypeID = 3, constructor: ArchetypeID = 4, gated: ArchetypeID = 5
}

private let archetypes: [UnitArchetype] = [
    UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 4, radius: 5, hull: 100, shields: 0, visualID: 0,
                  cost: [ResourceAmount(ore, 100), ResourceAmount(officers, 1)],
                  mining: MiningSpec(resource: ore, capacity: 100, rate: 50)),
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 2000, shields: 500, visualID: 1,
                  isStructure: true, buildTime: 10, cost: [ResourceAmount(ore, 1000)], refinery: true,
                  generates: [ResourceAmount(crew, 2)], supplies: [ResourceAmount(officers, 10)],
                  builds: [A.miner, A.frigate, A.gated]),
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 15, hull: 1000, shields: 300, visualID: 2,
                  isStructure: true, buildTime: 5, cost: [ResourceAmount(ore, 300)], builds: [A.frigate]),
    UnitArchetype(maxSpeed: 50, acceleration: 50, turnRate: 4, radius: 6, hull: 200, shields: 100, visualID: 3,
                  buildTime: 2, cost: [ResourceAmount(ore, 100), ResourceAmount(crew, 10), ResourceAmount(officers, 3)]),
    UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 4, radius: 6, hull: 200, shields: 0, visualID: 4,
                  cost: [ResourceAmount(officers, 1)], builds: [A.yard]),
    UnitArchetype(maxSpeed: 50, acceleration: 50, turnRate: 4, radius: 6, hull: 200, shields: 0, visualID: 5,
                  buildTime: 2, cost: [ResourceAmount(ore, 50)], requires: [A.yard]),
]

private func world(ore amount: Float = 0, crew crewAmount: Float = 0) -> Simulation {
    var sim = Simulation(archetypes: archetypes, resources: [.stockpile, .stockpile, .supply],
                         mapSize: SIMD2(2000, 2000), seed: 11)
    sim.setStock(player: 0, resource: ore, amount: amount)
    sim.setStock(player: 0, resource: crew, amount: crewAmount)
    return sim
}

@discardableResult
private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) {
        sim.step()
        all += sim.events
    }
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

@Suite struct Mining {
    @Test func minersCycleOreToRefinery() {
        var sim = world()
        sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        let miner = sim.spawnUnit(archetype: A.miner, owner: 0, position: SIMD2(40, 0))
        let deposit = sim.spawnDeposit(resource: ore, amount: 5000, position: SIMD2(200, 0), radius: 20)
        let events = run(&sim, seconds: 40)

        let delivered = events.filter { if case .delivered = $0 { return true } else { return false } }.count
        #expect(delivered >= 2)
        let stock = sim.stock(player: 0, resource: ore)
        #expect(stock > 0)
        // Ore is conserved: everything taken from the deposit is banked or in the hold.
        let mined = 5000 - sim.deposits[deposit]!.remaining
        #expect(abs(mined - (stock + sim.miners[miner]!.cargo)) < 0.01)
    }

    @Test func richFieldsMineFaster() {
        // Same distance, one field twice as rich: its miner fills its hold in half the time.
        func mined(richness: Float) -> Float {
            var sim = world()
            sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
            let miner = sim.spawnUnit(archetype: A.miner, owner: 0, position: SIMD2(160, 0))
            let deposit = sim.spawnDeposit(resource: ore, amount: 5000, position: SIMD2(200, 0), radius: 20, richness: richness)
            _ = issue(&sim, .mine(units: [miner], deposit: deposit))
            run(&sim, seconds: 1.5)
            return 5000 - sim.deposits[deposit]!.remaining
        }
        let plain = mined(richness: 1), rich = mined(richness: 2)
        #expect(plain > 5)
        #expect(abs(rich - 2 * plain) < plain * 0.15)
    }

    @Test func minerMovesOnWhenDepositRunsDry() {
        var sim = world()
        sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        let miner = sim.spawnUnit(archetype: A.miner, owner: 0, position: SIMD2(40, 0))
        let small = sim.spawnDeposit(resource: ore, amount: 150, position: SIMD2(120, 0), radius: 20)
        let big = sim.spawnDeposit(resource: ore, amount: 5000, position: SIMD2(-250, 0), radius: 20)
        let events = run(&sim, seconds: 45)
        #expect(sim.deposits[small]!.remaining == 0)
        #expect(events.contains(.depositDepleted(id: small)))
        #expect(sim.miners[miner]!.deposit == big)
        #expect(sim.deposits[big]!.remaining < 5000)
    }

    @Test func withoutRefineryCargoWaits() {
        var sim = world()
        let miner = sim.spawnUnit(archetype: A.miner, owner: 0, position: SIMD2(40, 0))
        sim.spawnDeposit(resource: ore, amount: 5000, position: SIMD2(120, 0), radius: 20)
        run(&sim, seconds: 20)
        #expect(sim.miners[miner]!.cargo == 100)
        #expect(sim.miners[miner]!.phase == .toRefinery)
        #expect(sim.stock(player: 0, resource: ore) == 0)
    }

    @Test func viewReportsTheModifiedHoldCapacity() {
        var sim = world()
        sim.setStandingModifiers(player: 0, [TechModifier(stat: .cargo, value: 1.5, archetypes: [A.miner])])
        let miner = sim.spawnUnit(archetype: A.miner, owner: 0, position: SIMD2(40, 0))
        sim.spawnDeposit(resource: ore, amount: 5000, position: SIMD2(120, 0), radius: 20)
        run(&sim, seconds: 20)
        let view = sim.unitView(miner)
        #expect(view?.cargoCapacity == 150)
        #expect(view?.cargo == view?.cargoCapacity)
    }

    @Test func moveOrderInterruptsMiningAndKeepsCargo() {
        var sim = world()
        let miner = sim.spawnUnit(archetype: A.miner, owner: 0, position: SIMD2(40, 0))
        let deposit = sim.spawnDeposit(resource: ore, amount: 5000, position: SIMD2(120, 0), radius: 20)
        run(&sim, seconds: 2.5)
        let cargo = sim.miners[miner]!.cargo
        #expect(cargo > 0 && cargo < 100)
        _ = issue(&sim, .move(units: [miner], target: SIMD2(-200, 0)))
        run(&sim, seconds: 3)
        #expect(sim.miners[miner]!.phase == .idle)
        #expect(sim.miners[miner]!.cargo == cargo)
        // An explicit mine order puts it back to work.
        _ = issue(&sim, .mine(units: [miner], deposit: deposit))
        #expect(sim.miners[miner]!.phase == .toDeposit)
    }
}

@Suite struct Production {
    @Test func shortfallsTrackAvailableStockAndReservedSupply() {
        var sim = world(ore: 500, crew: 100)
        let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        for _ in 0..<3 { _ = issue(&sim, .produce(structure: hq, unit: A.frigate)) }
        sim.setStock(player: 0, resource: ore, amount: 94.25)
        sim.setStock(player: 0, resource: crew, amount: 5)
        let cost = sim.effectiveCost(player: 0, archetype: A.frigate)
        func shortages() -> [Float] {
            cost.map { sim.costShortfall(player: 0, cost: $0) }
        }

        #expect(shortages() == [5.75, 5, 2])
        #expect(sim.productionBlocker(player: 0, structure: hq, unit: A.frigate) == .insufficient(ore))
        sim.setStock(player: 0, resource: ore, amount: 100)
        sim.setStock(player: 0, resource: crew, amount: 10)
        #expect(shortages() == [0, 0, 2])
        #expect(sim.productionBlocker(player: 0, structure: hq, unit: A.frigate) == .supplyCapped(officers))
        _ = issue(&sim, .cancelProduction(structure: hq, index: 2))
        #expect(shortages() == [0, 0, 0])
        #expect(sim.productionBlocker(player: 0, structure: hq, unit: A.frigate) == nil)
    }

    @Test func secondOrderInTheSameTickReportsItsProductionContext() {
        var sim = world(ore: 100, crew: 10)
        let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        let order = Command(player: 0, kind: .produce(structure: hq, unit: A.frigate))
        sim.schedule(order, at: sim.tick)
        sim.schedule(order, at: sim.tick)
        sim.step()

        #expect(sim.productionQueues[hq]?.items == [.unit(A.frigate)])
        #expect(rejections(sim.events) == [.insufficient(ore)])
        #expect(sim.events.contains(.productionRejected(player: 0, station: hq, unit: A.frigate)))
    }

    @Test func producePaysUpFrontAndSpawnsAtRally() {
        var sim = world(ore: 500, crew: 100)
        let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        _ = issue(&sim, .setRally(structures: [hq], point: SIMD2(0, 150)))
        let events = issue(&sim, .produce(structure: hq, unit: A.frigate))
        #expect(rejections(events).isEmpty)
        #expect(sim.stock(player: 0, resource: ore) == 400)
        #expect(sim.supplyUsed(player: 0, resource: officers) == 3)

        let later = run(&sim, seconds: 2.5)
        let produced = later.compactMap { if case let .unitProduced(id, _, _) = $0 { return id } else { return nil } }
        #expect(produced.count == 1)
        let frigate = try! #require(produced.first)
        #expect(sim.units[frigate]?.archetype == A.frigate)
        #expect(sim.moveOrders[frigate]?.target == SIMD2(0, 150))
        #expect(sim.productionQueues[hq]!.items.isEmpty)
    }

    @Test func supplyCapAndFundsAreEnforced() {
        var sim = world(ore: 10_000, crew: 1000)
        let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        for _ in 0..<3 { #expect(rejections(issue(&sim, .produce(structure: hq, unit: A.frigate))).isEmpty) }
        // 9 of 10 officers committed.
        #expect(rejections(issue(&sim, .produce(structure: hq, unit: A.frigate))) == [.supplyCapped(officers)])

        var broke = world(ore: 50, crew: 1000)
        let hq2 = broke.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        #expect(rejections(issue(&broke, .produce(structure: hq2, unit: A.frigate))) == [.insufficient(ore)])
        #expect(broke.stock(player: 0, resource: ore) == 50)
    }

    @Test func queueIsCappedAndCancelRefunds() {
        var sim = world(ore: 10_000, crew: 1000)
        let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        for _ in 0..<5 { _ = issue(&sim, .produce(structure: hq, unit: A.miner)) }
        #expect(sim.productionQueues[hq]!.items.count == 5)
        #expect(rejections(issue(&sim, .produce(structure: hq, unit: A.miner))) == [.queueFull])
        let before = sim.stock(player: 0, resource: ore)
        _ = issue(&sim, .cancelProduction(structure: hq, index: 4))
        #expect(sim.stock(player: 0, resource: ore) == before + 100)
        #expect(sim.productionQueues[hq]!.items.count == 4)
    }

    @Test func cancelsIdenticalShipsAtTheirOwnPricesAfterReload() throws {
        var sim = world(ore: 500, crew: 100)
        let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        let buy = Command(player: 0, kind: .produce(structure: hq, unit: A.frigate))
        sim.apply(buy)
        sim.setStandingModifiers(player: 0, [TechModifier(stat: .cost, value: 0.7, archetypes: [A.frigate])])
        sim.apply(buy)
        #expect(sim.stock(player: 0, resource: ore) == 330)
        #expect(sim.stock(player: 0, resource: crew) == 83)
        #expect(sim.supplyUsed(player: 0, resource: officers) == 6)

        // An epoch goes to the head of the queue. Remove it before canceling the two ships out of order.
        sim.productionQueues.withValue(hq) { $0.prepend(.advance(2)) }
        let data = try PropertyListEncoder().encode(sim)
        var loaded = try PropertyListDecoder().decode(Simulation.self, from: data)
        #expect(loaded.stateHash() == sim.stateHash())
        loaded.setStandingModifiers(player: 0, [TechModifier(stat: .cost, value: 1.4, archetypes: [A.frigate])])
        loaded.apply(Command(player: 0, kind: .cancelProduction(structure: hq, index: 0)))
        loaded.apply(Command(player: 0, kind: .cancelProduction(structure: hq, index: 1)))
        #expect(loaded.stock(player: 0, resource: ore) == 400)
        #expect(loaded.stock(player: 0, resource: crew) == 90)
        #expect(loaded.supplyUsed(player: 0, resource: officers) == 3)
        loaded.apply(Command(player: 0, kind: .cancelProduction(structure: hq, index: 0)))
        #expect(loaded.stock(player: 0, resource: ore) == 500)
        #expect(loaded.stock(player: 0, resource: crew) == 100)
        #expect(loaded.supplyUsed(player: 0, resource: officers) == 0)
    }

    @Test func legacyEntryUsesCurrentPriceWhileFreeNewEntryKeepsItsZeroPrice() throws {
        var sim = world(ore: 500, crew: 100)
        let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        sim.productionQueues.withValue(hq) { $0.append(.unit(A.frigate)) }
        let legacyData = try PropertyListEncoder().encode(sim)
        sim = try PropertyListDecoder().decode(Simulation.self, from: legacyData)

        sim.setStandingModifiers(player: 0, [TechModifier(stat: .cost, value: 0, archetypes: [A.frigate])])
        sim.apply(Command(player: 0, kind: .produce(structure: hq, unit: A.frigate)))
        let mixedData = try PropertyListEncoder().encode(sim)
        sim = try PropertyListDecoder().decode(Simulation.self, from: mixedData)
        sim.setStandingModifiers(player: 0, [TechModifier(stat: .cost, value: 0.8, archetypes: [A.frigate])])

        sim.apply(Command(player: 0, kind: .cancelProduction(structure: hq, index: 1)))
        #expect(sim.stock(player: 0, resource: ore) == 500)
        sim.apply(Command(player: 0, kind: .cancelProduction(structure: hq, index: 0)))
        #expect(sim.stock(player: 0, resource: ore) == 580)
        #expect(sim.stock(player: 0, resource: crew) == 108)
    }

    @Test func requirementsGateProduction() {
        var sim = world(ore: 10_000)
        let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        #expect(rejections(issue(&sim, .produce(structure: hq, unit: A.gated))) == [.missingRequirement(A.yard)])
        sim.spawnUnit(archetype: A.yard, owner: 0, position: SIMD2(200, 0))
        #expect(rejections(issue(&sim, .produce(structure: hq, unit: A.gated))).isEmpty)
    }

    @Test func structuresGenerateIncome() {
        var sim = world()
        sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        run(&sim, seconds: 10)
        #expect(abs(sim.stock(player: 0, resource: crew) - 20) < 0.01)
        #expect(sim.supplyCap(player: 0, resource: officers) == 10)
    }
}

@Suite struct Construction {
    @Test func constructorBuildsAStructure() {
        var sim = world(ore: 1000)
        let builder = sim.spawnUnit(archetype: A.constructor, owner: 0, position: .zero)
        let events = issue(&sim, .build(units: [builder], structure: A.yard, position: SIMD2(150, 0), heading: 0))
        #expect(rejections(events).isEmpty)
        #expect(sim.stock(player: 0, resource: ore) == 700)
        let site = try! #require(events.compactMap { if case let .constructionStarted(id, _) = $0 { return id } else { return nil } }.first)
        #expect(sim.constructions.has(site))
        #expect(sim.units[site]!.hull == 100) // 10% of max
        #expect(!sim.hasCompleted(player: 0, archetype: A.yard))

        let later = run(&sim, seconds: 12)
        #expect(later.contains(.constructionCompleted(id: site, owner: 0)))
        #expect(!sim.constructions.has(site))
        #expect(sim.units[site]!.hull == 1000)
        #expect(sim.units[site]!.shields == 300)
        #expect(sim.buildOrders[builder] == nil)
        #expect(sim.hasCompleted(player: 0, archetype: A.yard))
        // Structures never move, even with ships pressing against them.
        #expect(sim.transforms[site]!.position == SIMD2(150, 0))
    }

    @Test func invalidPlacementIsRejectedWithoutPayment() {
        var sim = world(ore: 1000)
        sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        sim.spawnDeposit(resource: ore, amount: 100, position: SIMD2(-200, 0), radius: 30)
        let builder = sim.spawnUnit(archetype: A.constructor, owner: 0, position: SIMD2(0, 80))
        for spot in [SIMD2<Float>(20, 0), SIMD2(-200, 20), SIMD2(990, 0)] {
            #expect(rejections(issue(&sim, .build(units: [builder], structure: A.yard, position: spot, heading: 0)))
                    == [.invalidPlacement])
        }
        #expect(sim.stock(player: 0, resource: ore) == 1000)
    }

    @Test func sitesDoNothingUntilComplete() {
        var sim = world(ore: 10_000)
        let site = sim.spawnUnit(archetype: A.hq, owner: 0, position: SIMD2(300, 0), underConstruction: true)
        run(&sim, seconds: 5)
        #expect(sim.stock(player: 0, resource: crew) == 0)
        #expect(sim.supplyCap(player: 0, resource: officers) == 0)
        #expect(rejections(issue(&sim, .produce(structure: site, unit: A.miner))) == [.notBuildable])
    }

    @Test func economyIsDeterministic() {
        func play() -> UInt64 {
            var sim = world(ore: 3000, crew: 300)
            let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
            let builder = sim.spawnUnit(archetype: A.constructor, owner: 0, position: SIMD2(0, 60))
            for i in 0..<3 { sim.spawnUnit(archetype: A.miner, owner: 0, position: SIMD2(40, Float(i) * 12)) }
            sim.spawnDeposit(resource: ore, amount: 2000, position: SIMD2(220, 40), radius: 25)
            sim.spawnDeposit(resource: ore, amount: 2000, position: SIMD2(-240, -60), radius: 25)
            sim.schedule(Command(player: 0, kind: .produce(structure: hq, unit: A.miner)), at: 5)
            sim.schedule(Command(player: 0, kind: .build(units: [builder], structure: A.yard,
                                                         position: SIMD2(0, 220), heading: 0)), at: 10)
            for _ in 0..<1200 { sim.step() }
            return sim.stateHash()
        }
        #expect(play() == play())
    }
}

@Suite struct StandingModifierTests {
    /// A faction variant's modifiers: hull ×5 on everything, officers ×4 on frigates.
    @Test func standingModifiersScaleHullAndSupplyCost() {
        var sim = world(ore: 10_000, crew: 1000)
        let hq = sim.spawnUnit(archetype: A.hq, owner: 0, position: .zero)
        let frigate = sim.spawnUnit(archetype: A.frigate, owner: 0, position: SIMD2(100, 0))
        sim.setStandingModifiers(player: 0, [
            TechModifier(stat: .hull, value: 5),
            TechModifier(stat: .supplyCost, value: 4, archetypes: [A.frigate]),
        ])
        // Max hull ×5, and the existing frigate's hull grew with it.
        #expect(sim.unitViews().first { $0.id == frigate }?.maxHull == 1000)
        #expect(sim.unitViews().first { $0.id == frigate }?.hull == 1000)
        // Officers: the frigate now holds 12 of the HQ's 10 → over the cap; another is refused.
        #expect(sim.supplyUsed(player: 0, resource: officers) == 12)
        #expect(sim.effectiveCost(player: 0, archetype: A.frigate).first { $0.resource == officers }?.amount == 12)
        #expect(sim.buildBlocker(player: 0, archetype: A.frigate) == .supplyCapped(officers))
        // Stockpile costs are untouched.
        #expect(sim.effectiveCost(player: 0, archetype: A.frigate).first { $0.resource == ore }?.amount == 100)
        _ = hq
    }
}
