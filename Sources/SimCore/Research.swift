public typealias TechID = Int32

/// Stats a researched tech can change for the researching player.
public enum TechStat: Int, CaseIterable, Sendable, Codable, Equatable {
    // Unit stats, multipliers.
    case hull, shields, shieldRegen, speed, sensorRange
    /// Weapon damage and range: per archetype, or per weapon (see `TechModifier.weapons`).
    case damage, weaponRange
    /// Stockpile cost of building the archetype.
    case cost
    /// Speed of building this archetype (at a station or as a construction site).
    case buildSpeed
    /// Speed of everything this station's queue works on (ships, upgrades, research).
    case productionSpeed
    /// Miners: harvest rate (optionally for one resource only) and cargo hold.
    case miningRate, cargo
    /// Stations: resource generation rate.
    case generation
    /// Stations: supply capacity added (not a multiplier) to every supply resource they provide.
    case supply
    /// Scanners: scan/salvage speed, and the reward they get from it.
    case scanSpeed, salvageYield
    /// Ships: how long their wrecks last.
    case wreckLifetime
    /// Hive: hull regrowth rate, breeding speed, adaptive armour cap (multipliers) and extra bred units per station
    /// (added, like supply).
    case hullRegen, breedSpeed, adaptation, broodCap
    /// Supply (officer) cost of building the archetype: the cost-side counterpart of `cost`, for supply resources.
    case supplyCost
}

/// One stat change from a tech. `value` is a multiplier, except for `.supply` where it is added.
public struct TechModifier: Sendable, Codable, Equatable {
    public var stat: TechStat
    public var value: Float
    /// Archetypes it applies to; empty = every archetype.
    public var archetypes: [ArchetypeID]
    /// Damage / range: only these weapons (empty = all weapons of the matching archetypes).
    public var weapons: [WeaponID]
    /// Mining rate: only this resource.
    public var resource: ResourceID?

    public init(stat: TechStat, value: Float, archetypes: [ArchetypeID] = [], weapons: [WeaponID] = [],
                resource: ResourceID? = nil) {
        self.stat = stat
        self.value = value
        self.archetypes = archetypes
        self.weapons = weapons
        self.resource = resource
    }
}

/// A researchable technology. Unlocks are expressed the other way round: units, upgrades and abilities
/// carry `requiresTechs`.
public struct TechArchetype: Sendable, Codable, Equatable {
    public var cost: [ResourceAmount]
    /// Seconds at a research station with no speed bonus.
    public var researchTime: Float
    /// Completed structures the player needs (typically a research station).
    public var requires: [ArchetypeID]
    /// Every inner list needs at least one researched tech (all of = several lists).
    public var requiresTechs: [[TechID]]
    /// Techs sharing a group exclude each other: researching one locks the rest for the match.
    public var exclusiveGroup: Int32?
    /// Epoch the player must have reached (the tech's tier, usually).
    public var minEpoch: Int = 1
    public var modifiers: [TechModifier]
    /// Abilities replaced by a stronger variant once researched (from → to).
    public var abilitySwaps: [AbilitySwap]

    public init(cost: [ResourceAmount] = [], researchTime: Float = 60, requires: [ArchetypeID] = [],
                requiresTechs: [[TechID]] = [], exclusiveGroup: Int32? = nil, modifiers: [TechModifier] = [],
                abilitySwaps: [AbilitySwap] = []) {
        self.cost = cost
        self.researchTime = researchTime
        self.requires = requires
        self.requiresTechs = requiresTechs
        self.exclusiveGroup = exclusiveGroup
        self.modifiers = modifiers
        self.abilitySwaps = abilitySwaps
    }
}

public struct AbilitySwap: Sendable, Codable, Equatable {
    public var from: AbilityID
    public var to: AbilityID
    public init(from: AbilityID, to: AbilityID) { self.from = from; self.to = to }
}

/// Everything a player's research adds up to, recomputed when a tech completes.
public struct PlayerModifiers: Sendable, Codable, Equatable {
    /// [archetype][TechStat.rawValue]; multipliers default 1, `.supply` defaults 0.
    public var unit: [[Float]]
    /// [weapon] → (damage, range) multipliers.
    public var weapon: [SIMD2<Float>]
    /// [resource] → mining rate multiplier.
    public var mining: [Float]
    /// Base ability → the variant the player uses.
    public var abilitySwaps: [AbilityID: AbilityID] = [:]

