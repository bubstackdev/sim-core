import Foundation
import Testing
@testable import SimCore

// Roster wave 3 (abilities): charges, boarding charges, devouring, shield restore.

private let ore: ResourceID = 0, data: ResourceID = 1

private let abilityTable: [AbilityArchetype] = [
    // 0: Ram Charge
    AbilityArchetype(target: .enemy, range: 300, energy: 50, cooldown: 20,
                     effects: [.charge(speed: 3, duration: 5, impact: 400, selfDamage: 0.25, stun: 4, boards: 0)]),
    // 1: Reaver Charge
    AbilityArchetype(target: .enemy, range: 300, energy: 50, cooldown: 20,
                     effects: [.charge(speed: 3, duration: 5, impact: 100, selfDamage: 0.25, stun: 3, boards: 0.7)]),
    // 2: restore shields
    AbilityArchetype(target: .friend, range: 300, energy: 50, cooldown: 5, effects: [.restoreShields(amount: 300)]),
]

private enum A {
    static let rammer: ArchetypeID = 0, reaver: ArchetypeID = 1, crewed: ArchetypeID = 2, crewless: ArchetypeID = 3
    static let devourer: ArchetypeID = 4, aegis: ArchetypeID = 5, shielded: ArchetypeID = 6
}

private let table: [UnitArchetype] = {
    var list = [
        UnitArchetype(maxSpeed: 50, acceleration: 50, turnRate: 3, radius: 10, hull: 2000, shields: 0, visualID: 0,
                      abilities: [0], maxEnergy: 100),
        UnitArchetype(maxSpeed: 50, acceleration: 50, turnRate: 3, radius: 10, hull: 1000, shields: 0, visualID: 1,
                      abilities: [1], maxEnergy: 100),
        // Crewed, with full shields (a boarding charge ignores them).
        UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 3, radius: 10, hull: 3000, shields: 500, visualID: 2,
                      cost: [ResourceAmount(ore, 500)]),
        UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 3, radius: 10, hull: 3000, shields: 0, visualID: 3),
        UnitArchetype(maxSpeed: 50, acceleration: 50, turnRate: 3, radius: 10, hull: 2000, shields: 0, visualID: 4),
        UnitArchetype(maxSpeed: 50, acceleration: 50, turnRate: 3, radius: 9, hull: 1000, shields: 2000, visualID: 5,
                      abilities: [2], maxEnergy: 100),
        UnitArchetype(maxSpeed: 50, acceleration: 50, turnRate: 3, radius: 9, hull: 1000, shields: 1000, visualID: 6),
    ]
    list[1].crew = 100
    list[1].boarding = BoardingSpec(party: 20)
    list[2].crew = 20
    list[4].devours = DevourSpec(range: 30, seek: 600, rate: 100, yield: 0.5, heal: 1, resource: ore)
    return list
}()

private func world() -> Simulation {
    Simulation(archetypes: table, abilities: abilityTable, resources: [.stockpile, .stockpile],
               wreckRule: WreckRule(basis: ore, reward: data, share: 0.1), seed: 11)
}

@discardableResult
private func run(_ sim: inout Simulation, seconds: Float, until done: ((Simulation) -> Bool)? = nil) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) {
        sim.step()
        all += sim.events
        if let done, done(sim) { break }
    }
    return all
}

private func order(_ sim: inout Simulation, _ kind: CommandKind, player: PlayerID = 0) {
    sim.schedule(Command(player: player, kind: kind), at: sim.tick)
    sim.step()
}

private func rammed(_ events: [SimEvent]) -> (damage: Float, boarded: Bool)? {
    for case let .rammed(_, _, damage, boarded) in events { return (damage, boarded) }
    return nil
}

