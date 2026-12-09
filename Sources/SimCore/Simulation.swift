/// The deterministic game simulation.
///
/// A value type: copying a `Simulation` forks the game state, which makes determinism tests,
/// replays and (later) rollback trivial. Advance it only via `step()`; change it only via
/// commands scheduled for a tick.
public struct Simulation: Sendable, Codable {
    public static let ticksPerSecond = 20
    public static let dt: Float = 1.0 / Float(ticksPerSecond)
    /// Seconds without damage before shields start regenerating.
    public static let shieldRegenDelay: Float = 3

    public internal(set) var tick: UInt64 = 0
    public internal(set) var archetypes: [UnitArchetype]
    public internal(set) var weapons: [WeaponArchetype]
    public internal(set) var abilities: [AbilityArchetype]
    public internal(set) var upgrades: [UpgradeArchetype]
    public internal(set) var techs: [TechArchetype]

    var entities = EntityAllocator()
    public internal(set) var transforms = ComponentStore<Transform>()
    public internal(set) var previousTransforms = ComponentStore<Transform>()
    public internal(set) var motions = ComponentStore<Motion>()
    public internal(set) var units = ComponentStore<Unit>()
    public internal(set) var moveOrders = ComponentStore<MoveOrder>()
    public internal(set) var attackOrders = ComponentStore<AttackOrder>()
    public internal(set) var armaments = ComponentStore<Armament>()
    public internal(set) var projectiles: [Projectile] = []
    public internal(set) var deposits = ComponentStore<Deposit>()
    public internal(set) var miners = ComponentStore<Miner>()
    public internal(set) var constructions = ComponentStore<Construction>()
    public internal(set) var buildOrders = ComponentStore<BuildOrder>()
    public internal(set) var productionQueues = ComponentStore<ProductionQueue>()
    public internal(set) var abilityOrders = ComponentStore<AbilityOrder>()
    public internal(set) var abilityCooldowns = ComponentStore<AbilityCooldowns>()
    public internal(set) var stationUpgrades = ComponentStore<StationUpgrades>()
    public internal(set) var salvage = ComponentStore<Salvage>()
    public internal(set) var scanOrders = ComponentStore<ScanOrder>()
    public internal(set) var stances = ComponentStore<Stance>()
    public internal(set) var hangars = ComponentStore<Hangar>()
    public internal(set) var crafts = ComponentStore<Craft>()
    public internal(set) var strikes: [PendingStrike] = []
    public internal(set) var wormholes: [Wormhole]
    /// Team per player (index = PlayerID). Players on one team are allies; default: everyone on their own.
    public internal(set) var teams: [Int]
    /// Per player: rules for advancing to epoch 2, 3, … (index 0 = epoch 2).
    public internal(set) var epochRules: [[EpochRule]]
    public internal(set) var transitOrders = ComponentStore<TransitOrder>()
    public internal(set) var transits = ComponentStore<Transit>()
    var wormholeExitCooldowns: [Int: UInt64]?
    public internal(set) var channels = ComponentStore<Channel>()
    public internal(set) var broods = ComponentStore<Brood>()
    public internal(set) var sacrifices = ComponentStore<Sacrifice>()
    public internal(set) var hulks = ComponentStore<Hulk>()
    public internal(set) var boardOrders = ComponentStore<BoardOrder>()
    public internal(set) var boardings = ComponentStore<Boarding>()
    /// Logistics (wave 3): ferries' state, and per player trophy stacks and tallies.
    public internal(set) var ferries = ComponentStore<Ferry>()
    public internal(set) var logistics: [LogisticsState] = []
    /// Roster wave 3: ships mid-charge, and devourers' feeding orders.
    public internal(set) var charges = ComponentStore<Charge>()
    public internal(set) var devourOrders = ComponentStore<DevourOrder>()
    /// The stockpile crews are refilled from (setup: "crew"); nil = no refills.
    public internal(set) var crewResource: ResourceID?
    /// Per player: the tech that unlocks fighting aboard (nil = boarding needs nothing).
    public internal(set) var boardingTechs: [TechID?] = []
    /// Units whose crew gunfire wiped out this tick (they turn into hulks after the damage pass).
    var crewless: Set<EntityID> = []
    /// Removed this tick without dying (sacrificed): no wreck, no destroyed event.
    var quietRemovals: Set<EntityID> = []
    /// Paid once per enemy unit type a player first sees.
    public internal(set) var discoveryReward: ResourceAmount?
    /// How destroyed ships leave wrecks (nil = no wrecks).
    public internal(set) var wreckRule: WreckRule?

    public internal(set) var resourceKinds: [ResourceKind]
    public internal(set) var players: [PlayerState]
    /// Players with no stations, constructors, or mobile production left. Set once, never cleared.
    public internal(set) var eliminated: [Bool]
    /// Diplomacy (free-for-all deals): off unless setup turns it on.
    public internal(set) var diplomacyEnabled = false
    /// Player × player (both orders kept in step).
    public internal(set) var relations: [Relation] = []
    public internal(set) var offers: [DealOffer] = []
    var nextOfferID = 1
    /// Playable area, centered on the origin. Structures must be placed inside it.
    public internal(set) var mapSize: SIMD2<Float>?
    public internal(set) var nebulae: [NebulaZone]
    public internal(set) var terrain: [TerrainObstacle]?
    public internal(set) var eclipse: EclipseSchedule?
    public var eclipsePhase: EclipsePhase? { eclipse?.phase(at: tick) }
    /// Per-player fog of war (empty when there is no map size: everything visible).
    var fog: [FogGrid]
    /// Per player (with fog): what they know of each unit not on their side (see Detection.swift).
    var contacts: [[EntityID: ContactLevel]] = []
    /// Per player: decoys they hold as blips.
    var decoyContacts: [[UInt32]] = []
    /// Ships hidden by a friendly veil this pass.
    var veiled: Set<EntityID> = []
    var pings: [Ping] = []
    public internal(set) var decoys: [Decoy] = []
    var nextDecoyID: UInt32 = 1