    init(archetypes: Int, weapons: Int, resources: Int) {
        var neutral = Array(repeating: Float(1), count: TechStat.allCases.count)
        neutral[TechStat.supply.rawValue] = 0
        neutral[TechStat.broodCap.rawValue] = 0
        unit = Array(repeating: neutral, count: archetypes)
        weapon = Array(repeating: SIMD2(1, 1), count: weapons)
        mining = Array(repeating: 1, count: resources)
    }

    public func value(_ stat: TechStat, _ archetype: ArchetypeID) -> Float {
        unit.indices.contains(Int(archetype)) ? unit[Int(archetype)][stat.rawValue] : (stat == .supply || stat == .broodCap ? 0 : 1)
    }
}

public enum TechStatus: UInt8, Sendable, Codable, Equatable {
    case available, researched, locked
}

extension Simulation {
    // MARK: Queries

    public func techStatus(player: PlayerID, tech: TechID) -> TechStatus {
        players[Int(player)].techs[Int(tech)]
    }

    public func isResearched(player: PlayerID, tech: TechID) -> Bool {
        techStatus(player: player, tech: tech) == .researched
    }

    /// Every group has at least one researched tech.
    public func meetsTechs(player: PlayerID, _ groups: [[TechID]]) -> Bool {
        groups.allSatisfy { $0.contains { isResearched(player: player, tech: $0) } }
    }

    func firstMissingTech(player: PlayerID, _ groups: [[TechID]]) -> TechID? {
        groups.first { !$0.contains { isResearched(player: player, tech: $0) } }?.first
    }

    public func modifiers(_ player: PlayerID) -> PlayerModifiers { players[Int(player)].modifiers }

    func mod(_ owner: PlayerID, _ stat: TechStat, _ archetype: ArchetypeID) -> Float {
        players[Int(owner)].modifiers.value(stat, archetype)
    }

    /// Damage multiplier from research for one weapon fired by one archetype.
    func techDamage(_ owner: PlayerID, _ archetype: ArchetypeID, _ weapon: WeaponID) -> Float {
        let m = players[Int(owner)].modifiers
        return m.value(.damage, archetype) * (m.weapon.indices.contains(Int(weapon)) ? m.weapon[Int(weapon)].x : 1)
            * trophyFactor(owner)
    }

    func techRange(_ owner: PlayerID, _ archetype: ArchetypeID, _ weapon: WeaponID) -> Float {
        let m = players[Int(owner)].modifiers
        return m.value(.weaponRange, archetype) * (m.weapon.indices.contains(Int(weapon)) ? m.weapon[Int(weapon)].y : 1)
    }

    /// The ability a unit actually uses in a slot, after research swaps.
    public func resolvedAbility(owner: PlayerID, _ base: AbilityID) -> AbilityID {
        players[Int(owner)].modifiers.abilitySwaps[base] ?? base
    }

    /// Stockpile cost after research discounts (supply costs are not scaled).
    public func effectiveCost(player: PlayerID, archetype: ArchetypeID) -> [ResourceAmount] {
        let factor = mod(player, .cost, archetype), supply = mod(player, .supplyCost, archetype)
        guard factor != 1 || supply != 1 else { return archetypes[Int(archetype)].cost }
        return archetypes[Int(archetype)].cost.map { c in
            guard Int(c.resource) < resourceKinds.count else { return c }
            switch resourceKinds[Int(c.resource)] {
            case .stockpile: return ResourceAmount(c.resource, (c.amount * factor).rounded())
            case .supply: return ResourceAmount(c.resource, (c.amount * supply).rounded())
            }
        }
    }

    /// Setup: modifiers a player has all game (a faction variant such as the Chorus's Inevitable doctrine), applied
    /// before research, doctrines and epochs.
    public mutating func setStandingModifiers(player: PlayerID, _ mods: [TechModifier]) {
        players[Int(player)].standingModifiers = mods
        refreshModifiers(player)
    }

    public func standingModifiers(player: PlayerID) -> [TechModifier] { players[Int(player)].standingModifiers }

    /// Queued anywhere by this player.
    func isQueued(player: PlayerID, tech: TechID) -> Bool {
        for d in 0..<productionQueues.count where units[productionQueues.entities[d]]?.owner == player {
            if productionQueues.values[d].items.contains(.research(tech)) { return true }
        }
        return false
    }

