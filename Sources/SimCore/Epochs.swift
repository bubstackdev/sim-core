/// Epochs: each player starts in epoch 1 and advances (a paid, slow queue item at a starbase or headquarters) to
/// unlock the next research tier, new ships and stations, and a faction bonus.

/// One requirement option for an advance: own at least `count` completed units of any of `archetypes`.
public struct EpochRequirement: Sendable, Codable, Equatable {
    public var archetypes: [ArchetypeID]
    public var count: Int
    public init(archetypes: [ArchetypeID], count: Int = 1) {
        self.archetypes = archetypes
        self.count = count
    }
}

/// Advancing into one epoch (2 or 3) for one player's faction.
public struct EpochRule: Sendable, Codable, Equatable {
    public var cost: [ResourceAmount]
    public var time: Float
    /// `need` of these must be met.
    public var options: [EpochRequirement]
    public var need: Int
    /// Player modifiers from this epoch on (bonuses, starbase growth).
    public var modifiers: [TechModifier]

    public init(cost: [ResourceAmount], time: Float, options: [EpochRequirement], need: Int, modifiers: [TechModifier] = []) {
        self.cost = cost
        self.time = time
        self.options = options
        self.need = need
        self.modifiers = modifiers
    }
}

extension Simulation {
    public func epoch(of player: PlayerID) -> Int { players[Int(player)].epoch }

    /// Setup: the advance rules for a player (index 0 = advancing to epoch 2).
    public mutating func setEpochRules(player: PlayerID, _ rules: [EpochRule]) {
        epochRules[Int(player)] = rules
    }

    public func nextEpochRule(_ player: PlayerID) -> EpochRule? {
        let i = players[Int(player)].epoch - 1
        return epochRules[Int(player)].indices.contains(i) ? epochRules[Int(player)][i] : nil
    }

    /// How many of the next advance's requirement options are met.
    public func epochRequirementsMet(_ player: PlayerID) -> Int {
        guard let rule = nextEpochRule(player) else { return 0 }
        return rule.options.filter { epochRequirementCount(player, option: $0) >= $0.count }.count
    }

    /// Completed units satisfying one option of an epoch rule.
    public func epochRequirementCount(_ player: PlayerID, option: EpochRequirement) -> Int {
        var count = 0
        for d in 0..<units.count where units.values[d].owner == player && !constructions.has(units.entities[d]) {
            if option.archetypes.contains(units.values[d].archetype) { count += 1 }
        }
        return count
    }

    public func advanceQueued(_ player: PlayerID) -> Bool {
        for d in 0..<productionQueues.count where units[productionQueues.entities[d]]?.owner == player {
            if productionQueues.values[d].items.contains(where: { $0.advance != nil }) { return true }
        }
        return false
    }

    /// Why `player` can't start advancing at `station` now, or nil.
    public func advanceBlocker(player: PlayerID, station: EntityID) -> RejectReason? {
        guard let u = units[station], u.owner == player, !constructions.has(station),
              archetypes[Int(u.archetype)].advancesEpoch else { return .notBuildable }
        guard let rule = nextEpochRule(player) else { return .maxLevel }
        if advanceQueued(player) { return .maxLevel }
        if epochRequirementsMet(player) < rule.need { return .epochRequirements }
        return costBlocker(player: player, cost: rule.cost, requires: [])
    }

    /// The epoch a unit, upgrade or tech needs, if the player hasn't reached it.
    func epochBlocker(_ player: PlayerID, _ minEpoch: Int) -> RejectReason? {
        epoch(of: player) < minEpoch ? .needsEpoch(minEpoch) : nil
    }

    /// Tests and scripting: move a player straight up to `epoch` (bonuses included).
    public mutating func grantEpoch(_ epoch: Int, player: PlayerID) {
        while players[Int(player)].epoch < epoch { completeAdvance(player, to: players[Int(player)].epoch + 1) }
    }

    mutating func completeAdvance(_ player: PlayerID, to epoch: Int, at station: EntityID? = nil) {
        guard players[Int(player)].epoch == epoch - 1 else { return }
        players[Int(player)].epoch = epoch
        refreshModifiers(player)
        events.append(.epochAdvanced(player: player, epoch: epoch))
        if let station { events.append(.epochCommissioned(station: station, player: player, epoch: epoch)) }
    }
}