@Suite struct Charges {
    @Test func aRamDealsCollisionDamageByMassAndStunsEngines() {
        var sim = world()
        let ram = sim.spawnUnit(archetype: A.rammer, owner: 0, position: .zero)
        let victim = sim.spawnUnit(archetype: A.crewless, owner: 1, position: SIMD2(250, 0))
        order(&sim, .useAbility(units: [ram], ability: 0, target: .unit(victim)))
        #expect(sim.chargeTarget(of: ram) == victim)
        let events = run(&sim, seconds: 5) { rammed($0.events) != nil }
        let hit = rammed(events)
        #expect(hit != nil)
        // Mass (10 / 10)² = 1: the full 400 to the target, a quarter of it back to the rammer (equal masses).
        #expect(abs((hit?.damage ?? 0) - 400) < 0.01)
        #expect(abs(sim.units[victim]!.hull - 2600) < 0.01)
        #expect(abs(sim.units[ram]!.hull - 1900) < 0.01)
        #expect(sim.chargeTarget(of: ram) == nil)
        // Engines out: it can't get away for a few seconds.
        #expect(sim.isOffline(sim.units[victim]!, .engines))
        let before = sim.transforms[victim]!
        // Ordered away at right angles to the ram: separation still eases the two hulls apart along the line of the
        // ram, so only movement along the order counts.
        order(&sim, .move(units: [victim], target: before.position + SIMD2(0, 800)), player: 1)
        run(&sim, seconds: 2)
        #expect(abs(sim.transforms[victim]!.position.y - before.position.y) < 0.5)
        #expect(sim.transforms[victim]!.heading == before.heading)
        // ...then they come back.
        run(&sim, seconds: 4)
        #expect(SimMath.length(sim.transforms[victim]!.position - before.position) > 20)
    }

    @Test func aChargeSprintsFasterThanTopSpeed() {
        var sim = world()
        let ram = sim.spawnUnit(archetype: A.rammer, owner: 0, position: .zero)
        let victim = sim.spawnUnit(archetype: A.crewless, owner: 1, position: SIMD2(290, 0))
        order(&sim, .useAbility(units: [ram], ability: 0, target: .unit(victim)))
        run(&sim, seconds: 1.5)
        #expect((sim.motions[ram]?.speed ?? 0) > 50 * 1.5)
    }

    @Test func aReaverChargeBoardsThroughShields() {
        var sim = world()
        let reaver = sim.spawnUnit(archetype: A.reaver, owner: 0, position: .zero)
        let victim = sim.spawnUnit(archetype: A.crewed, owner: 1, position: SIMD2(200, 0))
        #expect(!sim.canBoard(reaver, victim)) // shields up: an ordinary party couldn't get across
        order(&sim, .useAbility(units: [reaver], ability: 1, target: .unit(victim)))
        let events = run(&sim, seconds: 5) { rammed($0.events) != nil }
        #expect(rammed(events)?.boarded == true)
        #expect(events.contains { if case .boardingStarted(victim, 0) = $0 { return true } else { return false } })
        // Seven in ten of the crew went across.
        #expect(abs((sim.boardings[victim]?.crew ?? 0) - 70) < 1, "\(String(describing: sim.boardings[victim])) \(sim.units[reaver]!.crew)")
        #expect(abs(sim.units[reaver]!.crew - 30) < 2) // less a few lost to the blow
        let later = run(&sim, seconds: 30)
        #expect(sim.units[victim]?.owner == 0)
        #expect(later.contains { if case .captured(victim, 0, 1) = $0 { return true } else { return false } })
    }

    @Test func aReaverChargeOnACrewlessShipIsJustARam() {
        var sim = world()
        let reaver = sim.spawnUnit(archetype: A.reaver, owner: 0, position: .zero)
        let victim = sim.spawnUnit(archetype: A.crewless, owner: 1, position: SIMD2(200, 0))
        order(&sim, .useAbility(units: [reaver], ability: 1, target: .unit(victim)))
        let events = run(&sim, seconds: 5) { rammed($0.events) != nil }
        #expect(rammed(events)?.boarded == false)
        #expect(sim.boardings[victim] == nil)
        #expect(sim.units[reaver]!.crew > 98) // only the blow's casualties
        #expect(sim.units[victim]!.hull < 3000)
        #expect(sim.isOffline(sim.units[victim]!, .engines))
    }

