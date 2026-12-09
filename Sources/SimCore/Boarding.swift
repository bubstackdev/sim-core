/// Crew, boarding and hulks. Ships and stations carry a crew (their archetype's complement); hull damage kills some of
/// it, boarding parties kill the rest. A boarding party fights the defenders aboard; if they win, the ship or station
/// changes sides with the survivors as its crew. A unit whose crew is gone is a hulk: dead in space, nobody's, claimable
/// by any side's boarders (or the Chorus's assimilation) until it breaks up. Units without a crew complement (the
/// Chorus, drones, fighters) can't be boarded and never become hulks.

/// Who can board, and how well.
public struct BoardingSpec: Sendable, Codable, Equatable {
    /// Most crew sent per boarding party.
    public var party: Float
    /// Edge-to-edge distance to send a party across.
    public var range: Float
    /// Fighting strength per crew member (defenders count 1, stations' garrisons 1.5).
    public var strength: Float
    /// Can board crewed ships and stations (false: hulks only, e.g. constructors).
    public var fights: Bool

    public init(party: Float, range: Float = 120, strength: Float = 1, fights: Bool = true) {
        self.party = party
        self.range = range
        self.strength = strength
        self.fights = fights
    }
}

/// A unit with no crew left: inert, nobody's, until claimed or it breaks up.
public struct Hulk: Sendable, Codable, Equatable {
    public var remaining: Float
    /// Who owned it before (for display).
    public var formerOwner: PlayerID
}

/// A unit on its way to board `target`.
public struct BoardOrder: Sendable, Codable, Equatable {
    public var target: EntityID
}

/// A boarding party fighting aboard a unit.
public struct Boarding: Sendable, Codable, Equatable {
    public var owner: PlayerID
    public var crew: Float
    public var strength: Float
    public var elapsed: Float = 0
}

extension Simulation {
    /// Share of the complement killed by hull damage equal to the full hull.
    static let crewLossPerHull: Float = 0.5
    /// Gunfire alone never takes a crew below this share of its complement: hulks come from boarding fights.
    static let crewFloor: Float = 0.25
    /// Defenders fight this well aboard a ship (garrisons: `garrisonStrength`).
    public static let shipDefence: Float = 1.25
    /// Boarding needs the target's shields at or below this share of their maximum.
    public static let boardableShields: Float = 0.1
    /// Boarding casualties per second, per crew member fighting (scaled by strength).
    static let boardingLethality: Float = 0.3
    /// A capture needs the boarders aboard at least this long (a hulk claim takes this long).
    static let claimSeconds: Float = 3
    static let hulkLifetime: Float = 180
    /// A captured ship or station can't be boarded again for this long.
    static let securingSeconds: Float = 60
    public static let garrisonStrength: Float = 1.5
    /// Crew refill per second near a friendly starbase or shipyard, and how near.
    static let crewRefillRate: Float = 2
    static let crewRefillRange: Float = 350

    public func isHulk(_ id: EntityID) -> Bool { hulks.has(id) }

    /// Scripted scenes: knock a unit's shields out and cut its hull and crew to the given shares.
    public mutating func scriptCripple(_ id: EntityID, hull: Float, crew: Float) {
        units.withValue(id) { $0.shields = 0; $0.hull *= hull; $0.crew *= crew }
    }

    /// Setup: the stockpile crews refill from.
    public mutating func setCrewResource(_ r: ResourceID?) { crewResource = r }

    public func maxCrew(_ u: Unit) -> Float { archetypes[Int(u.archetype)].crew }

    /// Weapons reload slower short-handed: 50% with no crew, full rate with a full complement. Crewless kinds: 1.
    func crewFactor(_ u: Unit) -> Float {
        let complement = maxCrew(u)
        return complement > 0 ? 0.5 + 0.5 * min(1, u.crew / complement) : 1
    }

    /// Can `unit` board (or claim) `target` at all (range aside)?
    public func canBoard(_ unit: EntityID, _ target: EntityID) -> Bool {
        guard unit != target, let u = units[unit], let t = units[target], let spec = archetypes[Int(u.archetype)].boarding,
              !hulks.has(unit), !constructions.has(target), u.crew >= 2 else { return false }
        if hulks.has(target) { return true }
        guard spec.fights, maxCrew(t) > 0, hostile(u.owner, t.owner), t.securedUntil <= tick, boardingAllowed(u.owner) else { return false }
        if let b = boardings[target], b.owner != u.owner { return false } // someone else is already aboard
        return shieldsDown(target, t)
    }

