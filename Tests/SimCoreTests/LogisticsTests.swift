import Foundation
import Testing
@testable import SimCore

// Roster wave 3 logistics: crew ferries, crew habitats, Spawn-Hives growing craft, trophy halls, gestation vats.

private let barb = WeaponArchetype(delivery: .beam, damage: 20, range: 120, cooldown: 1)
private let crewRes: ResourceID = 0, kyrium: ResourceID = 1, veridium: ResourceID = 2

private enum A {
    static let courier: ArchetypeID = 0, ship: ArchetypeID = 1, habitat: ArchetypeID = 2, yard: ArchetypeID = 3
    static let hive: ArchetypeID = 4, mote: ArchetypeID = 5, hall: ArchetypeID = 6, vat: ArchetypeID = 7
    static let boarder: ArchetypeID = 8, victim: ArchetypeID = 9
}

private let archetypes: [UnitArchetype] = {
    var list = [
        UnitArchetype(maxSpeed: 80, acceleration: 80, turnRate: 6, radius: 6, hull: 600, shields: 0, sensorRange: 300, visualID: 0),
        UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 4, radius: 8, hull: 1000, shields: 0, sensorRange: 300, visualID: 1),
        UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 4000, shields: 0, visualID: 2,
                      isStructure: true, generates: [ResourceAmount(crewRes, 3.5)]),
        UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 5000, shields: 0, visualID: 3,
                      isStructure: true, builds: [1]),
        UnitArchetype(maxSpeed: 30, acceleration: 20, turnRate: 2, radius: 18, hull: 3000, shields: 0, sensorRange: 300,
                      weapons: [0], visualID: 4,
                      hangar: HangarSpec(craft: 5, capacity: 8, rebuildTime: 12, launchRange: 300, leash: 400, startsEmpty: true)),
        UnitArchetype(maxSpeed: 70, acceleration: 70, turnRate: 6, radius: 4, hull: 200, shields: 0, sensorRange: 200,
                      weapons: [0], visualID: 5),
        UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 22, hull: 6000, shields: 0, visualID: 6, isStructure: true),
        UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 4800, shields: 0, visualID: 7,
                      isStructure: true, generates: [ResourceAmount(veridium, 0.6)], aura: Aura(radius: 300, repairPerSecond: 5)),
        UnitArchetype(maxSpeed: 60, acceleration: 60, turnRate: 4, radius: 6, hull: 1000, shields: 0, sensorRange: 300, visualID: 8),
        UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 8, hull: 1000, shields: 0, visualID: 9,
                      cost: [ResourceAmount(kyrium, 800)]),
    ]
    list[0].crew = 10
    list[0].ferry = FerrySpec(capacity: 60, rate: 6)
    list[1].crew = 100
    list[2].crew = 300
    list[2].crewDepot = true
    list[3].crew = 30
    list[6].crew = 200
    list[6].trophy = TrophySpec(resource: kyrium, share: 0.25, damagePerStack: 0.03, maxStacks: 5)
    list[8].crew = 40
    list[8].boarding = BoardingSpec(party: 12)
    list[9].crew = 20
    return list
}()

