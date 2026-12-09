public typealias ArchetypeID = Int32
public typealias WeaponID = Int32
public typealias PlayerID = UInt8
public typealias ResourceID = Int32
public typealias AbilityID = Int32
public typealias UpgradeID = Int32

// MARK: Station upgrades

/// What one level of an upgrade does. Levels compound (two levels of ×1.25 = ×1.5625).
public struct UpgradeEffects: Sendable, Codable, Equatable {
    public var hullMultiplier: Float
    public var shieldMultiplier: Float
    public var shieldRegenMultiplier: Float
    public var sensorMultiplier: Float
    /// Weapon mounts added per level (hardpoints).
    public var addWeapons: [WeaponID]
    /// Extra queue items worked on at once, per level.
    public var buildSlots: Int

    public init(hullMultiplier: Float = 1, shieldMultiplier: Float = 1, shieldRegenMultiplier: Float = 1,
                sensorMultiplier: Float = 1, addWeapons: [WeaponID] = [], buildSlots: Int = 0) {
        self.hullMultiplier = hullMultiplier
        self.shieldMultiplier = shieldMultiplier
        self.shieldRegenMultiplier = shieldRegenMultiplier
        self.sensorMultiplier = sensorMultiplier
        self.addWeapons = addWeapons
        self.buildSlots = buildSlots
    }
}

public struct UpgradeArchetype: Sendable, Codable, Equatable {
    /// Station archetypes this upgrade can be installed on.
    public var appliesTo: [ArchetypeID]
    public var cost: [ResourceAmount]
    public var buildTime: Float
    public var maxLevel: Int
    /// Completed structures the owner needs first.
    public var requires: [ArchetypeID]
    /// Research needed first (each inner list: any one of).
    public var requiresTechs: [[TechID]]
    public var minEpoch: Int = 1
    public var effects: UpgradeEffects

    public init(appliesTo: [ArchetypeID], cost: [ResourceAmount] = [], buildTime: Float = 20, maxLevel: Int = 1,
                requires: [ArchetypeID] = [], requiresTechs: [[TechID]] = [], effects: UpgradeEffects) {
        self.requiresTechs = requiresTechs
        self.appliesTo = appliesTo
        self.cost = cost
        self.buildTime = buildTime
        self.maxLevel = maxLevel
        self.requires = requires
        self.effects = effects
    }
}

/// Installed upgrades on one station, with their combined effect cached.
public struct StationUpgrades: Sendable, Codable, Equatable {
    public var levels: [UpgradeID: Int] = [:]
    public var hullMultiplier: Float = 1
    public var shieldMultiplier: Float = 1
    public var shieldRegenMultiplier: Float = 1
    public var sensorMultiplier: Float = 1
    public var extraBuildSlots = 0
}

/// One entry in a station's queue: a unit to produce or an upgrade to install.
public enum QueueItem: Sendable, Codable, Equatable, Hashable {
    case unit(ArchetypeID)
    case upgrade(UpgradeID)
    case research(TechID)
    /// Advancing the owner to this epoch.
    case advance(Int)

    public var unit: ArchetypeID? { if case let .unit(a) = self { return a } else { return nil } }
    public var upgrade: UpgradeID? { if case let .upgrade(u) = self { return u } else { return nil } }
    public var research: TechID? { if case let .research(t) = self { return t } else { return nil } }
    public var advance: Int? { if case let .advance(e) = self { return e } else { return nil } }
}

// MARK: Subsystems, stats and abilities

/// Ship systems that take damage separately from the hull.
public enum Subsystem: Int, CaseIterable, Sendable, Codable, Equatable {
    case engines = 0, weapons, shields, sensors
}

/// Stats that timed modifiers can scale.
public enum ModifiableStat: UInt8, Sendable, Codable, Equatable {
    case speed, damage, fireRate, weaponRange, shieldRegen
    /// Scales damage the unit takes (0.7 = 30% less).
    case damageTaken
    case sensorRange
}

/// Which units an area effect touches, relative to the caster.
public enum TargetFilter: UInt8, Sendable, Codable, Equatable { case enemies, friends, all }

