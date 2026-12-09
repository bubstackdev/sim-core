import Testing
@testable import SimCore

private let gun = WeaponArchetype(delivery: .beam, damage: 20, range: 150, cooldown: 1)
private let archetypes: [UnitArchetype] = [
    UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 4, radius: 6, hull: 1000, shields: 0, sensorRange: 300,
                  weapons: [0], visualID: 0),
    // 1: a station (keeps a player in the game)
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 100_000, shields: 0, sensorRange: 200,
                  visualID: 1, isStructure: true),
]
private let ore: ResourceID = 0

/// Three players, diplomacy on, each with a station far apart.
private func world() -> Simulation {
    var sim = Simulation(archetypes: archetypes, weapons: [gun], resources: [.stockpile], playerCount: 3,
                         mapSize: SIMD2(4000, 4000), fogOfWar: true, seed: 3)
    sim.setDiplomacy(true)
    for p in 0..<3 {
        sim.spawnUnit(archetype: 1, owner: PlayerID(p), position: SIMD2(Float(p) * 1200 - 1200, -1500))
        sim.setStock(player: PlayerID(p), resource: ore, amount: 1000)
    }
    return sim
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

private func order(_ sim: inout Simulation, _ player: PlayerID, _ kind: CommandKind) -> [SimEvent] {
    sim.schedule(Command(player: player, kind: kind), at: sim.tick)
    sim.step()
    return sim.events
}

private func offerID(_ events: [SimEvent]) -> Int? {
    events.compactMap { if case let .dealOffered(o) = $0 { return o.id } else { return nil } }.first
}

@Suite struct DiplomacyTests {
    @Test func ceasefireStopsFightingUntilItLapses() {
        var sim = world()
        let a = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(0, 0))
        let b = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(60, 0))
        let id = offerID(order(&sim, 0, .proposeDeal(to: 1, terms: [.ceasefire(minutes: 1)])))!
        _ = order(&sim, 1, .answerDeal(offer: id, accept: true, reason: nil))
        #expect(!sim.hostile(0, 1) && !sim.allied(0, 1))
        let hullA = sim.units[a]!.hull, hullB = sim.units[b]!.hull
        _ = run(&sim, seconds: 20)
        #expect(sim.units[a]!.hull == hullA && sim.units[b]!.hull == hullB)
        // Locked: a direct attack order is refused.
        _ = order(&sim, 0, .attack(units: [a], target: b))
        #expect(sim.attackOrders[a] == nil)
        // Lapses after its minute; then they fight again.
        let events = run(&sim, seconds: 45)
        #expect(events.contains { if case .ceasefireEnded = $0 { return true } else { return false } })
        #expect(sim.hostile(0, 1))
        _ = run(&sim, seconds: 5)
        #expect(sim.units[b]!.hull < hullB)
    }

    @Test func offersLapseUnansweredAndOnlyTheRecipientCanAnswer() {
        var sim = world()
        let id = offerID(order(&sim, 0, .proposeDeal(to: 1, terms: [.ceasefire(minutes: 5)])))!
        _ = order(&sim, 2, .answerDeal(offer: id, accept: true, reason: nil)) // not theirs
        #expect(sim.hostile(0, 1))
        let events = run(&sim, seconds: 31)
        #expect(events.contains { if case .dealExpired = $0 { return true } else { return false } })
        #expect(sim.offers.isEmpty)
    }

    @Test func paymentsMoveOnAcceptanceOnlyIfAffordable() {
        var sim = world()
        let terms: [DealTerm] = [.ceasefire(minutes: 5), .payment(from: 0, amounts: [ResourceAmount(ore, 400)])]
        let id = offerID(order(&sim, 0, .proposeDeal(to: 1, terms: terms)))!
        _ = order(&sim, 1, .answerDeal(offer: id, accept: true, reason: "Fair."))
        #expect(sim.stock(player: 0, resource: ore) == 600)
        #expect(sim.stock(player: 1, resource: ore) == 1400)
        // Asking for more than they have: accepted, but it fails.
        let ask: [DealTerm] = [.sharedVision(minutes: 5), .payment(from: 2, amounts: [ResourceAmount(ore, 5000)])]
        let id2 = offerID(order(&sim, 0, .proposeDeal(to: 2, terms: ask)))!
        let events = order(&sim, 2, .answerDeal(offer: id2, accept: true, reason: nil))
        #expect(events.contains { if case .dealAnswered(_, false, _) = $0 { return true } else { return false } })
        #expect(sim.stock(player: 2, resource: ore) == 1000)
        #expect(!sim.sharesVision(0, 2))
    }

    @Test func giftsNeedNoAnswer() {
        var sim = world()
        _ = order(&sim, 2, .gift(to: 0, amounts: [ResourceAmount(ore, 250)]))
        #expect(sim.stock(player: 0, resource: ore) == 1250)
        #expect(sim.stock(player: 2, resource: ore) == 750)
    }

    @Test func alliesShareVisionAndLeavingGivesNotice() {
        var sim = world()
        let scout = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(1500, 1500))
        _ = run(&sim, seconds: 1)
        #expect(!sim.canSee(0, scout))
        let id = offerID(order(&sim, 0, .proposeDeal(to: 1, terms: [.alliance])))!
        _ = order(&sim, 1, .answerDeal(offer: id, accept: true, reason: nil))
        _ = run(&sim, seconds: 1)
        #expect(sim.allied(0, 1))
        #expect(sim.canSee(0, scout))
        _ = order(&sim, 1, .leaveAlliance(with: 0))
        _ = run(&sim, seconds: 30)
        #expect(sim.allied(0, 1)) // still on notice
        if case let .allied(leavingIn)? = Optional(sim.diplomacyStatus(0, 1)) { #expect((leavingIn ?? 0) > 20) }
        let events = run(&sim, seconds: 31)
        #expect(events.contains { if case .allianceEnded = $0 { return true } else { return false } })
        #expect(sim.hostile(0, 1))
    }

    @Test func remainingAlliesWinTogether() {
        var sim = world()
        let id = offerID(order(&sim, 0, .proposeDeal(to: 1, terms: [.alliance])))!
        _ = order(&sim, 1, .answerDeal(offer: id, accept: true, reason: nil))
        #expect(sim.winners == nil) // player 2 still in
        // Knock player 2 out: remove its station.
        let theirs = (0..<sim.units.count).filter { sim.units.values[$0].owner == 2 }.map { sim.units.entities[$0] }
        for id in theirs { sim.scriptDestroy(id) }
        _ = run(&sim, seconds: 1)
        #expect(sim.winners == [0, 1])
    }

    @Test func dealsAreRefusedWhenDiplomacyIsOff() {
        var sim = world()
        sim.setDiplomacy(false)
        let events = order(&sim, 0, .proposeDeal(to: 1, terms: [.ceasefire(minutes: 5)]))
        #expect(events.contains { if case .dealRefused = $0 { return true } else { return false } })
        #expect(sim.offers.isEmpty)
    }
}