    /// Fighting aboard needs the player's boarding tech, if their faction has one (setup: `setBoardingTech`).
    public func boardingAllowed(_ player: PlayerID) -> Bool {
        guard Int(player) < boardingTechs.count, let tech = boardingTechs[Int(player)] else { return true }
        return isResearched(player: player, tech: tech)
    }

    /// The tech that unlocks fighting aboard for this player, if any.
    public func boardingTech(_ player: PlayerID) -> TechID? { Int(player) < boardingTechs.count ? boardingTechs[Int(player)] : nil }

    /// Setup: gate a player's boarding behind a tech.
    public mutating func setBoardingTech(player: PlayerID, _ tech: TechID?) {
        if boardingTechs.count < players.count { boardingTechs = Array(repeating: nil, count: players.count) }
        boardingTechs[Int(player)] = tech
    }

    /// Shields down (or none): parties can get across.
    public func shieldsDown(_ id: EntityID, _ t: Unit) -> Bool {
        let full = maxShields(id, t)
        return full <= 0 || t.shields <= full * Simulation.boardableShields || isOffline(t, .shields)
    }

    /// Strip a unit's orders and work (it's changing hands or going dark).
    mutating func clearAllOrders(_ id: EntityID) {
        moveOrders.remove(id); attackOrders.remove(id); abilityOrders.remove(id); stances.remove(id)
        buildOrders.remove(id); scanOrders.remove(id); transitOrders.remove(id)
        if let owner = units[id]?.owner { loseAssimilationCaster(id, owner: owner) }
        boardOrders.remove(id); sacrifices.remove(id); charges.remove(id); devourOrders.remove(id)
        miners.withValue(id) { $0.phase = .idle }
        ferries.withValue(id) { $0.phase = .seeking; $0.target = nil; $0.ordered = nil }
        units.withValue(id) { $0.autoTarget = nil }
        // Anyone still shooting at it stops (they'll pick it up again if it's still an enemy).
        let hunters = (0..<attackOrders.count).filter { attackOrders.values[$0].target == id }.map { attackOrders.entities[$0] }
        for h in hunters { attackOrders.remove(h) }
    }

    /// Hand a unit to another player: assimilation and capture.
    mutating func changeOwner(_ id: EntityID, to owner: PlayerID) {
        clearAllOrders(id)
        hulks.remove(id)
        units.withValue(id) { u in
            u.owner = owner
            u.status.cloakRemaining = 0
        }
        if productionQueues.has(id) { productionQueues.withValue(id) { $0 = ProductionQueue() } }
        // Its carrier craft come along.
        for d in 0..<crafts.count where crafts.values[d].carrier == id {
            units.withValue(crafts.entities[d]) { $0.owner = owner }
        }
    }

    public mutating func makeHulk(_ id: EntityID) {
        guard let u = units[id], !hulks.has(id), u.hull > 0 else { return }
        clearAllOrders(id)
        if productionQueues.has(id) { productionQueues.withValue(id) { $0 = ProductionQueue() } }
        units.withValue(id) { $0.crew = 0 }
        hulks.set(id, Hulk(remaining: Simulation.hulkLifetime, formerOwner: u.owner))
        boardings.remove(id)
        events.append(.becameHulk(unit: id, owner: u.owner))
    }

    /// Hull damage kills crew too; a crew wiped out leaves a hulk (dealt with after the damage pass).
    mutating func crewCasualties(_ u: inout Unit, id: EntityID, hullDamage: Float) {
        let complement = maxCrew(u)
        guard complement > 0, !hulks.has(id), hullDamage > 0 else { return }
        let floor = min(u.crew, complement * Simulation.crewFloor)
        u.crew = max(floor, u.crew - complement * hullDamage / max(maxHull(id, u), 1) * Simulation.crewLossPerHull)
    }