    /// Presentation events produced by the most recent `step()`.
    public internal(set) var events: [SimEvent] = []

    var pendingCommands: [UInt64: [Command]] = [:]
    var rng: SimRandom
    var grid = SpatialGrid(cellSize: 128)
    var nextProjectileID: UInt32 = 1
    var pendingDeaths: [EntityID] = []

    public init(archetypes: [UnitArchetype], weapons: [WeaponArchetype] = [],
                abilities: [AbilityArchetype] = [], upgrades: [UpgradeArchetype] = [],
                techs: [TechArchetype] = [], resources: [ResourceKind] = [], playerCount: Int = 2,
                mapSize: SIMD2<Float>? = nil, nebulae: [NebulaZone] = [], fogOfWar: Bool = false,
                discoveryReward: ResourceAmount? = nil, wreckRule: WreckRule? = nil, wormholes: [Wormhole] = [],
                terrain: [TerrainObstacle]? = nil, eclipse: EclipseSchedule? = nil, seed: UInt64) {
        self.wormholes = wormholes
        self.teams = Array(0..<playerCount)
        self.epochRules = Array(repeating: [], count: playerCount)
        self.discoveryReward = discoveryReward
        self.wreckRule = wreckRule
        self.nebulae = nebulae
        self.terrain = terrain
        self.eclipse = eclipse
        self.fog = fogOfWar && mapSize != nil
            ? Array(repeating: FogGrid(mapSize: mapSize!, cellSize: Simulation.fogCellSize), count: playerCount) : []
        self.archetypes = archetypes
        self.weapons = weapons
        self.abilities = abilities
        self.upgrades = upgrades
        self.techs = techs
        self.resourceKinds = resources
        self.players = Array(repeating: PlayerState(
            stock: Array(repeating: 0, count: resources.count),
            techs: Array(repeating: .available, count: techs.count),
            modifiers: PlayerModifiers(archetypes: archetypes.count, weapons: weapons.count, resources: resources.count),
            discovered: Array(repeating: false, count: archetypes.count),
            uniqueBuilt: Array(repeating: false, count: archetypes.count)),
            count: playerCount)
        self.eliminated = Array(repeating: false, count: playerCount)
        self.logistics = Array(repeating: LogisticsState(), count: playerCount)
        self.relations = Array(repeating: Relation(), count: playerCount * playerCount)
        self.mapSize = mapSize
        self.rng = SimRandom(seed: seed)
    }

    // MARK: Setup

    /// Extend a validated older snapshot without changing any ID or definition it already uses.
    public mutating func appendDefinitions(from current: Simulation) {
        let extraUnits = current.archetypes.count - archetypes.count
        let extraWeapons = current.weapons.count - weapons.count
        let extraAbilities = current.abilities.count - abilities.count
        guard extraUnits >= 0, extraWeapons >= 0, extraAbilities >= 0,
              extraUnits > 0 || extraWeapons > 0 || extraAbilities > 0 else { return }
        archetypes += current.archetypes.suffix(extraUnits)
        weapons += current.weapons.suffix(extraWeapons)
        abilities += current.abilities.suffix(extraAbilities)
        for player in players.indices {
            players[player].discovered += Array(repeating: false, count: extraUnits)
            players[player].uniqueBuilt += Array(repeating: false, count: extraUnits)
            recomputeModifiers(PlayerID(player))
        }
    }

    /// Spawns a unit. `underConstruction` places a structure as a fresh construction site.
    @discardableResult
    /// Scripting and tests: destroy a unit as if killed (death handling, wrecks and events run on the next tick).
    public mutating func scriptDestroy(_ id: EntityID) {
        guard units[id] != nil else { return }
        units.withValue(id) { $0.hull = 0 }
        pendingDeaths.append(id)
    }

    public mutating func spawnUnit(archetype: ArchetypeID, owner: PlayerID,
                                   position: SIMD2<Float>, heading: Float = 0,
                                   underConstruction: Bool = false) -> EntityID {
        let a = archetypes[Int(archetype)]
        let id = entities.create()
        let altitude = a.isStructure ? 0 : rng.range(-1.5, 1.5)
        let t = Transform(position: position, heading: SimMath.wrapAngle(heading), altitude: altitude)
        transforms.set(id, t)
        previousTransforms.set(id, t)
        motions.set(id, Motion())
        if underConstruction {
            units.set(id, Unit(archetype: archetype, owner: owner,
                               hull: a.hull * Simulation.siteStartingHull, shields: 0))
            constructions.set(id, Construction())
        } else {
            units.set(id, Unit(archetype: archetype, owner: owner, hull: a.hull, shields: a.shields, crew: a.crew))
            // Research bonuses to max hull and shields apply from the start.
            if var u = units[id], Int(owner) < players.count {
                u.hull = maxHull(id, u)
                u.shields = maxShields(id, u)
                units[id] = u
            }
        }
        if a.mining != nil { miners.set(id, Miner()) }
        if let spec = a.hangar, !underConstruction { hangars.set(id, Hangar(docked: spec.startsEmpty ? 0 : spec.capacity)) }
        if a.ferry != nil { ferries.set(id, Ferry()) }
        if a.breeds != nil { broods.set(id, Brood()) }
        units.withValue(id) { $0.energy = a.maxEnergy }
        if !a.abilities.isEmpty {
            abilityCooldowns.set(id, AbilityCooldowns(remaining: Array(repeating: 0, count: a.abilities.count)))
        }
        // Ship production can take place in a station or aboard a mobile yard.
        if a.builds.contains(where: { !archetypes[Int($0)].isStructure })
            || (a.isStructure && (a.researches || a.advancesEpoch || upgrades.contains { $0.appliesTo.contains(archetype) })) {
            productionQueues.set(id, ProductionQueue())
        }
        if !a.weapons.isEmpty {
            // Stagger initial cooldowns so mounts don't fire in lockstep volleys.
            let mounts = a.weapons.enumerated().map { i, w in
                WeaponMount(weapon: w, cooldown: weapons[Int(w)].cooldown * 0.25 * Float(i) / Float(a.weapons.count),
                            facing: i < a.weaponFacings.count ? a.weaponFacings[i] : 0)
            }
            armaments.set(id, Armament(mounts: mounts))
        }
        rebuildGrid()
        return id
    }