/// Engine primitives that abilities are composed from (content picks and combines them).
public indirect enum Effect: Sendable, Codable, Equatable {
    case damage(amount: Float, shieldMultiplier: Float, hullMultiplier: Float)
    case modifyStat(ModifiableStat, factor: Float, duration: Float)
    case disableSubsystem(Subsystem, duration: Float)
    /// Moves shield points from the caster to the target.
    case transferShields(amount: Float)
    /// Holds the target and drags it toward the caster at `pull` units/second.
    case tractor(duration: Float, pull: Float)
    /// Hidden from and untargetable by enemies; firing ends it.
    case cloak(duration: Float)
    case deflector(duration: Float, capacity: Float, halfLength: Float, offset: Float)
    case area(radius: Float, affects: TargetFilter, effects: [Effect])
    /// Restores hull, up to the target's max.
    case repair(amount: Float)
    /// Marks the target point now and applies `effects` there after `seconds` (superweapons).
    case delayed(seconds: Float, radius: Float, effects: [Effect])
    /// A carrier rebuilds every missing craft at once.
    case refillHangar
    /// Start channelling a takeover of a crippled enemy ship (under `threshold` of max hull) for `seconds`.
    case assimilate(threshold: Float, seconds: Float)
    /// Active sensor sweep from the caster: identifies everything within `radius` for `duration`; the caster's
    /// signature flares × `bloom` for a while.
    case ping(radius: Float, duration: Float, bloom: Float)
    /// A ghost fleet of `count` blips at the target point, heading for the nearest enemy structure.
    case decoys(count: Int, duration: Float, speed: Float, signature: Float)
    /// The caster sprints at the target (speed × `speed`, for up to `duration` seconds). On contact it deals
    /// `impact` × the caster's mass (radius² / 100) to the target, takes `selfDamage` of that itself (scaled by how
    /// much heavier the target is), and knocks out the target's engines for `stun` seconds. `boards` > 0 sends that
    /// share of the caster's crew aboard at once (crewed targets only; shields don't stop it).
    case charge(speed: Float, duration: Float, impact: Float, selfDamage: Float, stun: Float, boards: Float)
    /// Instantly restores up to `amount` shield points to the target (capped at its max).
    case restoreShields(amount: Float)
}

public enum AbilityTargetKind: UInt8, Sendable, Codable, Equatable {
    case caster, enemy, friend, point
}

public struct AbilityArchetype: Sendable, Codable, Equatable {
    public var target: AbilityTargetKind
    public var range: Float
    public var energy: Float
    public var cooldown: Float
    public var effects: [Effect]
    /// Research needed before it can be used (each inner list: any one of).
    public var requiresTechs: [[TechID]]
    /// The target (unit or point) must be in the caster's owner's sight.
    public var needsVision: Bool

    public init(target: AbilityTargetKind, range: Float = 0, energy: Float = 0, cooldown: Float = 0, effects: [Effect],
                requiresTechs: [[TechID]] = [], needsVision: Bool = false) {
        self.needsVision = needsVision
        self.requiresTechs = requiresTechs
        self.target = target
        self.range = range
        self.energy = energy
        self.cooldown = cooldown
        self.effects = effects
    }
}

public enum AbilityTarget: Sendable, Codable, Equatable {
    case none
    case unit(EntityID)
    case point(SIMD2<Float>)
}

public struct StatModifier: Sendable, Codable, Equatable {
    public var stat: ModifiableStat
    public var factor: Float
    public var remaining: Float
}

/// Timed effects currently on a unit.
public struct StatusEffects: Sendable, Codable, Equatable {
    public var modifiers: [StatModifier] = []
    /// Seconds each subsystem stays forced offline (index = Subsystem.rawValue).
    public var disabled = SIMD4<Float>(repeating: 0)
    public var tractoredBy: EntityID?
    public var tractorRemaining: Float = 0
    public var tractorPull: Float = 0
    public var cloakRemaining: Float = 0
    public var deflector: DeflectorScreen?

    public var isCloaked: Bool { cloakRemaining > 0 }
}

/// How the sim treats a resource. The sim knows nothing about specific resources (that is
/// content); it only knows these behaviours.
public enum ResourceKind: Sendable, Codable, Equatable {
    /// Accumulates and is spent (mined ore, generated crew).
    case stockpile
    /// A cap: live units and queued builds count against capacity supplied by structures.
    case supply
}