    mutating func boardingSystem() {
        let dt = Simulation.dt
        // Crews killed by gunfire.
        for id in crewless.sorted() where units[id].map({ $0.hull > 0 }) ?? false { makeHulk(id) }
        crewless.removeAll()

        // Boarders close in and send a party across.
        var finished: [EntityID] = []
        for d in 0..<boardOrders.count {
            let id = boardOrders.entities[d]
            let target = boardOrders.values[d].target
            guard canBoard(id, target), let u = units[id], let p = transforms[id]?.position, let tp = transforms[target]?.position,
                  let tu = units[target], let spec = archetypes[Int(u.archetype)].boarding else {
                finished.append(id)
                continue
            }
            let reach = spec.range + archetypes[Int(u.archetype)].radius + archetypes[Int(tu.archetype)].radius
            if SimMath.length(tp - p) > reach {
                if moveOrders[id].map({ SimMath.length($0.target - tp) > 30 }) ?? true { moveOrders.set(id, MoveOrder(target: tp)) }
                continue
            }
            moveOrders.remove(id)
            // A hulk needs a few hands; a fight takes the full party (always leaving the ship a skeleton crew).
            let wanted = hulks.has(target) ? min(4, spec.party) : spec.party
            let party = min(wanted, u.crew - 1)
            guard party >= 1 else { finished.append(id); continue }
            units.withValue(id) { $0.crew -= party }
            if var b = boardings[target] {
                b.strength = (b.strength * b.crew + spec.strength * party) / (b.crew + party)
                b.crew += party
                boardings.set(target, b)
            } else {
                boardings.set(target, Boarding(owner: u.owner, crew: party, strength: spec.strength))
                events.append(.boardingStarted(unit: target, by: u.owner))
            }
            finished.append(id)
        }
        for id in finished { boardOrders.remove(id) }

        // Fights aboard.
        var captured: [(EntityID, PlayerID, Float)] = []
        var over: [EntityID] = []
        for d in 0..<boardings.count {
            let id = boardings.entities[d]
            var b = boardings.values[d]
            guard var u = units[id] else { over.append(id); continue }
            let a = archetypes[Int(u.archetype)]
            let garrison: Float = (a.isStructure ? Simulation.garrisonStrength : Simulation.shipDefence) * a.crewStrength
            let defenders = hulks.has(id) ? 0 : u.crew
            let attackerLoss = defenders * garrison * Simulation.boardingLethality * dt
            let defenderLoss = b.crew * b.strength * Simulation.boardingLethality * dt
            b.crew = max(0, b.crew - attackerLoss)
            u.crew = max(0, defenders - defenderLoss)
            b.elapsed += dt
            units.withValue(id) { $0.crew = u.crew }
            if b.crew < 0.5 {
                over.append(id)
                events.append(.boardingRepelled(unit: id, by: b.owner))
                if u.crew < 0.5 && !hulks.has(id) { crewless.insert(id) }
            } else if u.crew < 0.5 && b.elapsed >= Simulation.claimSeconds {
                captured.append((id, b.owner, b.crew))
                over.append(id)
            } else {
                boardings.withValue(at: d) { $0 = b }
            }
        }
        for id in over { boardings.remove(id) }
        for (id, owner, crew) in captured {
            guard let u = units[id] else { continue }
            let from = hulks[id]?.formerOwner ?? u.owner
            changeOwner(id, to: owner)
            let aboard = min(crew, maxCrew(u))
            let secured = tick + UInt64(Simulation.securingSeconds * Float(Simulation.ticksPerSecond))
            units.withValue(id) { $0.crew = aboard; $0.securedUntil = secured }
            events.append(.captured(unit: id, by: owner, from: from))
            if from != owner { trophyCapture(by: owner, archetype: u.archetype) }
        }
        if !captured.isEmpty {
            rebuildGrid()
            checkElimination() // a player's last station or constructor may have changed hands
        }

        // Hulks break up.
        var expired: [EntityID] = []
        for d in 0..<hulks.count {
            hulks.withValue(at: d) { $0.remaining -= dt }
            if hulks.values[d].remaining <= 0 { expired.append(hulks.entities[d]) }
        }
        for id in expired where units[id] != nil { scriptDestroy(id) }

        // Crews refill near a friendly starbase or shipyard, paid from the crew stockpile.
        guard let crewID = crewResource, tick % 20 == 0 else { return }
        var docks: [(PlayerID, SIMD2<Float>)] = []
        for d in 0..<units.count {
            let id = units.entities[d]
            let a = archetypes[Int(units.values[d].archetype)]
            guard a.isStructure, !constructions.has(id), !hulks.has(id), let p = transforms[id]?.position else { continue }
            if isCrewDock(a) { docks.append((units.values[d].owner, p)) }
        }
        guard !docks.isEmpty else { return }
        for d in 0..<units.count {
            let id = units.entities[d]
            let u = units.values[d]
            let complement = maxCrew(u)
            guard complement > 0, u.crew < complement, !hulks.has(id), !constructions.has(id), boardings[id] == nil,
                  let p = transforms[id]?.position,
                  docks.contains(where: { $0.0 == u.owner && SimMath.length($0.1 - p) < Simulation.crewRefillRange }) else { continue }
            let want = min(complement - u.crew, Simulation.crewRefillRate)
            let paid = min(want, players[Int(u.owner)].stock[Int(crewID)])
            guard paid > 0 else { continue }
            players[Int(u.owner)].stock[Int(crewID)] -= paid
            units.withValue(at: d) { $0.crew += paid }
        }
    }
}