    @discardableResult
    public mutating func spawnDeposit(resource: ResourceID, amount: Float, position: SIMD2<Float>,
                                      radius: Float = 40, richness: Float = 1) -> EntityID {
        let id = entities.create()
        deposits.set(id, Deposit(resource: resource, position: position, radius: radius,
                                 remaining: amount, initial: amount, richness: richness))
        return id
    }

    public mutating func setStock(player: PlayerID, resource: ResourceID, amount: Float) {
        players[Int(player)].stock[Int(resource)] = amount
    }

    public func isAlive(_ id: EntityID) -> Bool { entities.isAlive(id) }

    // MARK: Commands

    /// Queue a command to execute at the start of `tick` (must be in the future or now).
    public mutating func schedule(_ command: Command, at tick: UInt64) {
        precondition(tick >= self.tick, "cannot schedule a command in the past")
        pendingCommands[tick, default: []].append(command)
    }

    // MARK: Tick

    public mutating func step() {
        events.removeAll(keepingCapacity: true)
        previousTransforms = transforms
        for i in projectiles.indices { projectiles[i].previousPosition = projectiles[i].position }

        applyCommands()
        diplomacySystem()
        visibilitySystem()
        discoverySystem()
        wormholeSystem()
        hangarSystem()
        stanceSystem()
        movementSystem()
        chargeSystem()
        decoySystem()
        rebuildGrid()
        separationSystem()
        rebuildGrid()
        weaponSystem()
        projectileSystem()
        abilitySystem()
        channelSystem()
        auraSystem()
        strikeSystem()
        statusSystem()
        dockServiceSystem()
        nebulaSystem()
        shieldSystem()
        hiveSystem()
        minerSystem()
        constructionSystem()
        salvageSystem()
        devourSystem()
        sacrificeSystem()
        productionSystem()
        generationSystem()
        breedSystem()
        boardingSystem()
        ferrySystem()
        trophySystem()
        resolveDeaths()
        tick += 1
    }

    mutating func applyCommands() {
        guard let commands = pendingCommands.removeValue(forKey: tick) else { return }
        for command in commands { apply(command) }
    }

