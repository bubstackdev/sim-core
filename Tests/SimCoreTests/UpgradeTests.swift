import Testing
@testable import SimCore

private let ore: ResourceID = 0
private let beam = WeaponArchetype(delivery: .beam, damage: 20, range: 150, cooldown: 1)

private enum A { static let yard: ArchetypeID = 0, frigate: ArchetypeID = 1, turret: ArchetypeID = 2, depot: ArchetypeID = 3 }
private enum U { static let shields: UpgradeID = 0, hardpoint: UpgradeID = 1, slot: UpgradeID = 2, gated: UpgradeID = 3 }

private let archetypes: [UnitArchetype] = [
    // An unarmed shipyard that builds frigates.
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 1000, shields: 400, shieldRegen: 10,
                  visualID: 0, isStructure: true, buildTime: 10, builds: [A.frigate]),
    UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 3, radius: 6, hull: 200, shields: 0, visualID: 1,
                  buildTime: 4, cost: [ResourceAmount(ore, 100)]),
    // A turret: a station with a weapon and nothing to build.
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 8, hull: 600, shields: 200, weapons: [0],
                  visualID: 2, isStructure: true, buildTime: 10, cost: [ResourceAmount(ore, 300)]),
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 12, hull: 500, shields: 0, visualID: 3,
                  isStructure: true),
]

private let upgrades: [UpgradeArchetype] = [
    UpgradeArchetype(appliesTo: [A.yard, A.turret], cost: [ResourceAmount(ore, 200)], buildTime: 5, maxLevel: 2,
                     effects: UpgradeEffects(hullMultiplier: 1.5, shieldMultiplier: 2)),
    UpgradeArchetype(appliesTo: [A.yard], cost: [ResourceAmount(ore, 300)], buildTime: 5,
                     effects: UpgradeEffects(addWeapons: [0])),
    UpgradeArchetype(appliesTo: [A.yard], cost: [ResourceAmount(ore, 500)], buildTime: 5,
                     effects: UpgradeEffects(buildSlots: 1)),
    UpgradeArchetype(appliesTo: [A.yard], buildTime: 5, requires: [A.depot],
                     effects: UpgradeEffects(sensorMultiplier: 2)),
]

private func world(ore amount: Float = 5000) -> Simulation {
    var sim = Simulation(archetypes: archetypes, weapons: [beam], upgrades: upgrades, resources: [.stockpile], seed: 4)
    sim.setStock(player: 0, resource: ore, amount: amount)
    return sim
}

@discardableResult
private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

private func issue(_ sim: inout Simulation, _ kind: CommandKind) -> [SimEvent] {
    sim.schedule(Command(player: 0, kind: kind), at: sim.tick)
    sim.step()
    return sim.events
}

private func rejections(_ events: [SimEvent]) -> [RejectReason] {
    events.compactMap { if case let .commandRejected(_, r) = $0 { return r } else { return nil } }
}

@Suite struct StationUpgradeTests {
    @Test func upgradeIsPaidQueuedAndInstalledKeepingDamage() {
        var sim = world()
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
        sim.units.withValue(yard) { $0.hull = 800; $0.shields = 100; $0.lastDamagedTick = 1_000_000 }
        #expect(rejections(issue(&sim, .upgrade(structure: yard, upgrade: U.shields))).isEmpty)
        #expect(sim.stock(player: 0, resource: ore) == 4800)
        #expect(sim.productionQueues[yard]!.items == [.upgrade(U.shields)])

        let events = run(&sim, seconds: 5.5)
        #expect(events.contains(.upgradeInstalled(station: yard, upgrade: U.shields, level: 1)))
        let v = sim.unitView(yard)!
        #expect(v.maxHull == 1500 && v.maxShields == 800)
        #expect(v.hull == 1300)        // +500 max, the 200 damage stays
        #expect(v.shields == 500)      // +400 max on top of the 100 it had
        #expect(v.upgradeLevels[U.shields] == 1)
    }

    @Test func levelsCompoundAndStopAtMax() {
        var sim = world()
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
        _ = issue(&sim, .upgrade(structure: yard, upgrade: U.shields))
        _ = issue(&sim, .upgrade(structure: yard, upgrade: U.shields))
        // Two queued already: a third is refused even before either finishes.
        #expect(rejections(issue(&sim, .upgrade(structure: yard, upgrade: U.shields))) == [.maxLevel])
        run(&sim, seconds: 11)
        #expect(sim.unitView(yard)!.maxShields == 1600)   // 400 × 2 × 2
        #expect(sim.unitView(yard)!.maxHull == 2250)      // 1000 × 1.5 × 1.5
        #expect(sim.upgradeBlocker(player: 0, station: yard, upgrade: U.shields) == .maxLevel)
    }