public struct ResourceAmount: Sendable, Codable, Equatable {
    public var resource: ResourceID
    public var amount: Float

    public init(_ resource: ResourceID, _ amount: Float) {
        self.resource = resource
        self.amount = amount
    }
}

/// Lets a unit harvest deposits and haul the cargo to a refinery.
public struct MiningSpec: Sendable, Codable, Equatable {
    /// What it mines by default.
    public var resource: ResourceID
    public var capacity: Float
    public var rate: Float  // per second while mining
    /// Other resources it can mine, with their own rates per second.
    public var others: [ResourceAmount]

    public init(resource: ResourceID, capacity: Float, rate: Float, others: [ResourceAmount] = []) {
        self.resource = resource
        self.capacity = capacity
        self.rate = rate
        self.others = others
    }

    /// Mining rate for a resource, or nil if this miner can't mine it.
    public func rate(for r: ResourceID) -> Float? {
        r == resource ? rate : others.first { $0.resource == r }?.amount
    }
}

public enum WeaponDelivery: Sendable, Codable, Equatable {
    /// Hits instantly when fired.
    case beam
    /// Spawns a homing projectile that travels to the target.
    case projectile(speed: Float)
}

/// Sim-side weapon type, built by the game layer from a WeaponDef.
public struct WeaponArchetype: Sendable, Codable, Equatable {
    public var delivery: WeaponDelivery
    public var damage: Float
    public var range: Float
    public var cooldown: Float          // seconds
    public var shieldMultiplier: Float
    public var hullMultiplier: Float
    /// Full firing arc in radians, centered on the ship's heading. 2π = all around.
    public var arc: Float
    /// Scales the subsystem damage this weapon's hull hits cause.
    public var subsystemMultiplier: Float
    /// Dead zone (edge distance): can't fire at anything closer (artillery). 0 = none.
    public var minRange: Float = 0
    /// Point defence: shoots down hostile interceptable projectiles first, then small craft and decoys; ships take
    /// `Simulation.pointDefenseShipFactor` of its damage.
    public var pointDefense = false
    /// Its projectiles can be shot down by point defence (torpedoes, slow shells).
    public var interceptable = false
    /// Damage × this against structures (bombards).
    public var structureMultiplier: Float = 1

    public init(delivery: WeaponDelivery, damage: Float, range: Float, cooldown: Float,
                shieldMultiplier: Float = 1, hullMultiplier: Float = 1, arc: Float = SimMath.twoPi,
                subsystemMultiplier: Float = 1, minRange: Float = 0, pointDefense: Bool = false,
                interceptable: Bool = false, structureMultiplier: Float = 1) {
        self.minRange = minRange
        self.pointDefense = pointDefense
        self.interceptable = interceptable
        self.structureMultiplier = structureMultiplier
        self.subsystemMultiplier = subsystemMultiplier
        self.delivery = delivery
        self.damage = damage
        self.range = range
        self.cooldown = cooldown
        self.shieldMultiplier = shieldMultiplier
        self.hullMultiplier = hullMultiplier
        self.arc = arc
    }
}

/// Sim-side description of a unit type. Built by the game layer from content defs;
/// the sim never sees pack data directly.
public struct UnitArchetype: Sendable, Codable, Equatable {
    public var maxSpeed: Float      // world units / second
    public var acceleration: Float  // world units / second^2
    public var turnRate: Float      // radians / second
    public var radius: Float        // collision / selection radius
    public var hull: Float
    public var shields: Float
    public var shieldRegen: Float   // shield points / second, after the regen delay
    public var sensorRange: Float
    public var weapons: [WeaponID]
    /// Opaque handle the renderer uses to pick a mesh/material. Meaningless to the sim.
    public var visualID: Int32