    mutating func apply(_ command: Command) {
        let player = command.player
        /// The player's units that are on the map (not inside a wormhole).
        func owned(_ ids: [EntityID]) -> [EntityID] {
            ids.filter { units[$0]?.owner == player && transforms.has($0) && !hulks.has($0) }.sorted()
        }
        /// Mobile and commandable (carrier craft manage themselves).
        func mobile(_ ids: [EntityID]) -> [EntityID] {
            owned(ids).filter { !archetypes[Int(units[$0]!.archetype)].isStructure && !crafts.has($0) }
        }
        /// Plain orders replace whatever job a unit had.
        func clearJobs(_ id: EntityID) {
            moveOrders.remove(id)
            attackOrders.remove(id)
            buildOrders.remove(id)
            abilityOrders.remove(id)
            scanOrders.remove(id)
            stances.remove(id)
            transitOrders.remove(id)
            boardOrders.remove(id)
            charges.remove(id)
            devourOrders.remove(id)
            miners.withValue(id) { $0.phase = .idle }
            ferries.withValue(id) { $0.phase = .manual; $0.target = nil; $0.ordered = nil }
        }

        switch command.kind {
        case let .move(ids, target):
            let mine = mobile(ids)
            guard !mine.isEmpty else { return }
            for (id, order) in zip(mine, groupMoveOrders(mine, to: target)) {
                clearJobs(id)
                moveOrders.set(id, order)
            }

        case let .attackMove(ids, target):
            let mine = mobile(ids)
            guard !mine.isEmpty else { return }
            for (id, order) in zip(mine, groupMoveOrders(mine, to: target)) {
                clearJobs(id)
                stances.set(id, .attackMove(destination: order.target))
                moveOrders.set(id, order)
            }

        case let .patrol(ids, target):
            let mine = mobile(ids)
            guard !mine.isEmpty else { return }
            for (id, order) in zip(mine, groupMoveOrders(mine, to: target)) {
                clearJobs(id)
                stances.set(id, .patrol(a: transforms[id]!.position, b: order.target, toB: true))
                moveOrders.set(id, order)
            }

        case let .setFormation(ids, formation):
            for id in mobile(ids) { units.withValue(id) { $0.formation = formation } }

        case let .setEngagement(ids, engagement):
            for id in mobile(ids) { units.withValue(id) { $0.engagement = engagement } }

        case let .board(ids, target):
            for id in mobile(ids) where canBoard(id, target) {
                clearJobs(id)
                boardOrders.set(id, BoardOrder(target: target))
            }

        case let .ferry(ids, target):
            for id in mobile(ids) where canFerry(id, to: target) {
                clearJobs(id)
                ferries.withValue(id) { $0.phase = .seeking; $0.ordered = target }
            }

        case let .devour(ids, target):
            for id in mobile(ids) where canDevour(id, target) {
                clearJobs(id)
                devourOrders.set(id, DevourOrder(target: target))
            }

        case let .proposeDeal(to, terms): proposeDeal(from: player, to: to, terms: terms)
        case let .answerDeal(offer, accept, reason): answerDeal(by: player, offer: offer, accept: accept, reason: reason)
        case let .gift(to, amounts): gift(from: player, to: to, amounts: amounts)
        case let .leaveAlliance(other): leaveAlliance(by: player, with: other)

        case let .guard(ids, target):
            guard let guarded = units[target], guarded.owner == player else { return }
            for id in mobile(ids) where id != target {
                clearJobs(id)
                stances.set(id, .guarding(target: target))
            }

        case let .attack(ids, target):
            guard let victim = units[target], hostile(victim.owner, player) else { return }
            for id in mobile(ids) where armaments.has(id) {
                clearJobs(id)
                attackOrders.set(id, AttackOrder(target: target))
            }

        case let .attackSubsystem(ids, target, subsystem):
            guard let victim = units[target], hostile(victim.owner, player) else { return }
            for id in mobile(ids) where armaments.has(id) {
                clearJobs(id)
                attackOrders.set(id, AttackOrder(target: target, subsystem: subsystem))
            }

        case let .useAbility(ids, ability, target):
            // `ability` may name the base ability or the player's researched variant of it.
            let casters = owned(ids).compactMap { id -> (EntityID, Int)? in
                guard let u = units[id], let slot = archetypes[Int(u.archetype)].abilities.firstIndex(where: {
                    $0 == ability || resolvedAbility(owner: player, $0) == ability
                }) else { return nil }
                return (id, slot)
            }
            guard let first = casters.first, Int(ability) < abilities.count else { return }
            let used = resolvedAbility(owner: player, archetypes[Int(units[first.0]!.archetype)].abilities[first.1])
            if let missing = firstMissingTech(player: player, abilities[Int(used)].requiresTechs) {
                return reject(player, .missingTech(missing))
            }
            let kind = abilities[Int(used)].target
            if let threshold = abilities[Int(used)].assimilationThreshold {
                guard case let .unit(id) = target else { return reject(player, .assimilation(.invalidTarget)) }
                if let failure = assimilationTargetBlocker(player: player, target: id, threshold: threshold) {
                    return reject(player, .assimilation(failure))
                }
            }
            if abilities[Int(used)].needsVision {
                switch target {
                case let .unit(t): if !canSee(player, t) { return reject(player, .notVisible) }
                case let .point(p): if let fog = fogGrid(for: player), !fog.isVisible(p) { return reject(player, .notVisible) }
                case .none: break
                }
            }
            if kind == .caster {
                for (id, slot) in casters { abilityOrders.set(id, AbilityOrder(slot: slot, target: .none)) }
            } else {
                // Smart cast: the nearest unit that is ready and can pay goes.
                let point: SIMD2<Float>? = {
                    switch target {
                    case let .unit(t): return transforms[t]?.position
                    case let .point(p): return p
                    case .none: return nil
                    }
                }()
                guard let point else { return }
                let ready = casters.filter { canCast($0.0, slot: $0.1) }
                let pool = ready.isEmpty ? casters : ready
                let best = pool.min {
                    (SimMath.length(transforms[$0.0]!.position - point), $0.0) < (SimMath.length(transforms[$1.0]!.position - point), $1.0)
                }!
                if !archetypes[Int(units[best.0]!.archetype)].isStructure {
                    moveOrders.remove(best.0)
                }
                abilityOrders.set(best.0, AbilityOrder(slot: best.1, target: target))
            }

        case let .stop(ids):
            for id in owned(ids) { clearJobs(id) }

        case let .mine(ids, depositID):
            guard let deposit = deposits[depositID], deposit.remaining > 0 else { return }
            for id in mobile(ids) {
                guard let spec = archetypes[Int(units[id]!.archetype)].mining,
                      spec.rate(for: deposit.resource) != nil, var miner = miners[id] else { continue }
                clearJobs(id)
                miner.deposit = depositID
                miner.wants = deposit.resource
                // Full, or holding a different ore: unload first, then head for the new deposit.
                let other = miner.cargo > 0 && (miner.cargoResource ?? spec.resource) != deposit.resource
                miner.phase = miner.cargo >= spec.capacity || other ? .toRefinery : .toDeposit
                miners[id] = miner
            }

        case let .transit(ids, wormhole):
            guard wormholes.indices.contains(wormhole) else { return }
            for id in mobile(ids) where canUseWormhole(wormhole, for: id) {
                clearJobs(id)
                transitOrders.set(id, TransitOrder(wormhole: wormhole))
                moveOrders.set(id, MoveOrder(target: wormholes[wormhole].position))
            }

        case let .scan(ids, target):
            guard salvage[target] != nil else { return }
            for id in mobile(ids) where canScan(id, target) {
                clearJobs(id)
                scanOrders.set(id, ScanOrder(target: target))
            }

        case let .build(ids, structure, position, heading):
            guard Int(structure) < archetypes.count, archetypes[Int(structure)].isStructure else {
                return reject(player, .notBuildable)
            }
            let builders = mobile(ids).filter { archetypes[Int(units[$0]!.archetype)].builds.contains(structure) }
            guard !builders.isEmpty else { return reject(player, .notBuildable) }
            if let reason = buildBlocker(player: player, archetype: structure) { return reject(player, reason) }
            guard canPlace(structure, at: position) else { return reject(player, .invalidPlacement) }
            pay(player, cost: effectiveCost(player: player, archetype: structure))
            let site = spawnUnit(archetype: structure, owner: player, position: position,
                                 heading: heading, underConstruction: true)
            events.append(.constructionStarted(site: site, owner: player))
            for id in builders {
                clearJobs(id)
                buildOrders.set(id, BuildOrder(site: site))
            }

        case let .assist(ids, site):
            guard units[site]?.owner == player, constructions.has(site) else { return }
            let structure = units[site]!.archetype
            for id in mobile(ids) where archetypes[Int(units[id]!.archetype)].builds.contains(structure) {
                clearJobs(id)
                buildOrders.set(id, BuildOrder(site: site))
            }

        case let .produce(structure, unit):
            if let reason = productionBlocker(player: player, structure: structure, unit: unit) {
                reject(player, reason)
                events.append(.productionRejected(player: player, station: structure, unit: unit))
                return
            }
            let stockpile = effectiveCost(player: player, archetype: unit).filter {
                resourceKinds.indices.contains(Int($0.resource)) && resourceKinds[Int($0.resource)] == .stockpile
            }
            pay(player, cost: stockpile)
            productionQueues.withValue(structure) { $0.append(.unit(unit), paidStockpile: stockpile) }

        case let .upgrade(structure, upgradeID):
            guard let station = units[structure], station.owner == player, !constructions.has(structure),
                  var queue = productionQueues[structure], Int(upgradeID) < upgrades.count,
                  upgrades[Int(upgradeID)].appliesTo.contains(station.archetype) else {
                return reject(player, .notBuildable)
            }
            let upgrade = upgrades[Int(upgradeID)]
            let queued = queue.items.filter { $0 == .upgrade(upgradeID) }.count
            guard upgradeLevel(structure, upgradeID) + queued < upgrade.maxLevel else { return reject(player, .maxLevel) }
            guard queue.items.count < ProductionQueue.maxItems else { return reject(player, .queueFull) }
            if let missing = firstMissingTech(player: player, upgrade.requiresTechs) { return reject(player, .missingTech(missing)) }
            if let e = epochBlocker(player, upgrade.minEpoch) { return reject(player, e) }
            if let reason = costBlocker(player: player, cost: upgrade.cost, requires: upgrade.requires) {
                return reject(player, reason)
            }
            pay(player, cost: upgrade.cost)
            queue.append(.upgrade(upgradeID))
            productionQueues[structure] = queue

        case let .advance(structure):
            guard var queue = productionQueues[structure] else { return reject(player, .notBuildable) }
            guard queue.items.count < ProductionQueue.maxItems else { return reject(player, .queueFull) }
            if let reason = advanceBlocker(player: player, station: structure) { return reject(player, reason) }
            let rule = nextEpochRule(player)!
            pay(player, cost: rule.cost)
            // The advance goes to the front: the station builds nothing else until it's done.
            queue.prepend(.advance(epoch(of: player) + 1))
            productionQueues[structure] = queue

        case let .research(structure, tech):
            guard var queue = productionQueues[structure] else { return reject(player, .notBuildable) }
            guard queue.items.count < ProductionQueue.maxItems else { return reject(player, .queueFull) }
            if let reason = researchBlocker(player: player, station: structure, tech: tech) { return reject(player, reason) }
            pay(player, cost: techs[Int(tech)].cost)
            queue.append(.research(tech))
            productionQueues[structure] = queue

        case let .setRally(ids, point):
            for id in owned(ids) {
                productionQueues.withValue(id) { $0.rally = point }
            }

        case let .sacrifice(structure):
            startSacrifice(player: player, station: structure)

        case let .cancelSacrifice(structure):
            cancelSacrifice(player: player, station: structure)

        case let .cancelProduction(structure, index):
            cancelQueueItem(player: player, structure: structure, index: index)
        }
    }