    @Test func hardpointArmsAnUnarmedStation() {
        var sim = world()
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
        let enemy = sim.spawnUnit(archetype: A.frigate, owner: 1, position: SIMD2(100, 0))
        #expect(sim.armaments[yard] == nil)
        _ = issue(&sim, .upgrade(structure: yard, upgrade: U.hardpoint))
        run(&sim, seconds: 7)
        #expect(sim.armaments[yard]?.mounts.count == 1)
        #expect(sim.units[enemy] == nil || sim.units[enemy]!.hull < 200)
    }

    @Test func buildSlotsWorkItemsInParallel() {
        func finishTimes(slots: Bool) -> Int {
            var sim = world()
            let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
            if slots {
                _ = issue(&sim, .upgrade(structure: yard, upgrade: U.slot))
                run(&sim, seconds: 5.5)
                #expect(sim.buildSlots(yard) == 2)
            }
            _ = issue(&sim, .produce(structure: yard, unit: A.frigate))
            _ = issue(&sim, .produce(structure: yard, unit: A.frigate))
            var produced = 0, ticks = 0
            while produced < 2 && ticks < 400 {
                sim.step(); ticks += 1
                produced += sim.events.filter { if case .unitProduced = $0 { return true } else { return false } }.count
            }
            return ticks
        }
        let serial = finishTimes(slots: false), parallel = finishTimes(slots: true)
        #expect(serial >= 158 && serial <= 162)     // 4 s + 4 s
        #expect(parallel >= 78 && parallel <= 82)   // both at once
    }

    @Test func cancellingAnUpgradeRefundsIt() {
        var sim = world()
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
        _ = issue(&sim, .upgrade(structure: yard, upgrade: U.hardpoint))
        #expect(sim.stock(player: 0, resource: ore) == 4700)
        _ = issue(&sim, .cancelProduction(structure: yard, index: 0))
        #expect(sim.stock(player: 0, resource: ore) == 5000)
        #expect(sim.productionQueues[yard]!.items.isEmpty)
    }

    @Test func upgradesRespectRequirementsAndTargets() {
        var sim = world()
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
        let turret = sim.spawnUnit(archetype: A.turret, owner: 0, position: SIMD2(200, 0))
        #expect(rejections(issue(&sim, .upgrade(structure: yard, upgrade: U.gated))) == [.missingRequirement(A.depot)])
        #expect(rejections(issue(&sim, .upgrade(structure: turret, upgrade: U.hardpoint))) == [.notBuildable])
        // Turrets have a queue only because an upgrade applies to them.
        #expect(sim.productionQueues.has(turret))
        #expect(rejections(issue(&sim, .upgrade(structure: turret, upgrade: U.shields))).isEmpty)
        sim.spawnUnit(archetype: A.depot, owner: 0, position: SIMD2(-200, 0))
        #expect(rejections(issue(&sim, .upgrade(structure: yard, upgrade: U.gated))).isEmpty)
    }

    @Test func turretsDefendOnTheirOwn() {
        var sim = world()
        let turret = sim.spawnUnit(archetype: A.turret, owner: 0, position: .zero)
        let raider = sim.spawnUnit(archetype: A.frigate, owner: 1, position: SIMD2(120, 0))
        let events = run(&sim, seconds: 3)
        #expect(events.contains { if case let .beamFired(s, t, _) = $0 { return s == turret && t == raider } else { return false } })
    }

    @Test func upgradesAreDeterministic() {
        func play() -> UInt64 {
            var sim = world()
            let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
            sim.schedule(Command(player: 0, kind: .upgrade(structure: yard, upgrade: U.slot)), at: 1)
            sim.schedule(Command(player: 0, kind: .upgrade(structure: yard, upgrade: U.shields)), at: 2)
            sim.schedule(Command(player: 0, kind: .produce(structure: yard, unit: A.frigate)), at: 3)
            for _ in 0..<400 { sim.step() }
            return sim.stateHash()
        }
        #expect(play() == play())
    }
}