    // Economy
    /// Immobile; placed by constructors and built in place.
    public var isStructure: Bool
    public var buildTime: Float     // seconds
    public var cost: [ResourceAmount]
    /// Miners can unload here.
    public var refinery: Bool
    /// Per-second income while alive and complete.
    public var generates: [ResourceAmount]
    /// Supply capacity provided while alive and complete.
    public var supplies: [ResourceAmount]
    public var mining: MiningSpec?
    /// Structures this unit can construct, or units this structure can produce.
    public var builds: [ArchetypeID]
    /// Completed structures the owner needs before this can be built.
    public var requires: [ArchetypeID]
    /// Research needed before this can be built (each inner list: any one of).
    public var requiresTechs: [[TechID]]
    /// Queue items a station works on at once (before upgrades).
    public var buildSlots: Int
    /// A station that can research techs.
    public var researches: Bool
    /// Build-limit group (e.g. capital ships); the player's cap for it is in `PlayerState.limits`.
    public var limitGroup: Int32?
    /// Can be built once per match per player (named ships).
    public var unique: Bool
    /// The producing station must have this upgrade installed (e.g. a capital drydock).
    public var requiresStationUpgrade: UpgradeID?
    /// Facing of each weapon mount, radians from the bow (parallel to `weapons`; missing = 0).
    public var weaponFacings: [Float]
    public var aura: Aura?
    public var hangar: HangarSpec?
    /// Hive: max resistance adaptive armour builds (0 = none), hull regrown per second out of combat, bred units.
    public var adaptiveMax: Float
    public var hullRegen: Float
    public var breeds: BreedSpec?
    /// Epoch the owner must have reached to build it; and whether this station can host an epoch advance.
    public var minEpoch: Int
    public var advancesEpoch: Bool
    /// The constructor a station sacrifices into (setup: the faction's constructor; nil = can't be sacrificed).
    public var sacrificeInto: ArchetypeID? = nil
    /// How its ships fight unless told otherwise (setup: standoff for capitals and carriers).
    public var defaultEngagement: Engagement = .close
    /// Crew complement (a station's garrison); 0 = no crew: can't be boarded, never a hulk.
    public var crew: Float = 0
    /// Can send boarding parties (or, without `fights`, only claim hulks).
    public var boarding: BoardingSpec?
    /// How well its crew fights boarders, per crew member (setup: half the faction's boarding edge).
    public var crewStrength: Float = 1
    /// Player-wide modifiers while one of these stands complete (headquarters doctrine).
    public var doctrine: [TechModifier]
    /// Counts as having these station upgrades installed (a headquarters builds capitals without a drydock).
    public var providesUpgrades: [UpgradeID]
    /// Scanning/salvage speed (0 = can't scan); anomalies need `scansAnomalies` too.
    public var scanSpeed: Float
    public var scansAnomalies: Bool

    // Systems and specials
    public var abilities: [AbilityID]
    public var maxEnergy: Float
    public var energyRegen: Float     // per second
    /// Subsystem health restored per second (fraction of full) once out of combat.
    public var repairRate: Float
    /// Completed shipyards service stationary ships alongside their hull.
    public var repairDock: Bool? = nil
    /// Signature, detectors, jamming, veils, spore nets (setup: from content, signature by size).
    public var detection = DetectionSpec()
    /// Fighters and drones: what point defence shoots at after projectiles (setup: roles fighter and drone).
    public var smallCraft = false
    /// Logistics (wave 3): carries crew to short-handed ships (Courier); a crew dock that isn't a yard (Habitat);
    /// pays for boarding captures and stacks fleet damage (Trophy Hall).
    public var ferry: FerrySpec? = nil
    public var crewDepot: Bool = false
    public var trophy: TrophySpec? = nil
    /// Eats hulks and wrecks for resources and hull (the Chorus Devourer).
    public var devours: DevourSpec? = nil