    /// Removes a queue entry and refunds it.
    mutating func cancelQueueItem(player: PlayerID, structure: EntityID, index: Int) {
        guard units[structure]?.owner == player, var queue = productionQueues[structure],
              queue.items.indices.contains(index) else { return }
        let paid = queue.paidStockpile(at: index)
        switch queue.remove(at: index) {
        case let .unit(a):
            // Pre-receipt saves retain their original behavior and use today's effective price.
            refund(player, cost: paid ?? effectiveCost(player: player, archetype: a))
        case let .upgrade(u): refund(player, cost: upgrades[Int(u)].cost)
        case let .research(t): refund(player, cost: techs[Int(t)].cost)
        case let .advance(e):
            let i = e - 2
            if epochRules[Int(player)].indices.contains(i) { refund(player, cost: epochRules[Int(player)][i].cost) }
        }
        productionQueues[structure] = queue
    }

    mutating func reject(_ player: PlayerID, _ reason: RejectReason) {
        events.append(.commandRejected(player: player, reason: reason))
    }

    /// Keeps the group's relative layout but compresses it so stragglers don't spread forever.
    func formationTargets(for ids: [EntityID], around target: SIMD2<Float>) -> [SIMD2<Float>] {
        let positions = ids.map { transforms[$0]!.position }
        guard positions.count > 1 else { return [target] }
        let centroid = positions.reduce(SIMD2<Float>.zero, +) / Float(positions.count)
        let spacing = ids.map { archetypes[Int(units[$0]!.archetype)].radius }.max()! * 2.5
        let maxSpread = spacing * Float(positions.count).squareRoot()
        let farthest = positions.map { SimMath.length($0 - centroid) }.max()!
        let scale = farthest > maxSpread ? maxSpread / farthest : 1
        return positions.map { target + ($0 - centroid) * scale }
    }