    /// Why `player` can't queue `tech` at `station` right now, or nil.
    public func researchBlocker(player: PlayerID, station: EntityID, tech id: TechID) -> RejectReason? {
        guard Int(id) < techs.count, let u = units[station], u.owner == player, !constructions.has(station),
              archetypes[Int(u.archetype)].researches else { return .notBuildable }
        switch techStatus(player: player, tech: id) {
        case .researched: return .maxLevel
        case .locked: return .lockedOut
        case .available: break
        }
        let tech = techs[Int(id)]
        if isQueued(player: player, tech: id) { return .maxLevel }
        // A sibling of an exclusive group already queued: that choice is being made.
        if let group = tech.exclusiveGroup {
            for (i, other) in techs.enumerated() where i != Int(id) && other.exclusiveGroup == group {
                if isQueued(player: player, tech: TechID(i)) { return .lockedOut }
            }
        }
        if let missing = firstMissingTech(player: player, tech.requiresTechs) { return .missingTech(missing) }
        if let e = epochBlocker(player, tech.minEpoch) { return e }
        return costBlocker(player: player, cost: tech.cost, requires: tech.requires)
    }

    // MARK: Completing research

    mutating func completeResearch(_ id: TechID, player: PlayerID) {
        guard techStatus(player: player, tech: id) == .available else { return }
        players[Int(player)].techs[Int(id)] = .researched
        if let group = techs[Int(id)].exclusiveGroup {
            for (i, other) in techs.enumerated() where i != Int(id) && other.exclusiveGroup == group {
                players[Int(player)].techs[i] = .locked
            }
        }
        refreshModifiers(player)
        events.append(.researchCompleted(player: player, tech: id))
    }

    /// Recomputes a player's modifiers (research plus doctrines of their standing stations). Growth in max hull or
    /// shields is added to current values (damage taken is kept); a loss clamps them.
    mutating func refreshModifiers(_ player: PlayerID) {
        var before: [(EntityID, Float, Float)] = []
        for d in 0..<units.count where units.values[d].owner == player {
            let e = units.entities[d], u = units.values[d]
            before.append((e, maxHull(e, u), maxShields(e, u)))
        }
        recomputeModifiers(player)
        for (e, hull, shields) in before {
            guard var u = units[e] else { continue }
            let newHull = maxHull(e, u), newShields = maxShields(e, u)
            u.hull = min(newHull, u.hull + max(0, newHull - hull))
            if !constructions.has(e) { u.shields = min(newShields, u.shields + max(0, newShields - shields)) }
            units[e] = u
        }
    }

    mutating func recomputeModifiers(_ player: PlayerID) {
        var m = PlayerModifiers(archetypes: archetypes.count, weapons: weapons.count, resources: resourceKinds.count)
        // Research, then the doctrines of the player's completed stations (each archetype counts once).
        var sources: [[TechModifier]] = [players[Int(player)].standingModifiers]
        var swaps: [[AbilitySwap]] = []
        for (i, tech) in techs.enumerated() where players[Int(player)].techs[i] == .researched {
            sources.append(tech.modifiers)
            swaps.append(tech.abilitySwaps)
        }
        var doctrineArchetypes: Set<ArchetypeID> = []
        for d in 0..<units.count where units.values[d].owner == player && !constructions.has(units.entities[d]) {
            let a = units.values[d].archetype
            if !archetypes[Int(a)].doctrine.isEmpty { doctrineArchetypes.insert(a) }
        }
        for a in doctrineArchetypes.sorted() { sources.append(archetypes[Int(a)].doctrine) }
        // Epochs reached (2 and up).
        let reached = players[Int(player)].epoch - 1
        if Int(player) < epochRules.count { for rule in epochRules[Int(player)].prefix(max(0, reached)) { sources.append(rule.modifiers) } }
        for mods in sources {
            for mod in mods {
                if mod.stat == .miningRate, let r = mod.resource {
                    if m.mining.indices.contains(Int(r)) { m.mining[Int(r)] *= mod.value }
                    continue
                }
                if (mod.stat == .damage || mod.stat == .weaponRange) && !mod.weapons.isEmpty {
                    for w in mod.weapons where m.weapon.indices.contains(Int(w)) {
                        if mod.stat == .damage { m.weapon[Int(w)].x *= mod.value } else { m.weapon[Int(w)].y *= mod.value }
                    }
                    continue
                }
                let targets = mod.archetypes.isEmpty ? Array(0..<archetypes.count) : mod.archetypes.map(Int.init)
                for a in targets where m.unit.indices.contains(a) {
                    if mod.stat == .supply || mod.stat == .broodCap { m.unit[a][mod.stat.rawValue] += mod.value }
                    else { m.unit[a][mod.stat.rawValue] *= mod.value }
                }
            }
        }
        for list in swaps { for swap in list { m.abilitySwaps[swap.from] = swap.to } }
        players[Int(player)].modifiers = m
    }

    /// Test and scenario setup: mark a tech researched without paying for it.
    public mutating func grantTech(_ id: TechID, player: PlayerID) {
        completeResearch(id, player: player)
    }
}