    public init(maxSpeed: Float, acceleration: Float, turnRate: Float, radius: Float,
                hull: Float, shields: Float, shieldRegen: Float = 0, sensorRange: Float = 0,
                weapons: [WeaponID] = [], visualID: Int32,
                isStructure: Bool = false, buildTime: Float = 10, cost: [ResourceAmount] = [],
                refinery: Bool = false, generates: [ResourceAmount] = [], supplies: [ResourceAmount] = [],
                mining: MiningSpec? = nil, builds: [ArchetypeID] = [], requires: [ArchetypeID] = [],
                abilities: [AbilityID] = [], maxEnergy: Float = 0, energyRegen: Float = 0, repairRate: Float = 0.03,
                buildSlots: Int = 1, requiresTechs: [[TechID]] = [], researches: Bool = false,
                scanSpeed: Float = 0, scansAnomalies: Bool = false, limitGroup: Int32? = nil, unique: Bool = false,
                requiresStationUpgrade: UpgradeID? = nil, weaponFacings: [Float] = [], aura: Aura? = nil,
                hangar: HangarSpec? = nil, doctrine: [TechModifier] = [], providesUpgrades: [UpgradeID] = [],
                adaptiveMax: Float = 0, hullRegen: Float = 0, breeds: BreedSpec? = nil, minEpoch: Int = 1,
                advancesEpoch: Bool = false) {
        self.minEpoch = minEpoch
        self.advancesEpoch = advancesEpoch
        self.adaptiveMax = adaptiveMax
        self.hullRegen = hullRegen
        self.breeds = breeds
        self.doctrine = doctrine
        self.providesUpgrades = providesUpgrades
        self.limitGroup = limitGroup
        self.unique = unique
        self.requiresStationUpgrade = requiresStationUpgrade
        self.weaponFacings = weaponFacings
        self.aura = aura
        self.hangar = hangar
        self.scanSpeed = scanSpeed
        self.scansAnomalies = scansAnomalies
        self.buildSlots = buildSlots
        self.requiresTechs = requiresTechs
        self.researches = researches
        self.abilities = abilities
        self.maxEnergy = maxEnergy
        self.energyRegen = energyRegen
        self.repairRate = repairRate
        self.maxSpeed = maxSpeed
        self.acceleration = acceleration
        self.turnRate = turnRate
        self.radius = radius
        self.hull = hull
        self.shields = shields
        self.shieldRegen = shieldRegen
        self.sensorRange = sensorRange
        self.weapons = weapons
        self.visualID = visualID
        self.isStructure = isStructure
        self.buildTime = buildTime
        self.cost = cost
        self.refinery = refinery
        self.generates = generates
        self.supplies = supplies
        self.mining = mining
        self.builds = builds
        self.requires = requires
    }
}

/// Position on the play plane plus a visual altitude offset.
public struct Transform: Sendable, Codable, Equatable {
    public var position: SIMD2<Float>
    public var heading: Float   // radians; 0 = +X, counter-clockwise toward +Y
    public var altitude: Float  // purely visual layering; gameplay is 2D

    public init(position: SIMD2<Float>, heading: Float = 0, altitude: Float = 0) {
        self.position = position
        self.heading = heading
        self.altitude = altitude
    }
}

public struct Motion: Sendable, Codable, Equatable {
    public var speed: Float = 0
    var trafficPass: TrafficPass?
}

/// Remember which side we started passing on, including brief gaps between conflicting predictions.
struct TrafficPass: Sendable, Codable, Equatable {
    var side: Float
    var until: UInt64
}

public struct Unit: Sendable, Codable, Equatable {
    public var archetype: ArchetypeID
    public var owner: PlayerID
    public var hull: Float
    public var shields: Float
    /// Tick of the last damage taken; shields regenerate only after a delay.
    public var lastDamagedTick: UInt64 = 0
    /// After a forced return, travel the normal route while the exit clears.
    var wormholeRetryAfter: UInt64?
    /// Target picked by auto-acquisition (attack orders override it).
    public var autoTarget: EntityID?
    /// Subsystem health 0...1 (index = Subsystem.rawValue).
    public var subsystems = SIMD4<Float>(repeating: 1)
    public var lastSubsystemDamageTick: UInt64 = 0
    public var energy: Float = 0
    public var status = StatusEffects()
    /// Adaptive armour: resistance built up per damage kind (beam, projectile, special).
    public var adaptation = SIMD3<Float>(repeating: 0)
    /// The formation group moves use (see Formation).
    public var formation: Formation = .keepShape
    /// How it fights; nil = its class default.
    public var engagement: Engagement?
    /// Crew aboard (archetype `crew` when new; 0 for crewless kinds).
    public var crew: Float = 0
    /// Just captured: its new crew are securing it, and it can't be boarded before this tick.
    public var securedUntil: UInt64 = 0
    /// Tick of its last shot (0 = never): firing flares its signature and breaks a veil.
    public var firedTick: UInt64 = 0
    /// A ping's flare: signature × `signatureBoost` until `signatureBoostUntil`.
    public var signatureBoost: Float = 1
    public var signatureBoostUntil: UInt64 = 0