    mutating func rebuildGrid() {
        var entries: [SpatialGrid.Entry] = []
        entries.reserveCapacity(units.count)
        for d in 0..<units.count {
            let id = units.entities[d]
            let u = units.values[d]
            guard let t = transforms[id] else { continue }
            let a = archetypes[Int(u.archetype)]
            entries.append(.init(id: id, position: t.position, radius: a.radius, owner: u.owner,
                                 immobile: a.isStructure))
        }
        grid.rebuild(entries)
    }

    // MARK: Determinism

    /// FNV-1a over all gameplay-relevant state. Identical runs must produce identical hashes.
    public func stateHash() -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ v: UInt64) {
            var x = v
            for _ in 0..<8 {
                h ^= x & 0xFF
                h &*= 0x0000_0100_0000_01B3
                x >>= 8
            }
        }
        func mix(_ id: EntityID?) {
            mix(id.map { UInt64($0.index) | UInt64($0.generation) << 32 } ?? .max)
        }
        func mix(_ a: Float, _ b: Float) { mix(UInt64(a.bitPattern) | UInt64(b.bitPattern) << 32) }

        mix(tick)
        if let eclipse {
            mix(eclipse.startTick)
            mix(eclipse.durationTicks)
            mix(eclipse.starRadiusDegrees, eclipse.moonRadiusDegrees)
        }
        if let terrain {
            mix(UInt64(terrain.count))
            for obstacle in terrain {
                mix(obstacle.position.x, obstacle.position.y)
                mix(obstacle.radius, 0)
            }
        }
        for d in 0..<units.count {
            let id = units.entities[d]
            let u = units.values[d]
            mix(id)
            mix(UInt64(u.owner) | UInt64(UInt32(bitPattern: u.archetype)) << 8)
            mix(u.hull, u.shields)
            mix(u.lastDamagedTick)
            mix(u.autoTarget)
            mix(u.subsystems.x, u.subsystems.y)
            mix(u.subsystems.z, u.subsystems.w)
            mix(u.energy, u.status.cloakRemaining)
            if let screen = u.status.deflector {
                mix(screen.side, screen.remaining)
                mix(screen.charge, screen.capacity)
                mix(screen.halfLength, screen.offset)
                mix(screen.duration, 0)
            }
            mix(u.adaptation.x, u.adaptation.y)
            mix(u.adaptation.z, u.crew)
            mix(u.securedUntil)
            mix(u.firedTick)
            if let retry = u.wormholeRetryAfter { mix(retry) }
            mix(u.signatureBoostUntil)
            mix(u.signatureBoost, veiled.contains(id) ? 1 : 0)
            for p in contacts.indices { mix(UInt64(contacts[p][id]?.rawValue ?? 0)) }
            if let h = hulks[id] { mix(h.remaining, Float(h.formerOwner)) }
            if let o = boardOrders[id] { mix(o.target) }
            if let b = boardings[id] { mix(b.crew, b.strength); mix(b.elapsed, Float(b.owner)) }
            if let c = charges[id] { mix(c.target); mix(c.remaining, c.speed); mix(c.impact, c.boards) }
            if let o = devourOrders[id] { mix(o.target); mix(o.working ? 1 : 0) }
            mix(u.status.disabled.x + u.status.disabled.y * 3 + u.status.disabled.z * 7 + u.status.disabled.w * 11,
                u.status.tractorRemaining)
            mix(u.status.tractoredBy)
            for m in u.status.modifiers { mix(m.factor, m.remaining) }
            if let o = abilityOrders[id] { mix(UInt64(o.slot)) }
            for c in abilityCooldowns[id]?.remaining ?? [] { mix(c, 0) }
            if let t = transforms[id] {
                mix(t.position.x, t.position.y)
                mix(t.heading, 0)
            }
            if let m = motions[id] {
                mix(m.speed, 0)
                if let pass = m.trafficPass { mix(pass.side, 0); mix(pass.until) }
            }
            if let o = moveOrders[id] {
                mix(o.target.x, o.target.y)
                for w in o.via { mix(w.x, w.y) }
                mix(o.speedCap ?? -1, o.facing ?? -9)
                mix(o.arrived ? 1 : 0)
            }
            if let o = attackOrders[id] {
                mix(o.target)
                mix(UInt64(o.subsystem?.rawValue ?? 9) | (o.auto ? 16 : 0))
                if let approach = o.approach { mix(approach.x, approach.y) }
            }
            mix(UInt64(u.formation.rawValue) | UInt64(u.engagement.map { $0.rawValue + 1 } ?? 0) << 8)
            for m in armaments[id]?.mounts ?? [] { mix(Float(m.weapon), m.cooldown) }
        }
        for ping in pings { mix(ping.center.x, ping.center.y); mix(ping.radius, ping.remaining); mix(UInt64(ping.owner)) }
        for decoy in decoys {
            mix(UInt64(decoy.id) | UInt64(decoy.owner) << 32)
            mix(decoy.position.x, decoy.position.y)
            mix(decoy.remaining, decoy.signature)
        }
        for list in decoyContacts { mix(UInt64(list.count)); for c in list { mix(UInt64(c)) } }
        for d in 0..<miners.count {
            let m = miners.values[d]
            mix(miners.entities[d])
            mix(UInt64(m.phase.rawValue))
            mix(m.deposit)
            mix(m.refinery)
            mix(m.cargo, m.timer)
            mix(UInt64(UInt32(bitPattern: m.wants ?? -1)) | UInt64(UInt32(bitPattern: m.cargoResource ?? -1)) << 32)
        }
        for d in 0..<constructions.count {
            mix(constructions.entities[d])
            mix(constructions.values[d].progress, 0)
        }
        for d in 0..<buildOrders.count {
            mix(buildOrders.entities[d])
            mix(buildOrders.values[d].site)
        }
        for d in 0..<productionQueues.count {
            let q = productionQueues.values[d]
            mix(productionQueues.entities[d])
            for (index, entry) in zip(q.items, q.progress).enumerated() {
                let (item, progress) = entry
                switch item {
                case let .unit(a): mix(UInt64(UInt32(bitPattern: a)))
                case let .upgrade(u): mix(UInt64(UInt32(bitPattern: u)) | 1 << 40)
                case let .research(t): mix(UInt64(UInt32(bitPattern: t)) | 1 << 41)
                case let .advance(e): mix(UInt64(e) | 1 << 42)
                }
                mix(progress, 0)
                if let paid = q.paidStockpile(at: index) {
                    mix(1 << 43 | UInt64(paid.count))
                    for line in paid {
                        mix(UInt64(line.resource))
                        mix(line.amount, 0)
                    }
                }
            }
            if let r = q.rally { mix(r.x, r.y) }
        }
        for d in 0..<stationUpgrades.count {
            mix(stationUpgrades.entities[d])
            for (u, level) in stationUpgrades.values[d].levels.sorted(by: { $0.key < $1.key }) {
                mix(UInt64(UInt32(bitPattern: u)) | UInt64(level) << 32)
            }
        }
        for d in 0..<deposits.count {
            mix(deposits.entities[d])
            mix(deposits.values[d].remaining, deposits.values[d].richness)
        }
        for d in 0..<salvage.count {
            mix(salvage.entities[d])
            mix(salvage.values[d].remaining, 0)
            mix(salvage.values[d].eaten, 0)
            for r in salvage.values[d].reward { mix(r.amount, Float(r.resource)) }
        }
        for s in strikes { mix(s.due); mix(s.point.x, s.point.y) }
        for d in 0..<transitOrders.count { mix(transitOrders.entities[d]); mix(UInt64(transitOrders.values[d].wormhole)) }
        for d in 0..<channels.count { mix(channels.entities[d]); mix(channels.values[d].target); mix(channels.values[d].remaining, 0) }
        for d in 0..<broods.count { mix(broods.entities[d]); mix(broods.values[d].progress, Float(broods.values[d].bred.count)) }
        for d in 0..<sacrifices.count { mix(sacrifices.entities[d]); mix(sacrifices.values[d].remaining, sacrifices.values[d].total) }
        for d in 0..<transits.count {
            let transit = transits.values[d]
            mix(transits.entities[d]); mix(UInt64(transit.exit)); mix(transit.due)
            if let entrance = transit.entrance { mix(UInt64(entrance)) }
            if let entry = transit.entry { mix(entry.position.x, entry.position.y); mix(entry.heading, entry.altitude) }
            if let blocked = transit.blockedSince { mix(blocked) }
        }
        for (exit, ready) in (wormholeExitCooldowns ?? [:]).sorted(by: { $0.key < $1.key }) {
            mix(UInt64(exit)); mix(ready)
        }
        for d in 0..<hangars.count {
            mix(hangars.entities[d])
            mix(UInt64(hangars.values[d].docked) | UInt64(hangars.values[d].launched.count) << 16)
            mix(hangars.values[d].rebuild, 0)
        }
        for d in 0..<ferries.count {
            let f = ferries.values[d]
            mix(ferries.entities[d])
            mix(f.cargo, Float(f.phase.rawValue))
            mix(f.target)
            mix(f.ordered)
        }
        for l in logistics {
            mix(UInt64(l.trophyStacks) | UInt64(l.trophiesTaken) << 16 | UInt64(l.craftsGrown) << 40)
            mix(l.trophyDamage, l.trophyBounty)
            mix(l.crewFerried, 0)
        }
        for d in 0..<crafts.count {
            mix(crafts.entities[d])
            mix(crafts.values[d].carrier)
            mix(crafts.values[d].orphanTime ?? -1, 0)
        }
        for d in 0..<stances.count {
            mix(stances.entities[d])
            switch stances.values[d] {
            case let .attackMove(p): mix(1); mix(p.x, p.y)
            case let .patrol(a, b, toB): mix(toB ? 3 : 2); mix(a.x, a.y); mix(b.x, b.y)
            case let .guarding(t): mix(4); mix(t)
            }
        }
        for d in 0..<scanOrders.count {
            mix(scanOrders.entities[d])
            mix(scanOrders.values[d].target)
            mix(scanOrders.values[d].progress, 0)
        }
        for p in players {
            for v in p.stock { mix(v, 0) }
            for t in p.techs { mix(UInt64(t.rawValue)) }
            for seen in p.discovered { mix(seen ? 1 : 0) }
            for built in p.uniqueBuilt { mix(built ? 1 : 0) }
            mix(UInt64(p.epoch))
            mix(UInt64(p.standingModifiers.count))
            for m in p.standingModifiers { mix(UInt64(m.stat.rawValue)); mix(UInt64(m.value.bitPattern)) }
        }
        for e in eliminated { mix(e ? 1 : 0) }
        for t in teams { mix(UInt64(t)) }
        mix(diplomacyEnabled ? 1 : 0)
        for t in boardingTechs { mix(UInt64(UInt32(bitPattern: t ?? -1))) }
        for r in relations {
            mix(r.ceasefireUntil); mix(r.visionUntil)
            mix((r.allied ? 1 : 0) | UInt64(r.leftBy ?? 255) << 8); mix(r.allianceEndsAt ?? 0)
        }
        for o in offers { mix(UInt64(o.id)); mix(UInt64(o.from) | UInt64(o.to) << 8); mix(o.expiresAt); mix(UInt64(o.terms.count)) }
        for p in projectiles {
            mix(UInt64(p.id))
            mix(p.target)
            mix(p.position.x, p.position.y)
            mix(p.velocity.x, p.velocity.y)
            mix(p.timeToLive, 0)
        }
        return h
    }
}