    @Test func aChargeIsSavedAndHashed() throws {
        var sim = world()
        let ram = sim.spawnUnit(archetype: A.rammer, owner: 0, position: .zero)
        let victim = sim.spawnUnit(archetype: A.crewless, owner: 1, position: SIMD2(290, 0))
        order(&sim, .useAbility(units: [ram], ability: 0, target: .unit(victim)))
        run(&sim, seconds: 0.5)
        #expect(sim.chargeTarget(of: ram) == victim)
        let copy = try JSONDecoder().decode(Simulation.self, from: JSONEncoder().encode(sim))
        #expect(copy.stateHash() == sim.stateHash())
        var other = sim
        other.charges.remove(ram)
        #expect(other.stateHash() != sim.stateHash())
    }
}

@Suite struct Devouring {
    @Test func anIdleDevourerEatsAHulkForKyriumAndHull() {
        var sim = world()
        let devourer = sim.spawnUnit(archetype: A.devourer, owner: 0, position: SIMD2(-150, 0))
        sim.units.withValue(devourer) { $0.hull = 1000 }
        let hulk = sim.spawnUnit(archetype: A.crewed, owner: 1, position: .zero)
        sim.units.withValue(hulk) { $0.hull = 500 }
        sim.makeHulk(hulk)
        let events = run(&sim, seconds: 15) { $0.units[hulk] == nil }
        #expect(sim.units[hulk] == nil)
        #expect(events.contains { if case .devoured(devourer, 0, _, true) = $0 { return true } else { return false } })
        // 500 hull eaten: 0.5 ore each, and 1 hull healed each.
        #expect(abs(sim.stock(player: 0, resource: ore) - 250) < 0.5)
        #expect(abs(sim.units[devourer]!.hull - 1500) < 0.5)
        // Eaten, not destroyed: no wreck, no kill.
        #expect(sim.salvage.count == 0)
        #expect(!events.contains { if case .destroyed(hulk, _, _, _, _) = $0 { return true } else { return false } })
    }

    @Test func aDevourerEatsAWreckOnOrder() {
        var sim = world()
        let devourer = sim.spawnUnit(archetype: A.devourer, owner: 0, position: SIMD2(-100, 0))
        let victim = sim.spawnUnit(archetype: A.crewed, owner: 1, position: .zero)
        sim.scriptDestroy(victim)
        sim.step()
        #expect(sim.salvage.count == 1)
        let wreck = sim.salvage.entities[0]
        order(&sim, .move(units: [devourer], target: SIMD2(-400, 0))) // busy: doesn't go looking on its own
        order(&sim, .devour(units: [devourer], target: wreck))
        #expect(sim.devourTarget(of: devourer) == wreck)
        run(&sim, seconds: 20) { $0.salvage.count == 0 }
        #expect(sim.salvage.count == 0)
        // A wreck is 30% of its ship's hull as food: 900 hull × 0.5.
        #expect(abs(sim.stock(player: 0, resource: ore) - 450) < 0.5)
    }

    @Test func busyDevourersDontWanderOff() {
        var sim = world()
        let devourer = sim.spawnUnit(archetype: A.devourer, owner: 0, position: SIMD2(-150, 0))
        let hulk = sim.spawnUnit(archetype: A.crewed, owner: 1, position: .zero)
        sim.makeHulk(hulk)
        order(&sim, .move(units: [devourer], target: SIMD2(-1000, 0)))
        run(&sim, seconds: 2)
        #expect(sim.devourTarget(of: devourer) == nil)
        #expect(sim.units[hulk] != nil)
    }
}

@Suite struct ShieldRestore {
    @Test func restoreShieldsCapsAtMax() {
        var sim = world()
        let aegis = sim.spawnUnit(archetype: A.aegis, owner: 0, position: .zero)
        let ally = sim.spawnUnit(archetype: A.shielded, owner: 0, position: SIMD2(100, 0))
        sim.units.withValue(ally) { $0.shields = 100 }
        order(&sim, .useAbility(units: [aegis], ability: 2, target: .unit(ally)))
        #expect(abs(sim.units[ally]!.shields - 400) < 0.01)
        // The caster's own shields aren't spent.
        #expect(sim.units[aegis]!.shields == 2000)
        sim.units.withValue(ally) { $0.shields = 850 }
        run(&sim, seconds: 6)
        order(&sim, .useAbility(units: [aegis], ability: 2, target: .unit(ally)))
        #expect(sim.units[ally]!.shields == 1000)
    }
}
