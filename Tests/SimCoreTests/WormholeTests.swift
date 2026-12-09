import Foundation
import Testing
@testable import SimCore

private let archetypes: [UnitArchetype] = [
    UnitArchetype(maxSpeed: 60, acceleration: 120, turnRate: 6, radius: 6, hull: 300, shields: 0, visualID: 0),
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 1000, shields: 0, visualID: 1, isStructure: true),
]

private let holes = [
    Wormhole(position: SIMD2(-200, 0), link: 1, transitTime: 4),
    Wormhole(position: SIMD2(800, 600), link: 0, transitTime: 4),
    Wormhole(position: SIMD2(-800, -600)),
    Wormhole(position: SIMD2(800, -600)),
]

private func world(seed: UInt64 = 7) -> Simulation {
    var sim = Simulation(archetypes: archetypes, mapSize: SIMD2(2000, 2000), wormholes: holes, seed: seed)
    sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(-900, 0)) // keeps player 0 in the game
    return sim
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

@Suite struct WormholeTests {
    private func reload(_ sim: Simulation) throws -> Simulation {
        try PropertyListDecoder().decode(Simulation.self, from: PropertyListEncoder().encode(sim))
    }

    private func congestedExit() -> (Simulation, ship: EntityID, blocker: EntityID) {
        var largeStation = archetypes[1]
        largeStation.radius = 240
        var sim = Simulation(archetypes: archetypes + [largeStation], mapSize: SIMD2(2000, 2000),
                             wormholes: holes, seed: 7)
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: holes[0].position)
        let blocker = sim.spawnUnit(archetype: 2, owner: 1, position: holes[1].position)
        sim.schedule(Command(player: 0, kind: .transit(units: [ship], wormhole: 0)), at: sim.tick)
        _ = run(&sim, seconds: 5)
        return (sim, ship, blocker)
    }

    @Test func crowdedExitResumesAtTheDestinationWhenTheLaneClears() throws {
        let (blocked, ship, blocker) = congestedExit()
        var sim = try reload(blocked)
        let transit = try #require(sim.inTransit(ship))
        #expect(transit.blockedSince != nil)
        #expect(transit.entrance == 0)
        #expect(sim.unitView(ship) == nil)
        #expect(sim.stateHash() == blocked.stateHash())

        sim.scriptDestroy(blocker)
        let events = run(&sim, seconds: 1)
        #expect(events.contains(.exitedWormhole(unit: ship, wormhole: 1)))
        #expect(sim.inTransit(ship) == nil)
    }

    @Test func persistedBlockageReturnsTheShipAtTheEntranceAfterTheDeadline() throws {
        var (sim, ship, _) = congestedExit()
        let blockedAt = try #require(sim.inTransit(ship)?.blockedSince)
        var restored = try reload(sim)
        while sim.tick < blockedAt + Simulation.wormholeBlockedWait {
            sim.step()
            restored.step()
        }
        #expect(sim.inTransit(ship) != nil)
        sim.step()
        restored.step()
        #expect(restored.stateHash() == sim.stateHash())
        #expect(restored.events == sim.events)
        #expect(sim.events.contains(.exitedWormhole(unit: ship, wormhole: 0)))
        #expect(sim.inTransit(ship) == nil)
        let position = try #require(sim.unitView(ship)?.position)
        #expect(SimMath.length(position - holes[0].position) < 60)
        #expect(!sim.canUseWormhole(0, for: ship))

        sim.schedule(Command(player: 0, kind: .move(units: [ship], target: .zero)), at: sim.tick)
        sim.step()
        #expect(sim.moveOrders[ship] != nil)
    }

    @Test func readyFollowerStartsWaitingWhileTheMouthIsBlocked() {
        var (sim, first, _) = congestedExit()
        let follower = sim.spawnUnit(archetype: 0, owner: 0, position: holes[0].position)
        sim.schedule(Command(player: 0, kind: .transit(units: [follower], wormhole: 0)), at: sim.tick)
        let due = sim.tick + UInt64(4 * Simulation.ticksPerSecond)
        _ = run(&sim, seconds: 5)
        #expect(sim.inTransit(first) != nil)
        #expect(sim.inTransit(follower)?.blockedSince == due)
        let events = run(&sim, seconds: 10)
        #expect(events.contains(.exitedWormhole(unit: first, wormhole: 0)))
        #expect(events.contains(.exitedWormhole(unit: follower, wormhole: 0)))
    }

    @Test func oversizedHullStaysOnMapAndLegacyTransitCanReturn() throws {
        var largeShip = archetypes[0]
        largeShip.radius = 22
        let mouths = [Wormhole(position: SIMD2(-25, 0), radius: 12, link: 1, transitTime: 1),
                      Wormhole(position: SIMD2(25, 0), radius: 12, link: 0, transitTime: 1)]
        var sim = Simulation(archetypes: [largeShip], mapSize: SIMD2(100, 100), wormholes: mouths, seed: 7)
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: mouths[0].position)
        #expect(!sim.canUseWormhole(0, for: ship))
        sim.schedule(Command(player: 0, kind: .transit(units: [ship], wormhole: 0)), at: sim.tick)
        sim.step()
        #expect(sim.unitView(ship) != nil)
        #expect(sim.inTransit(ship) == nil)

        // Replicate a save written before the geometry check and without an entrance or transform in its transit.
        sim.transits.set(ship, Transit(exit: 1, due: sim.tick))
        sim.transforms.remove(ship)
        sim.previousTransforms.remove(ship)
        sim.motions.remove(ship)
        sim.rebuildGrid()
        var restored = try reload(sim)
        let events = run(&restored, seconds: 11)
        #expect(events.contains(.exitedWormhole(unit: ship, wormhole: 0)))
        #expect(restored.inTransit(ship) == nil)
        #expect(restored.unitView(ship)?.position == mouths[0].position)
        #expect(restored.units[ship]?.hull == largeShip.hull)
    }

    @Test func stablePairsCarryShipsAcrossAfterTheDelay() {
        var sim = world()
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-300, 0))
        sim.schedule(Command(player: 0, kind: .transit(units: [ship], wormhole: 0)), at: 0)
        var events = run(&sim, seconds: 3)
        #expect(events.contains(.enteredWormhole(unit: ship, wormhole: 0)))
        #expect(sim.inTransit(ship) != nil)
        #expect(sim.unitView(ship) == nil)                    // off the map
        #expect(!sim.unitViews().contains { $0.id == ship })
        // Orders can't reach it while it's inside.
        sim.schedule(Command(player: 0, kind: .move(units: [ship], target: .zero)), at: sim.tick)
        events = run(&sim, seconds: 4)
        #expect(events.contains(.exitedWormhole(unit: ship, wormhole: 1)))
        let p = sim.transforms[ship]!.position
        #expect(SimMath.length(p - SIMD2(800, 600)) < 60)
        #expect(sim.moveOrders[ship] == nil)
    }

    @Test func unstableHolesThrowShipsAnywhereLaterButDeterministically() {
        func trip(_ seed: UInt64) -> (Int, UInt64)? {
            var sim = world(seed: seed)
            let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-780, -600))
            sim.schedule(Command(player: 0, kind: .transit(units: [ship], wormhole: 2)), at: 0)
            for _ in 0..<(20 * 5) { sim.step() }
            return sim.inTransit(ship).map { ($0.exit, $0.due) }
        }
        let a = trip(11), b = trip(11)
        #expect(a != nil && a! == b!)
        #expect(a!.0 != 2)
        let seconds = Float(a!.1) / Float(Simulation.ticksPerSecond)
        #expect(seconds >= 10 && seconds <= 125)
    }

    @Test func aShipLostInTransitStillCountsAndComesBack() {
        var sim = world()
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-210, 0))
        sim.schedule(Command(player: 0, kind: .transit(units: [ship], wormhole: 0)), at: 0)
        _ = run(&sim, seconds: 1)
        #expect(sim.units[ship] != nil && sim.inTransit(ship) != nil)
        _ = run(&sim, seconds: 5)
        #expect(sim.unitView(ship) != nil)
    }

    @Test func aSharedExitMetersItsFleetAndSkipsAnOccupiedLane() throws {
        var sim = world()
        var fleet: [EntityID] = []
        for index in 0..<9 {
            let x = Float(index % 3 - 1) * 13
            let y = Float(index / 3 - 1) * 13
            let position = holes[0].position + SIMD2<Float>(x, y)
            fleet.append(sim.spawnUnit(archetype: 0, owner: 0, position: position))
        }
        let preferred = Float(fleet[0].index % 7)
        let stationPosition = holes[1].position + SIMD2(SimMath.cos(preferred), SimMath.sin(preferred))
            * (holes[1].radius + archetypes[0].radius + 6)
        sim.spawnUnit(archetype: 1, owner: 0, position: stationPosition)
        sim.schedule(Command(player: 0, kind: .transit(units: fleet, wormhole: 0)), at: 0)
        var exits: [(id: EntityID, tick: UInt64)] = []
        var resumed: Simulation?
        for _ in 0..<(7 * Simulation.ticksPerSecond) {
            sim.step()
            if resumed != nil {
                resumed?.step()
                #expect(resumed?.stateHash() == sim.stateHash())
            }
            for case let .exitedWormhole(id, exit) in sim.events {
                #expect(exit == 1)
                exits.append((id, sim.tick))
                let position = try #require(sim.transforms[id]?.position)
                #expect(SimMath.length(position - stationPosition) > 1.15 * (archetypes[0].radius + archetypes[1].radius))
                for other in exits.dropLast() {
                    let neighbor = try #require(sim.transforms[other.id]?.position)
                    #expect(SimMath.length(position - neighbor) >= 2.3 * archetypes[0].radius)
                }
            }
            if exits.count == 1, resumed == nil {
                let data = try PropertyListEncoder().encode(sim)
                resumed = try PropertyListDecoder().decode(Simulation.self, from: data)
            }
        }
        #expect(exits.map { $0.id } == fleet)
        for (a, b) in zip(exits, exits.dropFirst()) {
            #expect(b.tick - a.tick == Simulation.wormholeExitInterval)
        }
    }

    @Test func oppositeMouthsCanReleaseShipsOnTheSameTick() {
        var sim = world()
        let a = sim.spawnUnit(archetype: 0, owner: 0, position: holes[0].position)
        let b = sim.spawnUnit(archetype: 0, owner: 0, position: holes[1].position)
        sim.schedule(Command(player: 0, kind: .transit(units: [a], wormhole: 0)), at: 0)
        sim.schedule(Command(player: 0, kind: .transit(units: [b], wormhole: 1)), at: 0)
        _ = run(&sim, seconds: 4)
        sim.step()
        #expect(sim.events.contains(.exitedWormhole(unit: a, wormhole: 1)))
        #expect(sim.events.contains(.exitedWormhole(unit: b, wormhole: 0)))
    }
}
