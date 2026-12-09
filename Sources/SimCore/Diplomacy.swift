/// Free-for-all diplomacy: timed ceasefires (locked until they lapse), alliances (shared victory, vision and no friendly
/// fire; leaving gives 60 s warning), shared vision for a time, and payments. Deals are offered and answered through
/// commands, so they replay and stay deterministic like everything else. Fixed teams from setup always hold.

/// One part of a deal.
public enum DealTerm: Sendable, Codable, Equatable {
    /// Neither side may fire on the other for this long; can't be broken early.
    case ceasefire(minutes: Int)
    /// Allies: shared victory and vision, no friendly fire, until one leaves (60 s warning).
    case alliance
    /// Each side sees what the other sees, for this long.
    case sharedVision(minutes: Int)
    /// `from` (one of the two sides) pays the other.
    case payment(from: PlayerID, amounts: [ResourceAmount])
}

public struct DealOffer: Sendable, Codable, Equatable {
    public var id: Int
    public var from: PlayerID
    public var to: PlayerID
    public var terms: [DealTerm]
    /// Lapses unanswered at this tick.
    public var expiresAt: UInt64
}

/// Where two players stand, beyond fixed teams.
public struct Relation: Sendable, Codable, Equatable {
    /// Ceasefire runs until this tick (0 = none).
    public var ceasefireUntil: UInt64 = 0
    /// Shared vision runs until this tick (0 = none).
    public var visionUntil: UInt64 = 0
    public var allied = false
    /// Set when one side leaves: the alliance holds until this tick, then they're enemies.
    public var allianceEndsAt: UInt64?
    /// Who gave notice.
    public var leftBy: PlayerID?
}

public enum DiplomacyStatus: Sendable, Equatable {
    case hostile
    case ceasefire(secondsLeft: Float)
    case allied(leavingIn: Float?)
    /// Fixed team from setup.
    case teammate
}

extension Simulation {
    static let offerSeconds: Float = 30
    static let allianceNoticeSeconds: Float = 60

    func relationIndex(_ a: PlayerID, _ b: PlayerID) -> Int { Int(a) * players.count + Int(b) }

    public func relation(_ a: PlayerID, _ b: PlayerID) -> Relation {
        let i = relationIndex(a, b)
        return relations.indices.contains(i) ? relations[i] : Relation()
    }

    mutating func setRelation(_ a: PlayerID, _ b: PlayerID, _ change: (inout Relation) -> Void) {
        for i in [relationIndex(a, b), relationIndex(b, a)] where relations.indices.contains(i) { change(&relations[i]) }
    }

    public func sameTeam(_ a: PlayerID, _ b: PlayerID) -> Bool {
        a == b || (Int(a) < teams.count && Int(b) < teams.count && teams[Int(a)] == teams[Int(b)])
    }

    public func inCeasefire(_ a: PlayerID, _ b: PlayerID) -> Bool { relation(a, b).ceasefireUntil > tick }

    /// Allies (or teammates) and players sharing vision see what each other sees.
    public func sharesVision(_ a: PlayerID, _ b: PlayerID) -> Bool { allied(a, b) || relation(a, b).visionUntil > tick }

    public func diplomacyStatus(_ a: PlayerID, _ b: PlayerID) -> DiplomacyStatus {
        if sameTeam(a, b) { return .teammate }
        let r = relation(a, b)
        let perSecond = Float(Simulation.ticksPerSecond)
        if r.allied { return .allied(leavingIn: r.allianceEndsAt.map { Float($0 > tick ? $0 - tick : 0) / perSecond }) }
        if r.ceasefireUntil > tick { return .ceasefire(secondsLeft: Float(r.ceasefireUntil - tick) / perSecond) }
        return .hostile
    }

    /// Offers waiting for `player`'s answer.
    public func offers(to player: PlayerID) -> [DealOffer] { offers.filter { $0.to == player } }

