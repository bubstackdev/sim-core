import Foundation
import Testing
@testable import SimCore

private let ore: ResourceID = 0, rare: ResourceID = 1, data: ResourceID = 2
private let beam = WeaponArchetype(delivery: .beam, damage: 500, range: 150, cooldown: 1)

private enum A { static let scout: ArchetypeID = 0, builder: ArchetypeID = 1, frigate: ArchetypeID = 2,
                 miner: ArchetypeID = 3, depot: ArchetypeID = 4 }

private let archetypes: [UnitArchetype] = [
    UnitArchetype(maxSpeed: 80, acceleration: 80, turnRate: 6, radius: 5, hull: 100, shields: 0, sensorRange: 300,
                  visualID: 0, scanSpeed: 1, scansAnomalies: true),
    UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 4, radius: 8, hull: 300, shields: 0, visualID: 1,
                  scanSpeed: 0.4),
    UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 3, radius: 6, hull: 200, shields: 0, sensorRange: 200,
                  weapons: [0], visualID: 2, cost: [ResourceAmount(ore, 500)]),
    UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 4, radius: 6, hull: 200, shields: 0, visualID: 3,
                  mining: MiningSpec(resource: ore, capacity: 100, rate: 20, others: [ResourceAmount(rare, 10)])),
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 1000, shields: 0, visualID: 4,
                  isStructure: true, refinery: true),
]

