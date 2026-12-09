import Foundation
import Testing
@testable import SimCore

private let ore: ResourceID = 0
private let gun = WeaponArchetype(delivery: .beam, damage: 20, range: 150, cooldown: 1, arc: SimMath.pi * 2 / 3)
private let light = WeaponArchetype(delivery: .beam, damage: 5, range: 80, cooldown: 0.5)

private enum A {
    static let yard: ArchetypeID = 0, capital: ArchetypeID = 1, named: ArchetypeID = 2, broadside: ArchetypeID = 3,
               command: ArchetypeID = 4, carrier: ArchetypeID = 5, fighter: ArchetypeID = 6, dummy: ArchetypeID = 7
}
private let drydock: UpgradeID = 0
private let capitalGroup: Int32 = 0
private let half = SimMath.pi / 2

private let archetypes: [UnitArchetype] = [
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 2000, shields: 0, visualID: 0,
                  isStructure: true, builds: [A.capital, A.named]),
    UnitArchetype(maxSpeed: 20, acceleration: 10, turnRate: 1, radius: 20, hull: 3000, shields: 0, visualID: 1,
                  buildTime: 5, cost: [ResourceAmount(ore, 100)], limitGroup: capitalGroup, requiresStationUpgrade: drydock),
    UnitArchetype(maxSpeed: 20, acceleration: 10, turnRate: 1, radius: 20, hull: 4000, shields: 0, visualID: 2,
                  buildTime: 5, cost: [ResourceAmount(ore, 100)], limitGroup: capitalGroup, unique: true,
                  requiresStationUpgrade: drydock),
    // Guns only to port and starboard.
    UnitArchetype(maxSpeed: 20, acceleration: 20, turnRate: 2, radius: 20, hull: 3000, shields: 0, sensorRange: 300,
                  weapons: [0, 0], visualID: 3, weaponFacings: [half, -half]),
    UnitArchetype(maxSpeed: 20, acceleration: 20, turnRate: 2, radius: 20, hull: 3000, shields: 0, visualID: 4,
                  aura: Aura(radius: 200, modifiers: [(.damage, 1.5)], repairPerSecond: 10)),
    UnitArchetype(maxSpeed: 20, acceleration: 20, turnRate: 2, radius: 20, hull: 3000, shields: 0, sensorRange: 400,
                  visualID: 5, hangar: HangarSpec(craft: A.fighter, capacity: 3, rebuildTime: 5, launchRange: 300, leash: 400)),
    UnitArchetype(maxSpeed: 90, acceleration: 90, turnRate: 6, radius: 3, hull: 30, shields: 0, sensorRange: 200,
                  weapons: [1], visualID: 6),
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 6, hull: 400, shields: 0, visualID: 7),
]

private let upgrades = [UpgradeArchetype(appliesTo: [A.yard], cost: [ResourceAmount(ore, 50)], buildTime: 2,
                                         effects: UpgradeEffects())]