    public init(archetype: ArchetypeID, owner: PlayerID, hull: Float, shields: Float, crew: Float = 0) {
        self.archetype = archetype
        self.owner = owner
        self.hull = hull
        self.shields = shields
        self.crew = crew
    }
}

public struct MoveOrder: Sendable, Codable, Equatable {
    public var target: SIMD2<Float>
    /// Waypoints flown first, in order (a route round hazards).
    public var via: [SIMD2<Float>] = []
    /// Formation moves: top speed, so the group arrives together.
    public var speedCap: Float?
    /// Formation moves: heading to turn to on arrival.
    public var facing: Float?
    /// At the target, still turning to `facing`.
    public var arrived = false

    public init(target: SIMD2<Float>, via: [SIMD2<Float>] = [], speedCap: Float? = nil, facing: Float? = nil) {
        self.target = target
        self.via = via
        self.speedCap = speedCap
        self.facing = facing
    }
}

public struct AttackOrder: Sendable, Codable, Equatable {
    public var target: EntityID
    /// Aim at one subsystem: more subsystem damage, less hull damage.
    public var subsystem: Subsystem?
    /// Picked up by a standing order (attack-move, patrol, guard) rather than given directly: ships on Hold
    /// don't chase these.
    public var auto = false
    /// A unit vector pointing from the target to this ship's approach lane.
    var approach: SIMD2<Float>?

    public init(target: EntityID, subsystem: Subsystem? = nil, auto: Bool = false) {
        self.target = target
        self.subsystem = subsystem
        self.auto = auto
    }
}

/// Cast ability `slot` of the unit's archetype; the unit closes to range first.
public struct AbilityOrder: Sendable, Codable, Equatable {
    public var slot: Int
    public var target: AbilityTarget
}

public struct AbilityCooldowns: Sendable, Codable, Equatable {
    public var remaining: [Float]
}

public struct WeaponMount: Sendable, Codable, Equatable {
    public var weapon: WeaponID
    public var cooldown: Float  // seconds until ready
    /// Radians from the bow the mount points (broadsides: ±π/2).
    public var facing: Float = 0
}

public struct Armament: Sendable, Codable, Equatable {
    public var mounts: [WeaponMount]
}

public struct Projectile: Sendable, Codable, Equatable {
    public var id: UInt32
    public var owner: PlayerID
    public var shooter: EntityID
    public var target: EntityID
    public var weapon: WeaponID
    public var position: SIMD2<Float>
    public var previousPosition: SIMD2<Float>
    public var velocity: SIMD2<Float>
    public var timeToLive: Float
    public var damageScale: Float = 1
    public var subsystem: Subsystem?
}

// MARK: Economy components

/// A mineable field. Not a unit: it can't be selected, targeted or destroyed.
public struct Deposit: Sendable, Codable, Equatable {
    public var resource: ResourceID
    public var position: SIMD2<Float>
    public var radius: Float
    public var remaining: Float
    public var initial: Float
    /// Mining-rate multiplier (rich fields mine faster).
    public var richness: Float = 1
}

public enum MinerPhase: UInt8, Sendable, Codable, Equatable {
    /// No job. Plain move/attack/stop orders put miners here.
    case idle
    /// Looking for the nearest non-empty deposit.
    case seeking
    case toDeposit, mining, toRefinery, unloading
}

public struct Miner: Sendable, Codable, Equatable {
    public var phase: MinerPhase = .seeking
    public var deposit: EntityID?
    public var refinery: EntityID?
    public var cargo: Float = 0
    public var timer: Float = 0
    /// Resource it looks for when seeking (nil = its default).
    public var wants: ResourceID?
    /// What the cargo is.
    public var cargoResource: ResourceID?
}

/// On a structure that is still being built. Removed when complete.
public struct Construction: Sendable, Codable, Equatable {
    public var progress: Float = 0  // 0...1
}