// MARK: - Render-facing view

/// Everything the renderer/UI needs about one unit for one frame. Pure data, no references.
public struct UnitView: Sendable {
    public var id: EntityID
    public var position: SIMD2<Float>
    public var previousPosition: SIMD2<Float>
    public var heading: Float
    public var previousHeading: Float
    public var altitude: Float
    public var owner: PlayerID
    public var archetype: ArchetypeID
    public var visualID: Int32
    public var radius: Float
    public var hull: Float
    public var maxHull: Float
    public var shields: Float
    public var maxShields: Float
    public var hasMoveOrder: Bool
    public var moveTarget: SIMD2<Float>
    public var attackTarget: EntityID?
    public var isStructure: Bool
    /// 0...1 while a construction site, nil when complete.
    public var constructionProgress: Float?
    /// Miners: current cargo and the deposit being worked (only while actually mining).
    public var cargo: Float
    public var cargoCapacity: Float
    public var miningDeposit: EntityID?
    /// Constructors: the site being worked on (only while in range and adding progress).
    public var buildingSite: EntityID?
    public var queue: [QueueItem]
    public var queueProgress: Float
    public var rally: SIMD2<Float>?
    public var energy: Float
    public var maxEnergy: Float
    /// Health 0...1 per subsystem, and whether each is offline (damaged out or disabled).
    public var subsystems: SIMD4<Float>
    public var offline: [Bool]
    public var cloaked: Bool
    public var tractoredBy: EntityID?
    public var abilities: [AbilityID]
    /// Seconds until each ability slot is ready.
    public var cooldowns: [Float]
    public var attackSubsystem: Subsystem?
    public var abilityOrder: AbilityOrder?
    /// Tick of the last hit taken (0 = never).
    public var lastDamagedTick: UInt64
    /// Progress of every queue item now being worked on (the first `buildSlots` items).
    public var slotProgress: [Float]
    public var buildSlots: Int
    public var upgradeLevels: [UpgradeID: Int]
    public var formation: Formation = .keepShape
    public var engagement: Engagement = .close
    public var crew: Float = 0
    public var maxCrew: Float = 0
    /// Crewless: nobody's until claimed.
    public var hulk = false
    /// A boarding party is fighting aboard (whose).
    public var boardedBy: PlayerID?
    public var canBoard = false
}