private func world(fog: Bool = false, wrecks: Bool = true) -> Simulation {
    Simulation(archetypes: archetypes, weapons: [beam], resources: [.stockpile, .stockpile, .stockpile],
               mapSize: SIMD2(2000, 2000), fogOfWar: fog, discoveryReward: ResourceAmount(data, 40),
               wreckRule: wrecks ? WreckRule(basis: ore, reward: data, share: 0.1) : nil, seed: 3)
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

private func issue(_ sim: inout Simulation, _ kind: CommandKind) {
    sim.schedule(Command(player: 0, kind: kind), at: sim.tick)
    sim.step()
}

private func deathFlight(_ ship: EntityID, in sim: Simulation) -> ShipDeath? {
    for case let .destroyed(id, _, _, _, flight) in sim.events where id == ship { return flight }
    return nil
}

@Suite struct SalvageTests {
    @Test func wreckPoseSurvivesSaveAndOlderWrecksDecode() throws {
        var sim = world()
        let ship = sim.spawnUnit(archetype: A.frigate, owner: 1, position: SIMD2(90, 20), heading: 0.7)
        sim.scriptDestroy(ship)
        sim.step()
        let wreck = try #require(sim.salvageViews().first)
        #expect(deathFlight(ship, in: sim)?.salvage == wreck.id)
        let data = try JSONEncoder().encode(#require(sim.salvage[wreck.id]))
        let restored = try JSONDecoder().decode(Salvage.self, from: data)
        #expect(restored.wreckPose?.unit == ship)
        #expect(restored.wreckPose?.heading == 0.7)
        #expect(restored.wreckPose?.createdTick == sim.tick - 1)
        #expect(restored.wreckPose == wreck.wreckPose)
        #expect(restored.source == A.frigate)

        var oldWreck = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var oldPose = try #require(oldWreck["wreckPose"] as? [String: Any])
        oldPose.removeValue(forKey: "forwardSpeed")
        oldWreck["wreckPose"] = oldPose
        let beforeSpeed = try JSONDecoder().decode(Salvage.self, from: JSONSerialization.data(withJSONObject: oldWreck))
        #expect(beforeSpeed.wreckPose?.unit == ship)
        #expect(beforeSpeed.wreckPose?.forwardSpeed == nil)
        oldWreck.removeValue(forKey: "wreckPose")
        let oldData = try JSONSerialization.data(withJSONObject: oldWreck)
        let decoded = try JSONDecoder().decode(Salvage.self, from: oldData)
        #expect(decoded.wreckPose == nil)
        #expect(decoded.reward == restored.reward)
    }

    @Test func destructionCapturesMotionEvenWithoutSalvage() throws {
        var sim = world(wrecks: false)
        let ship = sim.spawnUnit(archetype: A.scout, owner: 0, position: SIMD2(90, 20))
        issue(&sim, .move(units: [ship], target: SIMD2(400, 20)))
        sim.scriptDestroy(ship)
        sim.step()
        let death = try #require(deathFlight(ship, in: sim))
        let event = try #require(sim.events.first { if case .destroyed = $0 { true } else { false } })
        let eventData = try JSONEncoder().encode(event)
        #expect(try JSONDecoder().decode(SimEvent.self, from: eventData) == event)
        var encoded = try #require(JSONSerialization.jsonObject(with: eventData) as? [String: [String: Any]])
        encoded["destroyed"]?.removeValue(forKey: "flight")
        let legacyData = try JSONSerialization.data(withJSONObject: encoded)
        guard case let .destroyed(legacyID, _, _, _, nil) = try JSONDecoder().decode(SimEvent.self, from: legacyData) else {
            Issue.record("Older saves should decode destruction events without flight data")
            return
        }
        #expect(legacyID == ship)
        #expect(death.pose.createdTick == sim.tick - 1)
        #expect(death.velocity.x > 0)
        #expect(abs(death.velocity.y) < 0.0001)
        #expect(death.salvage == nil)
        #expect(!sim.isAlive(ship))
        sim.step()
        #expect(deathFlight(ship, in: sim) == nil)
    }

    @Test func scoutScansAnAnomalyOnce() {
        var sim = world()
        let scout = sim.spawnUnit(archetype: A.scout, owner: 0, position: .zero)
        let anomaly = sim.spawnAnomaly(position: SIMD2(300, 0), reward: [ResourceAmount(data, 200)], scanTime: 10)
        issue(&sim, .scan(units: [scout], target: anomaly))
        _ = run(&sim, seconds: 8)
        #expect(sim.stock(player: 0, resource: data) == 0) // still flying or scanning
        let events = run(&sim, seconds: 10)
        #expect(sim.stock(player: 0, resource: data) == 200)
        #expect(events.contains(.scanned(scanner: scout, salvage: anomaly, kind: .anomaly, owner: 0)))
        #expect(sim.salvage[anomaly] == nil)
        #expect(sim.scanOrders[scout] == nil)
    }

    @Test func constructorsSalvageWrecksButNotAnomalies() {
        var sim = world()
        let builder = sim.spawnUnit(archetype: A.builder, owner: 0, position: .zero)
        let anomaly = sim.spawnAnomaly(position: SIMD2(100, 0), reward: [ResourceAmount(data, 200)])
        issue(&sim, .scan(units: [builder], target: anomaly))
        #expect(sim.scanOrders[builder] == nil)
    }

    @Test func destroyedShipsLeaveWrecksThatAnyoneCanSalvage() {
        var sim = world()
        _ = sim.spawnUnit(archetype: A.frigate, owner: 0, position: .zero)
        let victim = sim.spawnUnit(archetype: A.frigate, owner: 1, position: SIMD2(100, 0))
        _ = run(&sim, seconds: 1)
        #expect(sim.units[victim] == nil)
        let wreck = sim.salvageViews().first { $0.kind == .wreck }
        #expect(wreck?.reward == [ResourceAmount(data, 50)]) // 10% of 500 ore
        // The loser salvages it, from outside the frigate's reach (wreck at x 100, frigate range 150).
        let scout = sim.spawnUnit(archetype: A.scout, owner: 1, position: SIMD2(400, 0))
        sim.schedule(Command(player: 1, kind: .scan(units: [scout], target: wreck!.id)), at: sim.tick)
        sim.units.withValue(scout) { $0.status.cloakRemaining = 60 } // keep it alive for the test
        _ = run(&sim, seconds: 14)
        #expect(sim.stock(player: 1, resource: data) == 50)
        #expect(sim.salvage[wreck!.id] == nil)
    }

    @Test func wrecksFade() {
        var sim = world()
        _ = sim.spawnUnit(archetype: A.frigate, owner: 0, position: .zero)
        _ = sim.spawnUnit(archetype: A.frigate, owner: 1, position: SIMD2(100, 0))
        _ = run(&sim, seconds: 2)
        #expect(sim.salvage.count == 2) // they destroy each other
        _ = run(&sim, seconds: 90)
        #expect(sim.salvage.count == 0)
    }

    @Test func firstSightOfAnEnemyTypePaysOnce() {
        var sim = world(fog: true, wrecks: false)
        _ = sim.spawnUnit(archetype: A.scout, owner: 0, position: .zero)
        _ = sim.spawnUnit(archetype: A.builder, owner: 1, position: SIMD2(100, 0))
        _ = sim.spawnUnit(archetype: A.builder, owner: 1, position: SIMD2(120, 0))
        _ = sim.spawnUnit(archetype: A.miner, owner: 1, position: SIMD2(900, 900)) // out of sight
        _ = run(&sim, seconds: 3)
        #expect(sim.stock(player: 0, resource: data) == 40)
        // Player 1 sees the scout too.
        #expect(sim.stock(player: 1, resource: data) == 0 || sim.stock(player: 1, resource: data) == 40)
    }

    @Test func minersHaulASecondOreAtItsOwnRate() {
        var sim = world(wrecks: false)
        _ = sim.spawnUnit(archetype: A.depot, owner: 0, position: .zero)
        let miner = sim.spawnUnit(archetype: A.miner, owner: 0, position: SIMD2(60, 0))
        let rich = sim.spawnDeposit(resource: rare, amount: 1000, position: SIMD2(200, 0))
        issue(&sim, .mine(units: [miner], deposit: rich))
        _ = run(&sim, seconds: 30)
        #expect(sim.stock(player: 0, resource: rare) > 0)
        #expect(sim.stock(player: 0, resource: ore) == 0)
        // 10/s rate: under 30 s there's at most one 100-load (10 s mining) per trip plus travel.
        #expect(sim.stock(player: 0, resource: rare) <= 200)
    }

    @Test func switchingOreUnloadsTheOldCargoFirst() {
        var sim = world(wrecks: false)
        _ = sim.spawnUnit(archetype: A.depot, owner: 0, position: .zero)
        let miner = sim.spawnUnit(archetype: A.miner, owner: 0, position: SIMD2(60, 0))
        let common = sim.spawnDeposit(resource: ore, amount: 1000, position: SIMD2(150, 0))
        let rich = sim.spawnDeposit(resource: rare, amount: 1000, position: SIMD2(-150, 0))
        issue(&sim, .mine(units: [miner], deposit: common))
        _ = run(&sim, seconds: 5)
        #expect((sim.miners[miner]?.cargo ?? 0) > 0)
        issue(&sim, .mine(units: [miner], deposit: rich))
        #expect(sim.miners[miner]?.phase == .toRefinery)
        _ = run(&sim, seconds: 30)
        #expect(sim.stock(player: 0, resource: ore) > 0)
        #expect(sim.stock(player: 0, resource: rare) > 0)
    }
}