    /// Why a deal can't be offered, or nil.
    public func dealProblem(from: PlayerID, to: PlayerID, terms: [DealTerm]) -> String? {
        guard diplomacyEnabled else { return "Diplomacy is off in this game." }
        guard from != to, Int(to) < players.count, !eliminated[Int(to)], !eliminated[Int(from)] else { return "No such player." }
        guard !terms.isEmpty else { return "An empty deal." }
        if sameTeam(from, to) { return "Already on the same team." }
        let r = relation(from, to)
        for term in terms {
            switch term {
            case let .ceasefire(minutes):
                if minutes <= 0 || minutes > 60 { return "A ceasefire runs 1 to 60 minutes." }
                if r.allied { return "Allies are already at peace." }
            case .alliance:
                if r.allied && r.allianceEndsAt == nil { return "Already allied." }
            case let .sharedVision(minutes):
                if minutes <= 0 || minutes > 60 { return "Shared vision runs 1 to 60 minutes." }
            case let .payment(payer, amounts):
                if payer != from && payer != to { return "Only the two sides can pay." }
                if amounts.isEmpty || amounts.contains(where: { $0.amount <= 0 || resourceKinds[Int($0.resource)] != .stockpile }) {
                    return "Payments are in stockpiled resources."
                }
            }
        }
        if offers.contains(where: { $0.from == from && $0.to == to }) { return "An offer is already waiting for an answer." }
        return nil
    }

    func canPay(_ player: PlayerID, _ amounts: [ResourceAmount]) -> Bool {
        amounts.allSatisfy { players[Int(player)].stock[Int($0.resource)] >= $0.amount }
    }

    mutating func pay(_ from: PlayerID, _ to: PlayerID, _ amounts: [ResourceAmount]) {
        for a in amounts {
            players[Int(from)].stock[Int(a.resource)] -= a.amount
            players[Int(to)].stock[Int(a.resource)] += a.amount
        }
    }

    mutating func proposeDeal(from: PlayerID, to: PlayerID, terms: [DealTerm]) {
        if let problem = dealProblem(from: from, to: to, terms: terms) {
            events.append(.dealRefused(from: from, to: to, reason: problem))
            return
        }
        let offer = DealOffer(id: nextOfferID, from: from, to: to, terms: terms,
                              expiresAt: tick + UInt64(Simulation.offerSeconds * Float(Simulation.ticksPerSecond)))
        nextOfferID += 1
        offers.append(offer)
        events.append(.dealOffered(offer))
    }

    mutating func answerDeal(by player: PlayerID, offer id: Int, accept: Bool, reason: String?) {
        guard let i = offers.firstIndex(where: { $0.id == id && $0.to == player }) else { return }
        let offer = offers.remove(at: i)
        guard accept else {
            events.append(.dealAnswered(offer, accepted: false, reason: reason))
            return
        }
        // Still valid (someone may have been knocked out, or allied meanwhile), and the payers can pay? (The offer is
        // already off the list, so the one-offer-per-pair rule doesn't trip.)
        if let problem = dealProblem(from: offer.from, to: offer.to, terms: offer.terms) {
            events.append(.dealAnswered(offer, accepted: false, reason: problem))
            return
        }
        var owed: [PlayerID: [ResourceAmount]] = [:]
        for case let .payment(payer, amounts) in offer.terms { owed[payer, default: []] += amounts }
        for (payer, amounts) in owed.sorted(by: { $0.key < $1.key }) where !canPay(payer, amounts) {
            events.append(.dealAnswered(offer, accepted: false, reason: payer == offer.from ? "They can't pay what they offered."
                                                                                            : "Can't pay what was asked."))
            return
        }
        let perMinute = UInt64(60 * Simulation.ticksPerSecond), now = tick
        let (a, b) = (offer.from, offer.to)
        for term in offer.terms {
            switch term {
            case let .ceasefire(minutes):
                setRelation(a, b) { $0.ceasefireUntil = max($0.ceasefireUntil, now + UInt64(minutes) * perMinute) }
            case .alliance:
                setRelation(a, b) { $0.allied = true; $0.allianceEndsAt = nil; $0.leftBy = nil }
            case let .sharedVision(minutes):
                setRelation(a, b) { $0.visionUntil = max($0.visionUntil, now + UInt64(minutes) * perMinute) }
            case let .payment(payer, amounts):
                pay(payer, payer == a ? b : a, amounts)
            }
        }
        stopFighting(a, b)
        events.append(.dealAnswered(offer, accepted: true, reason: reason))
    }