/// On a constructor: work on this construction site.
public struct BuildOrder: Sendable, Codable, Equatable {
    public var site: EntityID
    /// True while close enough to be adding progress (presentation uses it for VFX).
    public var working: Bool = false
}

public struct ProductionQueue: Sendable, Codable, Equatable {
    public static let maxItems = 5
    public private(set) var items: [QueueItem] = []
    /// Progress 0...1 per item (parallel to `items`); the first `buildSlots` items advance at once.
    public var progress: [Float] = []
    public var rally: SIMD2<Float>?
    /// Parallel to `items` when present. Old saves have no receipts; an empty receipt is a free purchase.
    private var paidShipCosts: [[ResourceAmount]?]?

    public mutating func append(_ item: QueueItem, paidStockpile: [ResourceAmount]? = nil) {
        if paidShipCosts == nil, paidStockpile != nil {
            paidShipCosts = Array(repeating: nil, count: items.count)
        }
        paidShipCosts?.append(paidStockpile)
        items.append(item)
        progress.append(0)
    }

    mutating func prepend(_ item: QueueItem) {
        items.insert(item, at: 0)
        progress.insert(0, at: 0)
        paidShipCosts?.insert(nil, at: 0)
    }

    func paidStockpile(at index: Int) -> [ResourceAmount]? {
        guard let paidShipCosts, paidShipCosts.indices.contains(index) else { return nil }
        return paidShipCosts[index]
    }

    @discardableResult
    public mutating func remove(at index: Int) -> QueueItem {
        progress.remove(at: index)
        paidShipCosts?.remove(at: index)
        if paidShipCosts?.allSatisfy({ $0 == nil }) == true { paidShipCosts = nil }
        return items.remove(at: index)
    }
}

public struct PlayerState: Sendable, Codable, Equatable {
    /// Stockpile per resource (supply resources are computed, not stored).
    public var stock: [Float]
    /// Per tech (index = TechID).
    public var techs: [TechStatus]
    /// What the researched techs add up to.
    public var modifiers: PlayerModifiers
    /// Enemy archetypes seen at least once (index = ArchetypeID).
    public var discovered: [Bool]
    /// Unique archetypes already built this match (index = ArchetypeID).
    public var uniqueBuilt: [Bool]
    /// Current epoch, from 1.
    public var epoch: Int = 1
    /// Modifiers held all game (a faction variant).
    public var standingModifiers: [TechModifier] = []
    /// Cap per limit group.
    public var limits: [Int32: Int] = [:]
}

/// Why a command did nothing.
public enum RejectReason: Sendable, Codable, Equatable {
    case insufficient(ResourceID)
    case supplyCapped(ResourceID)
    case missingRequirement(ArchetypeID)
    case invalidPlacement
    case queueFull
    case notBuildable
    case maxLevel
    /// The other side of an exclusive research choice was taken.
    case lockedOut
    case missingTech(TechID)
    /// The limit group (e.g. capital ships) is at its cap.
    case limitReached
    /// A once-per-match ship was already built (or is queued or alive).
    case alreadyBuilt
    /// The producing station lacks an upgrade the unit needs.
    case missingUpgrade(UpgradeID)
    /// The target isn't in sight.
    case notVisible
    case assimilation(AssimilationBlocker)
    /// Needs this epoch first.
    case needsEpoch(Int)
    /// The advance's station prerequisites aren't met yet.
    case epochRequirements
}