public struct DepositView: Sendable {
    public var id: EntityID
    public var resource: ResourceID
    public var position: SIMD2<Float>
    public var radius: Float
    public var remaining: Float
    public var initial: Float
    public var richness: Float = 1
}

extension Simulation {
    public func unitViews() -> [UnitView] {
        var out: [UnitView] = []
        out.reserveCapacity(units.count)
        for d in 0..<units.count where transforms.has(units.entities[d]) { // not those inside a wormhole
            let id = units.entities[d]
            out.append(view(id, units.values[d]))
        }
        return out
    }

    public func unitView(_ id: EntityID) -> UnitView? {
        guard transforms.has(id) else { return nil }
        return units[id].map { view(id, $0) }
    }

    private func view(_ id: EntityID, _ u: Unit) -> UnitView {
        let t = transforms[id]!
        let p = previousTransforms[id] ?? t
        let a = archetypes[Int(u.archetype)]
        let order = moveOrders[id]
        let miner = miners[id]
        let queue = productionQueues[id]
        let build = buildOrders[id]
        return UnitView(
            id: id, position: t.position, previousPosition: p.position,
            heading: t.heading, previousHeading: p.heading, altitude: t.altitude,
            owner: u.owner, archetype: u.archetype, visualID: a.visualID, radius: a.radius,
            hull: u.hull, maxHull: maxHull(id, u), shields: u.shields, maxShields: maxShields(id, u),
            hasMoveOrder: order != nil, moveTarget: order?.target ?? t.position,
            attackTarget: attackOrders[id]?.target,
            isStructure: a.isStructure,
            constructionProgress: constructions[id]?.progress,
            cargo: miner?.cargo ?? 0, cargoCapacity: a.mining.map { miningCapacity($0, for: u) } ?? 0,
            miningDeposit: miner?.phase == .mining ? miner?.deposit : nil,
            buildingSite: build?.working == true ? build?.site : nil,
            queue: queue?.items ?? [], queueProgress: queue?.progress.first ?? 0, rally: queue?.rally,
            energy: u.energy, maxEnergy: a.maxEnergy, subsystems: u.subsystems,
            offline: Subsystem.allCases.map { isOffline(u, $0) },
            cloaked: u.status.isCloaked, tractoredBy: u.status.tractoredBy,
            abilities: a.abilities, cooldowns: abilityCooldowns[id]?.remaining ?? [],
            attackSubsystem: attackOrders[id]?.subsystem, abilityOrder: abilityOrders[id],
            lastDamagedTick: u.lastDamagedTick,
            slotProgress: Array((queue?.progress ?? []).prefix(buildSlots(id))), buildSlots: buildSlots(id),
            upgradeLevels: stationUpgrades[id]?.levels ?? [:], formation: u.formation,
            engagement: u.engagement ?? a.defaultEngagement, crew: u.crew, maxCrew: a.crew, hulk: hulks.has(id),
            boardedBy: boardings[id]?.owner, canBoard: a.boarding != nil)
    }

    public func depositViews() -> [DepositView] {
        (0..<deposits.count).map { d in
            let dep = deposits.values[d]
            return DepositView(id: deposits.entities[d], resource: dep.resource, position: dep.position,
                               radius: dep.radius, remaining: dep.remaining, initial: dep.initial, richness: dep.richness)
        }
    }
}