    /// Gifts need no answer.
    mutating func gift(from: PlayerID, to: PlayerID, amounts: [ResourceAmount]) {
        guard diplomacyEnabled || sameTeam(from, to), from != to, Int(to) < players.count, !eliminated[Int(to)],
              !amounts.isEmpty, amounts.allSatisfy({ $0.amount > 0 && resourceKinds[Int($0.resource)] == .stockpile }) else { return }
        guard canPay(from, amounts) else {
            if let short = amounts.first(where: { players[Int(from)].stock[Int($0.resource)] < $0.amount }) {
                events.append(.commandRejected(player: from, reason: .insufficient(short.resource)))
            }
            return
        }
        pay(from, to, amounts)
        events.append(.giftSent(from: from, to: to, amounts: amounts))
    }

    mutating func leaveAlliance(by player: PlayerID, with other: PlayerID) {
        let r = relation(player, other)
        guard r.allied, r.allianceEndsAt == nil else { return }
        let end = tick + UInt64(Simulation.allianceNoticeSeconds * Float(Simulation.ticksPerSecond))
        setRelation(player, other) { $0.allianceEndsAt = end; $0.leftBy = player }
        events.append(.allianceEnding(by: player, with: other))
    }

    /// Peace now: drop attack orders and auto targets between the two sides.
    mutating func stopFighting(_ a: PlayerID, _ b: PlayerID) {
        var drop: [EntityID] = []
        for d in 0..<attackOrders.count {
            let id = attackOrders.entities[d]
            guard let shooter = units[id]?.owner, let victim = units[attackOrders.values[d].target]?.owner else { continue }
            if (shooter == a && victim == b) || (shooter == b && victim == a) { drop.append(id) }
        }
        for id in drop { attackOrders.remove(id) }
        for d in 0..<units.count where units.values[d].owner == a || units.values[d].owner == b {
            if let t = units.values[d].autoTarget, let o = units[t]?.owner, !hostile(units.values[d].owner, o) {
                units.withValue(at: d) { $0.autoTarget = nil }
            }
        }
    }

    /// Lapsing offers, ceasefires, shared vision and alliances on notice.
    mutating func diplomacySystem() {
        guard diplomacyEnabled else { return }
        for offer in offers where offer.expiresAt <= tick { events.append(.dealExpired(offer)) }
        offers.removeAll { $0.expiresAt <= tick }
        let n = players.count
        for a in 0..<n {
            for b in (a + 1)..<max(n, a + 1) {
                let (pa, pb) = (PlayerID(a), PlayerID(b))
                let r = relation(pa, pb)
                if r.ceasefireUntil != 0 && r.ceasefireUntil <= tick {
                    setRelation(pa, pb) { $0.ceasefireUntil = 0 }
                    if !r.allied { events.append(.ceasefireEnded(pa, pb)) }
                }
                if r.visionUntil != 0 && r.visionUntil <= tick { setRelation(pa, pb) { $0.visionUntil = 0 } }
                if let end = r.allianceEndsAt, end <= tick {
                    setRelation(pa, pb) { $0.allied = false; $0.allianceEndsAt = nil; $0.leftBy = nil }
                    events.append(.allianceEnded(pa, pb))
                }
            }
        }
    }

    /// Players left standing who are all allies of each other (teams or alliances): they win together.
    public var winners: [PlayerID]? {
        let standing = players.indices.filter { !eliminated[$0] }.map { PlayerID($0) }
        guard !standing.isEmpty else { return nil }
        for a in standing { for b in standing where a < b && !allied(a, b) { return nil } }
        return standing
    }
}
