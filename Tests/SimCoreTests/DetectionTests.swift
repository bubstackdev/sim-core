import Foundation
import Testing
@testable import SimCore

private let gun = WeaponArchetype(delivery: .beam, damage: 50, range: 150, cooldown: 1)

/// 0: an armed ship (sensors 200, signature 1); 1: a sensor ship (identifies, detector 100);
/// 2: a jammer/veil station; 3: a spore net; 4: a big ship (signature 1.5).
private func archetypes() -> [UnitArchetype] {
    var ship = UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 3, radius: 5, hull: 300, shields: 0,
                             sensorRange: 200, weapons: [0], visualID: 0)
    ship.detection = DetectionSpec(signature: 1)
    var sensor = UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 3, radius: 5, hull: 300, shields: 0,
                               sensorRange: 200, visualID: 1)
    sensor.detection = DetectionSpec(signature: 1, detector: 100, identifies: true)
    var jammer = UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 10, hull: 1000, shields: 0,
                               sensorRange: 100, visualID: 2, isStructure: true)
    jammer.detection = DetectionSpec(signature: 1, jamRadius: 300, veilRadius: 300)
    var net = UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 10, hull: 1000, shields: 0,
                            sensorRange: 50, visualID: 3, isStructure: true)
    net.detection = DetectionSpec(signature: 1, netRadius: 300)
    var big = ship
    big.detection.signature = 1.5
    return [ship, sensor, jammer, net, big]
}

private func world(nebulae: [NebulaZone] = []) -> Simulation {
    Simulation(archetypes: archetypes(), weapons: [gun], playerCount: 2, mapSize: SIMD2(4000, 4000),
               nebulae: nebulae, fogOfWar: true, seed: 9)
}

private func settle(_ sim: inout Simulation, _ ticks: Int = 6) { for _ in 0..<ticks { sim.step() } }