private func world() -> Simulation {
    var sim = Simulation(archetypes: archetypes, weapons: [barb], resources: [.stockpile, .stockpile, .stockpile],
                         playerCount: 2, seed: 11)
    sim.setCrewResource(crewRes)
    return sim
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

private func order(_ sim: inout Simulation, _ player: PlayerID, _ kind: CommandKind) {
    sim.schedule(Command(player: player, kind: kind), at: sim.tick)
    sim.step()
}

@Suite struct LogisticsTests {
    // MARK: Courier and habitat

    @Test func courierLoadsAtADockAndRefillsAShipInTheField() {
        var sim = world()
        sim.spawnUnit(archetype: A.habitat, owner: 0, position: .zero)
        let ship = sim.spawnUnit(archetype: A.ship, owner: 0, position: SIMD2(1500, 0))
        sim.units.withValue(ship) { $0.crew = 40 }
        let courier = sim.spawnUnit(archetype: A.courier, owner: 0, position: SIMD2(60, 0))
        sim.setStock(player: 0, resource: crewRes, amount: 200)
        _ = run(&sim, seconds: 70)
        // Delivered most of the 60 missing (paid from the stockpile, plus what the habitat made meanwhile).
        #expect(sim.units[ship]!.crew >= 90, "crew \(sim.units[ship]!.crew) ferried \(sim.logistics(of: 0).crewFerried) phase \(String(describing: sim.ferry(of: courier)))")
        #expect(sim.logistics(of: 0).crewFerried >= 50)
        #expect(sim.ferry(of: courier) != nil)
        // The stockpile paid for it: 200 + ~245 generated - ferried - cargo still aboard.
        let aboard = sim.ferry(of: courier)!.cargo
        let generated: Float = 3.5 * 70
        #expect(abs(sim.stock(player: 0, resource: crewRes) - (200 + generated - sim.logistics(of: 0).crewFerried - aboard)) < 3)
    }

    @Test func courierLeavesShipsAtFullCrewAlone() {
        var sim = world()
        sim.spawnUnit(archetype: A.habitat, owner: 0, position: .zero)
        let ship = sim.spawnUnit(archetype: A.ship, owner: 0, position: SIMD2(1200, 0))
        sim.spawnUnit(archetype: A.courier, owner: 0, position: SIMD2(60, 0))
        sim.setStock(player: 0, resource: crewRes, amount: 200)
        _ = run(&sim, seconds: 30)
        #expect(sim.units[ship]!.crew == 100)
        #expect(sim.logistics(of: 0).crewFerried == 0)
    }

    @Test func aFerryOrderServesThatShipFirst() {
        var sim = world()
        sim.spawnUnit(archetype: A.habitat, owner: 0, position: .zero)
        let near = sim.spawnUnit(archetype: A.ship, owner: 0, position: SIMD2(700, 0))
        let far = sim.spawnUnit(archetype: A.ship, owner: 0, position: SIMD2(-1400, 0))
        sim.units.withValue(near) { $0.crew = 50 }
        sim.units.withValue(far) { $0.crew = 50 }
        let courier = sim.spawnUnit(archetype: A.courier, owner: 0, position: SIMD2(60, 0))
        sim.setStock(player: 0, resource: crewRes, amount: 300)
        order(&sim, 0, .ferry(units: [courier], target: far))
        #expect(sim.ferry(of: courier)?.ordered == far)
        _ = run(&sim, seconds: 40)
        #expect(sim.units[far]!.crew > 50)
        #expect(sim.units[near]!.crew == 50)
    }

    @Test func aPlainOrderBorrowsTheCourierUntilItsDone() {
        var sim = world()
        sim.spawnUnit(archetype: A.habitat, owner: 0, position: .zero)
        let courier = sim.spawnUnit(archetype: A.courier, owner: 0, position: SIMD2(60, 0))
        sim.setStock(player: 0, resource: crewRes, amount: 300)
        order(&sim, 0, .move(units: [courier], target: SIMD2(600, 0)))
        #expect(sim.ferry(of: courier)?.phase == .manual)
        _ = run(&sim, seconds: 15)
        // There, the move is done: back to work (it goes to load up).
        #expect(sim.ferry(of: courier)?.phase != .manual)
    }

    @Test func habitatGeneratesCrewAndRefillsShipsNearby() {
        var sim = world()
        sim.spawnUnit(archetype: A.habitat, owner: 0, position: .zero)
        _ = run(&sim, seconds: 10)
        #expect(abs(sim.stock(player: 0, resource: crewRes) - 35) < 0.5)
        let ship = sim.spawnUnit(archetype: A.ship, owner: 0, position: SIMD2(100, 0))
        sim.units.withValue(ship) { $0.crew = 50 }
        _ = run(&sim, seconds: 5)
        #expect(sim.units[ship]!.crew > 55)
    }

    // MARK: Spawn-Hive

    @Test func spawnHiveGrowsCraftOneAtATimeUpToItsCap() {
        var sim = world()
        let hive = sim.spawnUnit(archetype: A.hive, owner: 0, position: .zero)
        #expect(sim.hangar(of: hive)?.docked == 0)
        _ = run(&sim, seconds: 12.5)
        #expect(sim.hangar(of: hive)?.docked == 1)
        _ = run(&sim, seconds: 100)
        #expect(sim.hangar(of: hive)?.docked == 8)
        _ = run(&sim, seconds: 60)
        #expect(sim.hangar(of: hive)?.docked == 8)
        #expect(sim.logistics(of: 0).craftsGrown == 8)
    }

    @Test func spawnHiveLaunchesItsGrownCraftAtEnemies() {
        var sim = world()
        let hive = sim.spawnUnit(archetype: A.hive, owner: 0, position: .zero)
        _ = run(&sim, seconds: 37)
        #expect(sim.hangar(of: hive)?.docked == 3)
        sim.spawnUnit(archetype: A.ship, owner: 1, position: SIMD2(250, 0))
        _ = run(&sim, seconds: 1)
        #expect(sim.hangar(of: hive)?.docked == 0)
        #expect(sim.hangar(of: hive)?.launched.count == 3)
    }

    // MARK: Trophy hall

    @Test func trophyHallPaysAndStacksOnCaptures() {
        var sim = world()
        sim.spawnUnit(archetype: A.hall, owner: 0, position: SIMD2(-500, 0))
        sim.scriptTrophyCapture(by: 0, archetype: A.victim)
        #expect(abs(sim.stock(player: 0, resource: kyrium) - 200) < 0.01) // 25% of 800
        #expect(sim.logistics(of: 0).trophyStacks == 1)
        #expect(abs(sim.trophyFactor(0) - 1.03) < 1e-5)
        for _ in 0..<6 { sim.scriptTrophyCapture(by: 0, archetype: A.victim) }
        #expect(sim.logistics(of: 0).trophyStacks == 5)
        #expect(abs(sim.trophyFactor(0) - 1.15) < 1e-5)
        #expect(sim.logistics(of: 0).trophiesTaken == 7)
        // Weapon damage carries the bonus.
        #expect(abs(sim.techDamage(0, A.ship, 0) - 1.15) < 1e-5)
        #expect(sim.techDamage(1, A.ship, 0) == 1)
    }

    @Test func aRealBoardingCapturePaysTheHall() {
        var sim = world()
        sim.spawnUnit(archetype: A.hall, owner: 0, position: SIMD2(-800, 0))
        let boarders = (0..<3).map { sim.spawnUnit(archetype: A.boarder, owner: 0, position: SIMD2(Float($0) * 15, -60)) }
        let v = sim.spawnUnit(archetype: A.victim, owner: 1, position: .zero)
        order(&sim, 0, .board(units: boarders, target: v))
        _ = run(&sim, seconds: 30)
        #expect(sim.units[v]?.owner == 0)
        #expect(sim.logistics(of: 0).trophyStacks == 1)
        #expect(abs(sim.stock(player: 0, resource: kyrium) - 200) < 0.01)
    }

    @Test func noHallNoTrophies() {
        var sim = world()
        sim.scriptTrophyCapture(by: 0, archetype: A.victim)
        #expect(sim.logistics(of: 0).trophyStacks == 0)
        #expect(sim.stock(player: 0, resource: kyrium) == 0)
    }

    @Test func stacksAreLostWhenTheHallFalls() {
        var sim = world()
        let hall = sim.spawnUnit(archetype: A.hall, owner: 0, position: SIMD2(-500, 0))
        for _ in 0..<3 { sim.scriptTrophyCapture(by: 0, archetype: A.victim) }
        #expect(sim.logistics(of: 0).trophyStacks == 3)
        sim.scriptDestroy(hall)
        _ = run(&sim, seconds: 2)
        #expect(sim.logistics(of: 0).trophyStacks == 0)
        #expect(sim.trophyFactor(0) == 1)
        // The bounty already paid stays paid.
        #expect(abs(sim.stock(player: 0, resource: kyrium) - 600) < 0.01)
    }

    // MARK: Gestation vat

    @Test func vatGeneratesVeridiumAndRegrowsShipsNearby() {
        var sim = world()
        sim.spawnUnit(archetype: A.vat, owner: 0, position: .zero)
        let ship = sim.spawnUnit(archetype: A.ship, owner: 0, position: SIMD2(150, 0))
        sim.units.withValue(ship) { $0.hull = 500 }
        _ = run(&sim, seconds: 10)
        #expect(abs(sim.stock(player: 0, resource: veridium) - 6) < 0.1)
        #expect(sim.units[ship]!.hull >= 540)
    }

    // MARK: Saves and determinism

    @Test func logisticsStateSurvivesASaveAndHashes() throws {
        var sim = world()
        sim.spawnUnit(archetype: A.habitat, owner: 0, position: .zero)
        sim.spawnUnit(archetype: A.hall, owner: 0, position: SIMD2(-500, 0))
        let ship = sim.spawnUnit(archetype: A.ship, owner: 0, position: SIMD2(900, 0))
        sim.units.withValue(ship) { $0.crew = 40 }
        sim.spawnUnit(archetype: A.courier, owner: 0, position: SIMD2(60, 0))
        sim.spawnUnit(archetype: A.hive, owner: 1, position: SIMD2(0, 1500))
        sim.setStock(player: 0, resource: crewRes, amount: 100)
        sim.scriptTrophyCapture(by: 0, archetype: A.victim)
        _ = run(&sim, seconds: 20)
        let copy = try JSONDecoder().decode(Simulation.self, from: JSONEncoder().encode(sim))
        #expect(copy.stateHash() == sim.stateHash())
        #expect(copy.logistics(of: 0) == sim.logistics(of: 0))
        var a = sim, b = copy
        _ = run(&a, seconds: 20)
        _ = run(&b, seconds: 20)
        #expect(a.stateHash() == b.stateHash())
        // Trophy stacks change the hash.
        var c = sim
        c.scriptTrophyCapture(by: 0, archetype: A.victim)
        #expect(c.stateHash() != sim.stateHash())
    }
}