private func world() -> Simulation {
    var sim = Simulation(archetypes: archetypes, weapons: [gun, light], upgrades: upgrades, resources: [.stockpile], seed: 8)
    sim.setStock(player: 0, resource: ore, amount: 10_000)
    sim.setLimit(player: 0, group: capitalGroup, cap: 2)
    return sim
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

private func issue(_ sim: inout Simulation, _ kind: CommandKind, player: PlayerID = 0) -> [RejectReason] {
    sim.schedule(Command(player: player, kind: kind), at: sim.tick)
    sim.step()
    return sim.events.compactMap { if case let .commandRejected(_, r) = $0 { return r } else { return nil } }
}

@Suite struct CapitalTests {
    private func crossing(seconds: Float, blockedExit: Bool = false) throws -> (Simulation, carrier: EntityID, wing: [EntityID]) {
        let mouths = [Wormhole(position: .zero, link: 1, transitTime: seconds),
                      Wormhole(position: SIMD2(1000, 0), link: 0, transitTime: seconds)]
        var obstruction = archetypes[Int(A.yard)]
        obstruction.radius = 350
        var sim = Simulation(archetypes: archetypes + [obstruction], weapons: [gun, light], wormholes: mouths, seed: 128)
        _ = sim.spawnUnit(archetype: A.yard, owner: 0, position: SIMD2(-700, 0))
        _ = sim.spawnUnit(archetype: A.yard, owner: 1, position: SIMD2(1800, 0))
        let carrier = sim.spawnUnit(archetype: A.carrier, owner: 0, position: .zero)
        _ = sim.spawnUnit(archetype: A.dummy, owner: 1, position: SIMD2(220, 0))
        _ = sim.spawnUnit(archetype: A.dummy, owner: 1, position: SIMD2(1240, 0))
        if blockedExit { _ = sim.spawnUnit(archetype: ArchetypeID(archetypes.count), owner: 1, position: mouths[1].position) }
        sim.step()
        let wing = try #require(sim.hangar(of: carrier)?.launched)
        #expect(wing.count == 3)
        for fighter in wing {
            sim.units.withValue(fighter) { $0.hull = 23 }
            sim.crafts.withValue(fighter) { $0.orphanTime = 0.1 }
        }
        _ = issue(&sim, .transit(units: [carrier], wormhole: 0))
        #expect(sim.inTransit(carrier) != nil)
        #expect(wing.allSatisfy { sim.unitView($0) == nil })
        return (sim, carrier, wing)
    }

    @Test(arguments: [Float(4), 30])
    func deployedWingSurvivesTransitAndReload(seconds: Float) throws {
        var (sim, carrier, wing) = try crossing(seconds: seconds)
        _ = run(&sim, seconds: seconds - 1)
        #expect(sim.inTransit(carrier) != nil)
        #expect(wing.allSatisfy { sim.units[$0]?.hull == 23 && sim.crafts[$0]?.orphanTime == nil })
        let data = try PropertyListEncoder().encode(sim)
        var restored = try PropertyListDecoder().decode(Simulation.self, from: data)
        #expect(restored.stateHash() == sim.stateHash())
        let events = run(&restored, seconds: 1.5)
        #expect(events.contains(.exitedWormhole(unit: carrier, wormhole: 1)))
        _ = run(&sim, seconds: 1.5)
        #expect(restored.stateHash() == sim.stateHash())
        let landing = try #require(restored.unitView(carrier)?.position)
        #expect(restored.hangar(of: carrier)?.launched == wing)
        for fighter in wing {
            let view = try #require(restored.unitView(fighter))
            #expect(SimMath.length(view.position - landing) < 150)
            #expect(restored.crafts[fighter]?.orphanTime == nil)
        }
    }

    @Test func destroyingCarrierInTransitReleasesWingForOrphanCleanup() throws {
        var (sim, carrier, wing) = try crossing(seconds: 30)
        sim.scriptDestroy(carrier)
        sim.step()
        #expect(sim.units[carrier] == nil)
        #expect(wing.allSatisfy { sim.unitView($0) != nil })
        _ = run(&sim, seconds: 2)
        #expect(wing.allSatisfy { sim.crafts[$0]?.orphanTime != nil })
        _ = run(&sim, seconds: Simulation.orphanSeconds)
        #expect(wing.allSatisfy { sim.units[$0] == nil })
    }

    @Test func legacySaveWithDeployedWingAtEntranceJoinsTheCrossing() throws {
        var (sim, carrier, wing) = try crossing(seconds: 30)
        for fighter in wing {
            sim.transforms.set(fighter, Transform(position: SIMD2(-120, 0)))
            sim.motions.set(fighter, Motion())
            sim.crafts.withValue(fighter) { $0.orphanTime = 0.05 }
        }
        let data = try PropertyListEncoder().encode(sim)
        var restored = try PropertyListDecoder().decode(Simulation.self, from: data)
        restored.step()
        #expect(restored.inTransit(carrier) != nil)
        #expect(wing.allSatisfy { restored.unitView($0) == nil && restored.crafts[$0]?.orphanTime == nil })
        let events = run(&restored, seconds: 30)
        #expect(events.contains(.exitedWormhole(unit: carrier, wormhole: 1)))
        #expect(restored.hangar(of: carrier)?.launched == wing)
        #expect(wing.allSatisfy { restored.unitView($0) != nil })
    }

    @Test func wingReturnsWithCarrierWhenTheExitStaysBlocked() throws {
        var (sim, carrier, wing) = try crossing(seconds: 4, blockedExit: true)
        let events = run(&sim, seconds: 15)
        #expect(events.contains(.exitedWormhole(unit: carrier, wormhole: 0)))
        #expect(sim.hangar(of: carrier)?.launched == wing)
        #expect(wing.allSatisfy { sim.unitView($0) != nil && sim.crafts[$0]?.orphanTime == nil })
    }

    @Test func capitalsNeedTheDrydockAndRespectTheCap() {
        var sim = world()
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
        #expect(issue(&sim, .produce(structure: yard, unit: A.capital)) == [.missingUpgrade(drydock)])
        _ = issue(&sim, .upgrade(structure: yard, upgrade: drydock))
        _ = run(&sim, seconds: 3)
        #expect(issue(&sim, .produce(structure: yard, unit: A.capital)).isEmpty)
        #expect(issue(&sim, .produce(structure: yard, unit: A.capital)).isEmpty)
        // Cap of 2 counts queued ones.
        #expect(issue(&sim, .produce(structure: yard, unit: A.capital)) == [.limitReached])
    }

    @Test func namedShipsAreOncePerMatch() {
        var sim = world()
        sim.setLimit(player: 0, group: capitalGroup, cap: 5)
        let yard = sim.spawnUnit(archetype: A.yard, owner: 0, position: .zero)
        _ = issue(&sim, .upgrade(structure: yard, upgrade: drydock))
        _ = run(&sim, seconds: 3)
        #expect(issue(&sim, .produce(structure: yard, unit: A.named)).isEmpty)
        #expect(issue(&sim, .produce(structure: yard, unit: A.named)) == [.alreadyBuilt])
        _ = run(&sim, seconds: 6)
        let named = sim.unitViews().first { $0.archetype == A.named }!.id
        sim.pendingDeaths.append(named)
        _ = run(&sim, seconds: 0.1)
        #expect(sim.units[named] == nil)
        // Lost for good.
        #expect(issue(&sim, .produce(structure: yard, unit: A.named)) == [.alreadyBuilt])
    }

    @Test func broadsidesFireToTheSideAndTurnSideOn() {
        var sim = world()
        let ship = sim.spawnUnit(archetype: A.broadside, owner: 0, position: .zero, heading: 0)
        // Dead ahead: outside both 120° side arcs, so it has to turn.
        let target = sim.spawnUnit(archetype: A.dummy, owner: 1, position: SIMD2(100, 0))
        _ = issue(&sim, .attack(units: [ship], target: target))
        _ = run(&sim, seconds: 4)
        let heading = sim.transforms[ship]!.heading
        #expect(abs(abs(SimMath.wrapAngle(heading)) - half) < 0.3, "turned side-on, heading \(heading)")
        #expect(sim.units[target]!.hull < 400)
    }

    @Test func auraBuffsAndRepairsFriendsInRange() {
        var sim = world()
        let command = sim.spawnUnit(archetype: A.command, owner: 0, position: .zero)
        let near = sim.spawnUnit(archetype: A.broadside, owner: 0, position: SIMD2(100, 0))
        let far = sim.spawnUnit(archetype: A.broadside, owner: 0, position: SIMD2(600, 0))
        sim.units.withValue(near) { $0.hull = 2000 }
        sim.units.withValue(far) { $0.hull = 2000 }
        let events = run(&sim, seconds: 5)
        let repairs = events.compactMap { event -> EntityID? in
            if case let .fieldRepair(source, target) = event, source == command { return target }
            return nil
        }
        #expect(!repairs.isEmpty && repairs.allSatisfy { $0 == near })
        #expect(sim.units[near]!.hull > 2030)
        #expect(sim.units[far]!.hull == 2000)
        #expect(sim.statMultiplier(sim.units[near]!, .damage) > 1.4)
        #expect(sim.statMultiplier(sim.units[far]!, .damage) == 1)
    }

    @Test func repairEffectAndDamageTaken() {
        var sim = world()
        let ship = sim.spawnUnit(archetype: A.broadside, owner: 0, position: .zero)
        sim.units.withValue(ship) { $0.hull = 1000 }
        sim.apply(.repair(amount: 500), caster: ship, target: .unit(ship))
        #expect(sim.units[ship]!.hull == 1500)
        sim.apply(.repair(amount: 5000), caster: ship, target: .unit(ship))
        #expect(sim.units[ship]!.hull == 3000)
        sim.apply(.modifyStat(.damageTaken, factor: 0.5, duration: 5), caster: ship, target: .unit(ship))
        sim.dealDamage(to: ship, amount: 100, shieldMultiplier: 1, hullMultiplier: 1, subsystemMultiplier: 0,
                       aimed: nil, from: .zero, weapon: nil)
        #expect(sim.units[ship]!.hull == 2950)
    }

    @Test func carriersLaunchFightDockAndRebuild() {
        var sim = world()
        let carrier = sim.spawnUnit(archetype: A.carrier, owner: 0, position: .zero)
        #expect(sim.hangar(of: carrier)?.docked == 3)
        let enemy = sim.spawnUnit(archetype: A.dummy, owner: 1, position: SIMD2(250, 0))
        _ = run(&sim, seconds: 1)
        let h = sim.hangar(of: carrier)!
        #expect(h.docked == 0 && h.launched.count == 3)
        // Craft can't be ordered.
        let craft = h.launched[0]
        _ = issue(&sim, .move(units: [craft], target: SIMD2(-500, 0)))
        #expect(sim.moveOrders[craft]?.target != SIMD2(-500, 0))
        _ = run(&sim, seconds: 40)
        #expect(sim.units[enemy] == nil)
        // Nothing left to fight: they come home and dock.
        _ = run(&sim, seconds: 15)
        #expect(sim.hangar(of: carrier)!.docked + sim.hangar(of: carrier)!.launched.count == 3)
        #expect(sim.hangar(of: carrier)!.docked >= 1)
    }

    @Test func flightSpacingOpensRoomBetweenWingmates() {
        var sim = world()
        var definitions = archetypes
        definitions[Int(A.carrier)].hangar?.craftSpacing = 14
        sim.restoreCraftFlightSettings(from: definitions)
        let carrier = sim.spawnUnit(archetype: A.carrier, owner: 0, position: .zero)
        let first = sim.spawnUnit(archetype: A.fighter, owner: 0, position: SIMD2(100, 0))
        let other = sim.spawnUnit(archetype: A.fighter, owner: 0, position: SIMD2(108, 0))
        sim.crafts.set(first, Craft(carrier: carrier))
        sim.crafts.set(other, Craft(carrier: carrier))
        sim.rebuildGrid()
        sim.separationSystem()
        #expect(SimMath.length(sim.transforms[first]!.position - sim.transforms[other]!.position) >= 14)
        #expect(sim.archetypes[Int(A.fighter)].radius == 3)
    }

    @Test func lostCraftAreRebuiltAndRefillIsInstant() {
        var sim = world()
        let carrier = sim.spawnUnit(archetype: A.carrier, owner: 0, position: .zero)
        _ = sim.spawnUnit(archetype: A.dummy, owner: 1, position: SIMD2(250, 0))
        _ = run(&sim, seconds: 0.5)
        let craft = sim.hangar(of: carrier)!.launched
        for c in craft { sim.pendingDeaths.append(c) }
        _ = run(&sim, seconds: 0.1)
        #expect(sim.hangar(of: carrier)!.launched.isEmpty)
        sim.apply(.refillHangar, caster: carrier, target: .none)
        #expect(sim.hangar(of: carrier)!.docked == 3)
    }

    @Test func fightersCircleAndOnlyFireOnForwardPasses() {
        var sim = world()
        var definitions = archetypes
        definitions[Int(A.carrier)].hangar?.craftDoctrine = .attackRuns
        sim.restoreCraftFlightSettings(from: definitions)
        sim.weapons[1].arc = SimMath.pi / 5
        let carrier = sim.spawnUnit(archetype: A.carrier, owner: 0, position: .zero)
        sim.hangars.withValue(carrier) { $0.docked = 0 }
        let fighter = sim.spawnUnit(archetype: A.fighter, owner: 0, position: SIMD2(100, 0))
        let target = sim.spawnUnit(archetype: A.dummy, owner: 1, position: SIMD2(170, 0))
        sim.crafts.set(fighter, Craft(carrier: carrier))
        sim.hangars.withValue(carrier) { $0.launched = [fighter] }
        var shots = 0
        var offAxisTicks = 0
        var farthestLateral: Float = 0
        for _ in 0..<(10 * Simulation.ticksPerSecond) {
            sim.step()
            let pose = sim.transforms[fighter]!
            let bearing = sim.transforms[target]!.position - pose.position
            let angle = abs(SimMath.wrapAngle(SimMath.atan2(bearing.y, bearing.x) - pose.heading))
            if angle > SimMath.pi / 10 { offAxisTicks += 1 }
            farthestLateral = max(farthestLateral, abs(pose.position.y))
            for event in sim.events {
                if case let .beamFired(shooter, _, _) = event, shooter == fighter {
                    shots += 1
                    #expect(angle <= SimMath.pi / 10)
                }
            }
        }
        #expect(farthestLateral > 35)
        #expect(offAxisTicks > Simulation.ticksPerSecond)
        #expect(shots >= 2)
    }

    @Test func swarmSwitchesFromItsCurrentTargetToThreatToItsCarrier() {
        var sim = world()
        var definitions = archetypes
        definitions[Int(A.carrier)].hangar?.craftDoctrine = .swarm
        sim.restoreCraftFlightSettings(from: definitions)
        let carrier = sim.spawnUnit(archetype: A.carrier, owner: 0, position: .zero)
        let bait = sim.spawnUnit(archetype: A.dummy, owner: 1, position: SIMD2(0, 130))
        _ = run(&sim, seconds: 0.4)
        let wing = sim.hangar(of: carrier)!.launched
        #expect(wing.count == 3 && wing.allSatisfy { sim.attackOrders[$0]?.target == bait })
        let threat = sim.spawnUnit(archetype: A.broadside, owner: 1, position: SIMD2(160, 0))
        _ = issue(&sim, .attack(units: [threat], target: carrier), player: 1)
        _ = run(&sim, seconds: 0.15)
        #expect(wing.allSatisfy { sim.attackOrders[$0]?.target == threat })
    }

    @Test func orphanedCraftFightOnThenDie() {
        var sim = world()
        let carrier = sim.spawnUnit(archetype: A.carrier, owner: 0, position: .zero)
        _ = sim.spawnUnit(archetype: A.dummy, owner: 1, position: SIMD2(1000, 1000)) // far: no fight
        let target = sim.spawnUnit(archetype: A.dummy, owner: 1, position: SIMD2(250, 0))
        _ = run(&sim, seconds: 0.5)
        let craft = sim.hangar(of: carrier)!.launched
        #expect(craft.count == 3)
        sim.units.withValue(target) { $0.hull = 100_000 } // keep them busy
        sim.pendingDeaths.append(carrier)
        _ = run(&sim, seconds: 10)
        #expect(craft.allSatisfy { sim.units[$0] != nil })
        _ = run(&sim, seconds: 11)
        #expect(craft.allSatisfy { sim.units[$0] == nil })
    }
}