@Suite struct DetectionTests {
    @Test func blipsThenIdentified() {
        var sim = world()
        sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        // At rest a signature-1 ship shows 0.85: detected within 200 × 0.85 + 5 = 175, identified within 0.75 of that.
        let near = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(120, 0))
        let mid = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(160, 0))
        let far = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(400, 0))
        settle(&sim)
        #expect(sim.contactLevel(0, near) == .identified)
        #expect(sim.contactLevel(0, mid) == .detected)
        #expect(sim.contactLevel(0, far) == ContactLevel.none)
        #expect(sim.contactViews(for: 0).count == 1)
        // A bigger signature is seen from further off.
        let big = sim.spawnUnit(archetype: 4, owner: 1, position: SIMD2(0, 230))
        settle(&sim)
        #expect(sim.contactLevel(0, big) == .detected)
    }

    @Test func weaponsOnlyFireAtIdentifiedTargets() {
        var sim = world()
        let a = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let target = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(145, 0))
        // A blip in gun range: nothing fires.
        sim.schedule(Command(player: 0, kind: .attack(units: [a], target: target)), at: sim.tick)
        sim.schedule(Command(player: 1, kind: .stop(units: [target])), at: sim.tick)
        settle(&sim, 10)
        #expect(sim.contactLevel(0, target) == .detected)
        #expect(sim.units[target]!.hull == 300)
        // A sensor ship nearby identifies it: now it can be hit.
        sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(0, 60))
        settle(&sim, 30)
        #expect(sim.units[target]!.hull < 300)
    }

    @Test func cloakNeedsADetector() {
        var sim = world()
        sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let cloaked = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(60, 0))
        sim.units.withValue(cloaked) { $0.status.cloakRemaining = 60 }
        settle(&sim)
        #expect(sim.contactLevel(0, cloaked) == ContactLevel.none)
        sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(60, 80))
        settle(&sim)
        #expect(sim.contactLevel(0, cloaked) == .identified)
    }

    @Test func beltsBlockLineOfSight() {
        // A belt between them, 120 deep: no sight through it.
        let belt = NebulaZone(center: SIMD2(80, -300), radius: 60, end: SIMD2(80, 300), blocksSight: true)
        var sim = world(nebulae: [belt])
        sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let behind = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(160, 0))
        settle(&sim)
        #expect(sim.contactLevel(0, behind) == ContactLevel.none)
        // Without blocking, the same spot is a blip.
        var open = world(nebulae: [NebulaZone(center: SIMD2(80, -300), radius: 60, end: SIMD2(80, 300))])
        open.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let seen = open.spawnUnit(archetype: 0, owner: 1, position: SIMD2(160, 0))
        settle(&open)
        #expect(open.contactLevel(0, seen) == .detected)
        // Seeing into the edge of a cloud is fine.
        #expect(!sim.sightBlocked(.zero, SIMD2(60, 0)))
        #expect(sim.sightBlocked(.zero, SIMD2(160, 0)))
    }

    @Test func veilHidesShipsUntilTheyFireAndJammingShrinksSignatures() {
        var sim = world()
        sim.spawnUnit(archetype: 2, owner: 1, position: SIMD2(100, 0))
        let veiled = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(80, 0))
        let jammed = sim.spawnUnit(archetype: 4, owner: 1, position: SIMD2(0, 190))
        sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        settle(&sim)
        #expect(sim.isVeiled(veiled))
        #expect(sim.contactLevel(0, veiled) == ContactLevel.none)
        // Big ship at 190: 1.5 × 0.85 = 1.275 → 255 + 5 reach unjammed; jammed it halves to 132.5.
        #expect(sim.contactLevel(0, jammed) == ContactLevel.none)
        // It fires (by order at a target it can see): the veil drops.
        sim.units.withValue(veiled) { $0.firedTick = sim.tick }
        settle(&sim)
        #expect(!sim.isVeiled(veiled))
        #expect(sim.contactLevel(0, veiled) == .identified)
    }

    @Test func sporeNetsCatchMovingShipsEvenCloaked() {
        var sim = world()
        sim.spawnUnit(archetype: 3, owner: 0, position: .zero)
        let mover = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(250, 0))
        sim.units.withValue(mover) { $0.status.cloakRemaining = 60 }
        settle(&sim)
        #expect(sim.contactLevel(0, mover) == ContactLevel.none) // sitting still
        sim.schedule(Command(player: 1, kind: .move(units: [mover], target: SIMD2(250, 400))), at: sim.tick)
        settle(&sim, 20)
        #expect(sim.contactLevel(0, mover) == .identified)
    }

    @Test func pingIdentifiesAndFlaresTheCaster() {
        var sim = world()
        let caster = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let hidden = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(500, 0))
        sim.units.withValue(hidden) { $0.status.cloakRemaining = 60 }
        settle(&sim)
        sim.startPing(caster: caster, radius: 600, duration: 2, bloom: 3)
        settle(&sim)
        #expect(sim.contactLevel(0, hidden) == .identified)
        #expect(sim.units[caster]!.signatureBoost == 3)
        settle(&sim, 60)
        #expect(sim.contactLevel(0, hidden) == ContactLevel.none)
        #expect(sim.activePings.isEmpty)
    }

    @Test func decoysShowAsBlipsUntilIdentified() {
        var sim = world()
        let kesh = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(1500, 1500))
        sim.spawnUnit(archetype: 4, owner: 0, position: .zero) // a structure-less base stand-in
        let base = sim.spawnUnit(archetype: 2, owner: 0, position: SIMD2(-50, -50))
        _ = base
        sim.spawnDecoys(caster: kesh, at: SIMD2(180, 0), count: 3, duration: 30, speed: 0, signature: 1)
        settle(&sim)
        // Owner 0's ship sees them as blips (at 180 from a sensor-200 ship: inside 200, outside 150).
        let blips = sim.contactViews(for: 0)
        #expect(blips.count >= 1)
        #expect(sim.ownDecoys(for: 1).count == 3)
        // A sensor ship close by exposes them.
        sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(150, 0))
        settle(&sim)
        #expect(sim.decoys.isEmpty)
        #expect(sim.contactViews(for: 0).isEmpty)
    }

    @Test func saveRoundTripKeepsContacts() throws {
        var sim = world()
        sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let blip = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(160, 0))
        settle(&sim, 7)
        let data = try JSONEncoder().encode(sim)
        var copy = try JSONDecoder().decode(Simulation.self, from: data)
        #expect(copy.contactLevel(0, blip) == .detected)
        #expect(copy.stateHash() == sim.stateHash())
        for _ in 0..<40 { sim.step(); copy.step() }
        #expect(copy.stateHash() == sim.stateHash())
    }
}