/// Things that happened during a tick, for presentation (VFX, audio, UI). Output only:
/// never fed back into the sim and not part of the state hash.
public enum SimEvent: Sendable, Codable, Equatable {
    case beamFired(shooter: EntityID, target: EntityID, weapon: WeaponID)
    case projectileLaunched(id: UInt32, shooter: EntityID, weapon: WeaponID)
    /// `at` is the impact point on the target's hull/shield; `shieldsAbsorbed` true if shields took it.
    case hit(target: EntityID, weapon: WeaponID, at: SIMD2<Float>, shieldsAbsorbed: Bool)
    case deflectorHit(unit: EntityID, weapon: WeaponID, at: SIMD2<Float>, along: Float, beamSource: EntityID?)
    case projectileExpired(id: UInt32)
    case destroyed(id: EntityID, archetype: ArchetypeID, owner: PlayerID, at: SIMD2<Float>, flight: ShipDeath? = nil)
    case delivered(miner: EntityID, refinery: EntityID, resource: ResourceID, amount: Float)
    case depositDepleted(id: EntityID)
    case constructionStarted(site: EntityID, owner: PlayerID)
    case constructionCompleted(id: EntityID, owner: PlayerID)
    case unitProduced(id: EntityID, by: EntityID, owner: PlayerID)
    case upgradeInstalled(station: EntityID, upgrade: UpgradeID, level: Int)
    case commandRejected(player: PlayerID, reason: RejectReason)
    /// Additional context for the commandRejected event immediately preceding it.
    case productionRejected(player: PlayerID, station: EntityID, unit: ArchetypeID)
    /// The player lost their last station and constructor.
    case playerEliminated(player: PlayerID)
    case abilityUsed(caster: EntityID, ability: AbilityID, target: AbilityTarget)
    case subsystemOffline(unit: EntityID, subsystem: Subsystem)
    case enginesRestored(unit: EntityID)
    case dockServiced(ship: EntityID, yard: EntityID, hullRestored: Float)
    case fieldRepair(source: EntityID, target: EntityID)
    case decloaked(unit: EntityID)
    /// A decoy was identified for what it is and vanished.
    case decoyExposed(owner: PlayerID, at: SIMD2<Float>)
    case researchCompleted(player: PlayerID, tech: TechID)
    case scanned(scanner: EntityID, salvage: EntityID, kind: Salvage.Kind, owner: PlayerID)
    /// First sighting of an enemy unit type.
    case discovered(player: PlayerID, archetype: ArchetypeID)
    /// A delayed strike is coming: both sides see the marker.
    case strikeIncoming(owner: PlayerID, at: SIMD2<Float>, radius: Float, seconds: Float)
    case strikeLanded(owner: PlayerID, at: SIMD2<Float>, radius: Float)
    case enteredWormhole(unit: EntityID, wormhole: Int)
    case assimilated(unit: EntityID, by: PlayerID, from: PlayerID)
    case assimilationInterrupted(player: PlayerID, reason: AssimilationBlocker)
    case epochAdvanced(player: PlayerID, epoch: Int)
    case epochCommissioned(station: EntityID, player: PlayerID, epoch: Int)
    /// A station took itself apart into a constructor.
    case sacrificed(station: EntityID, archetype: ArchetypeID, constructor: EntityID, owner: PlayerID, at: SIMD2<Float>)
    // Diplomacy
    case dealOffered(DealOffer)
    case dealAnswered(DealOffer, accepted: Bool, reason: String?)
    case dealExpired(DealOffer)
    /// A deal that couldn't be offered (why).
    case dealRefused(from: PlayerID, to: PlayerID, reason: String)
    case giftSent(from: PlayerID, to: PlayerID, amounts: [ResourceAmount])
    case ceasefireEnded(PlayerID, PlayerID)
    case allianceEnding(by: PlayerID, with: PlayerID)
    case allianceEnded(PlayerID, PlayerID)
    // Boarding
    case boardingStarted(unit: EntityID, by: PlayerID)
    case boardingRepelled(unit: EntityID, by: PlayerID)
    case captured(unit: EntityID, by: PlayerID, from: PlayerID)
    case becameHulk(unit: EntityID, owner: PlayerID)
    case exitedWormhole(unit: EntityID, wormhole: Int)
    /// Point defence shot a projectile down at `at`.
    case projectileIntercepted(id: UInt32, by: EntityID, at: SIMD2<Float>)
    /// A charge hit home (`boarded`: a boarding party went across with it).
    case rammed(unit: EntityID, target: EntityID, damage: Float, boarded: Bool)
    /// A devourer finished off a hulk or a wreck.
    case devoured(unit: EntityID, owner: PlayerID, at: SIMD2<Float>, hulk: Bool)
}

/// A delayed strike waiting to land.
public struct PendingStrike: Sendable, Codable, Equatable {
    public var due: UInt64
    public var caster: EntityID
    public var owner: PlayerID
    public var point: SIMD2<Float>
    public var radius: Float
    public var effects: [Effect]
}
