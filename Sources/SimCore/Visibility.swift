/// A region of space with gameplay effects (from a map's nebulae + their type defs).
/// A region of the map with effects on what's inside: nebulae, asteroid belts. A circle, or a capsule (a band
/// `radius` wide on each side of the segment center → end), for belts.
public struct NebulaZone: Sendable, Codable, Equatable {
    public var center: SIMD2<Float>
    public var radius: Float
    /// Capsule end; nil = a circle.
    public var end: SIMD2<Float>?
    /// Fraction of max shields drained per second inside (and no regeneration).
    public var shieldDrain: Float
    public var sensorMultiplier: Float
    public var speedMultiplier: Float
    public var blocksCloak: Bool
    /// No stations can be placed inside (asteroid belts).
    public var noBuild: Bool
    /// Units inside are hidden from enemies unless an enemy unit is within `revealRange` of them (dust).
    public var hidesInside: Bool
    /// Hull damage per second to ships inside (radiation).
    public var hullDamage: Float
    /// Speed and weapon range effects grow toward the centre: full at the centre, none at the edge (gravity).
    public var falloff: Bool
    /// Ships are pulled toward the centre at this speed (gravity).
    public var pull: Float
    public var weaponRangeMultiplier: Float
    public var shieldRegenMultiplier: Float
    /// Chance per second that a ship inside loses a random subsystem for 2 s (plasma storm; seeded RNG).
    public var flickerChance: Float
    /// Sensors can't see through more than `Simulation.sightDepth` of it (belts, nebulae).
    public var blocksSight: Bool = false

    public static let revealRange: Float = 100

    public init(center: SIMD2<Float>, radius: Float, end: SIMD2<Float>? = nil, shieldDrain: Float = 0,
                sensorMultiplier: Float = 1, speedMultiplier: Float = 1, blocksCloak: Bool = false, noBuild: Bool = false,
                hidesInside: Bool = false, hullDamage: Float = 0, falloff: Bool = false, pull: Float = 0,
                weaponRangeMultiplier: Float = 1, shieldRegenMultiplier: Float = 1, flickerChance: Float = 0,
                blocksSight: Bool = false) {
        self.blocksSight = blocksSight
        self.center = center
        self.radius = radius
        self.end = end
        self.shieldDrain = shieldDrain
        self.sensorMultiplier = sensorMultiplier
        self.speedMultiplier = speedMultiplier
        self.blocksCloak = blocksCloak
        self.noBuild = noBuild
        self.hidesInside = hidesInside
        self.hullDamage = hullDamage
        self.falloff = falloff
        self.pull = pull
        self.weaponRangeMultiplier = weaponRangeMultiplier
        self.shieldRegenMultiplier = shieldRegenMultiplier
        self.flickerChance = flickerChance
    }

    /// Distance from `p` to the zone's spine (its centre, or the closest point of the capsule's segment).
    public func distance(to p: SIMD2<Float>) -> Float {
        guard let end else { return SimMath.length(p - center) }
        let ab = end - center, len2 = (ab * ab).sum()
        let t = len2 > 0 ? SimMath.clamp(((p - center) * ab).sum() / len2, 0, 1) : 0
        return SimMath.length(center + ab * t - p)
    }

    public func contains(_ p: SIMD2<Float>) -> Bool { distance(to: p) <= radius }

    /// 1 at the spine, 0 at the edge with `falloff`; 1 everywhere inside otherwise.
    func strength(at p: SIMD2<Float>) -> Float {
        falloff ? max(0, 1 - distance(to: p) / radius) : 1
    }

    /// A multiplier scaled by strength (1 = no effect).
    func scaled(_ m: Float, at p: SIMD2<Float>) -> Float { 1 + (m - 1) * strength(at: p) }
}

/// Per-player fog of war over the map: each cell is unexplored, explored (seen before) or visible.
public struct FogGrid: Sendable, Codable, Equatable {
    public static let explored: UInt8 = 1
    public static let visible: UInt8 = 2

    public let cellSize: Float
    public let width: Int
    public let height: Int
    public let origin: SIMD2<Float>   // sim position of cell (0, 0)'s corner
    public internal(set) var cells: [UInt8]

    init(mapSize: SIMD2<Float>, cellSize: Float) {
        self.cellSize = cellSize
        width = Int((mapSize.x / cellSize).rounded(.up))
        height = Int((mapSize.y / cellSize).rounded(.up))
        origin = -mapSize / 2
        cells = Array(repeating: 0, count: width * height)
    }

    func cell(_ p: SIMD2<Float>) -> (Int, Int)? {
        let c = (p - origin) / cellSize
        let x = Int(c.x.rounded(.down)), y = Int(c.y.rounded(.down))
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        return (x, y)
    }

    public func state(at p: SIMD2<Float>) -> UInt8 {
        guard let (x, y) = cell(p) else { return 0 }
        return cells[y * width + x]
    }

    public func isVisible(_ p: SIMD2<Float>) -> Bool { state(at: p) & FogGrid.visible != 0 }
    public func isExplored(_ p: SIMD2<Float>) -> Bool { state(at: p) & FogGrid.explored != 0 }

    mutating func clearVisible() {
        cells.withUnsafeMutableBufferPointer { buf in
            for i in buf.indices { buf[i] &= ~FogGrid.visible }
        }
    }

    /// Marks every cell whose centre lies inside the circle: one span per row, no per-cell maths.
    mutating func reveal(center: SIMD2<Float>, radius: Float) {
        let c = (center - origin) / cellSize - 0.5   // circle centre in cell-centre coordinates
        let r = radius / cellSize
        let y0 = max(0, Int((c.y - r).rounded(.up))), y1 = min(height - 1, Int((c.y + r).rounded(.down)))
        guard y0 <= y1 else { return }
        let w = width
        let mark = FogGrid.visible | FogGrid.explored
        cells.withUnsafeMutableBufferPointer { buf in
            for y in y0...y1 {
                let dy = Float(y) - c.y
                // Clamp: at the circle's top/bottom rows rounding can push this a hair below zero (NaN).
                let half = max(0, r * r - dy * dy).squareRoot()
                let x0 = max(0, Int((c.x - half).rounded(.up))), x1 = min(w - 1, Int((c.x + half).rounded(.down)))
                guard x0 <= x1 else { continue }
                let row = y * w
                for x in x0...x1 { buf[row + x] = mark }
            }
        }
    }
}

extension Simulation {
    /// Fog is recomputed this often (ticks); vision is a 4 Hz affair.
    static let visibilityInterval: UInt64 = 5
    static let fogCellSize: Float = 20

    public func nebula(at p: SIMD2<Float>) -> NebulaZone? {
        nebulae.first { $0.contains(p) }
    }

    /// Speed multiplier from the zone a point is in (gravity grows toward the centre).
    func zoneSpeed(at p: SIMD2<Float>) -> Float { nebula(at: p).map { $0.scaled($0.speedMultiplier, at: p) } ?? 1 }

    /// Weapon range multiplier for a shooter at `p`.
    func zoneRange(at p: SIMD2<Float>) -> Float { nebula(at: p).map { $0.scaled($0.weaponRangeMultiplier, at: p) } ?? 1 }

    /// A unit in hiding cover (dust) is seen by an enemy only from close by.
    func hiddenInCover(_ unit: EntityID, from player: PlayerID) -> Bool {
        guard let t = transforms[unit], let zone = nebula(at: t.position), zone.hidesInside else { return false }
        var spotted = false
        grid.query(center: t.position, radius: NebulaZone.revealRange) { e, _ in
            if allied(e.owner, player) { spotted = true }
        }
        return !spotted
    }

    /// Sensor reach: base range, sensors subsystem, nebula.
    func sensorRange(_ id: EntityID, _ u: Unit) -> Float {
        let a = archetypes[Int(u.archetype)]
        guard let t = transforms[id] else { return 0 }
        let sensors: Float = isOffline(u, .sensors) ? 0.5 : 0.75 + 0.25 * u.subsystems[Subsystem.sensors.rawValue]
        return a.sensorRange * sensors * (nebula(at: t.position)?.sensorMultiplier ?? 1)
            * (stationUpgrades[id]?.sensorMultiplier ?? 1) * mod(u.owner, .sensorRange, u.archetype)
            * statMultiplier(u, .sensorRange)
    }

    mutating func visibilitySystem() {
        guard !fog.isEmpty, tick % Simulation.visibilityInterval == 0 else { return }
        for p in fog.indices { fog[p].clearVisible() }
        for d in 0..<units.count {
            let u = units.values[d]
            let id = units.entities[d]
            guard Int(u.owner) < fog.count, let t = transforms[id], !hulks.has(id) else { continue }
            fog[Int(u.owner)].reveal(center: t.position, radius: max(sensorRange(id, u), 40))
        }
        for ping in pings where Int(ping.owner) < fog.count { fog[Int(ping.owner)].reveal(center: ping.center, radius: ping.radius) }
        detectionPass()
    }

    public func fogGrid(for player: PlayerID) -> FogGrid? {
        Int(player) < fog.count ? fog[Int(player)] : nil
    }

    /// The tick that produced the current sensor grid. Visibility runs before the step advances the clock.
    public var latestFogTick: UInt64? {
        guard !fog.isEmpty, tick > 0 else { return nil }
        return (tick - 1) / Self.visibilityInterval * Self.visibilityInterval
    }

    /// Zone effects on ships inside: shield drain, cloak suppression, radiation, gravity's pull, plasma flicker.
    mutating func nebulaSystem() {
        guard !nebulae.isEmpty else { return }
        let dt = Simulation.dt
        let flickerTick = tick % UInt64(Simulation.ticksPerSecond) == 0 // once a second
        var revealed: [EntityID] = []
        var dying: [EntityID] = []
        var offline: [(EntityID, Subsystem)] = []
        for d in 0..<units.count {
            let id = units.entities[d]
            guard let t = transforms[id], let zone = nebula(at: t.position) else { continue }
            let isStructure = archetypes[Int(units.values[d].archetype)].isStructure
            let maxShields = maxShields(id, units.values[d])
            var flicker: Subsystem?
            if flickerTick, zone.flickerChance > 0, !isStructure {
                let roll = Float(rng.next() >> 40) / Float(1 << 24)
                if roll < zone.flickerChance { flicker = Subsystem(rawValue: Int(rng.next() % 4)) }
            }
            units.withValue(at: d) { u in
                if zone.shieldDrain > 0 { u.shields = max(0, u.shields - maxShields * zone.shieldDrain * dt) }
                if zone.blocksCloak && u.status.isCloaked {
                    u.status.cloakRemaining = 0
                    revealed.append(id)
                }
                if zone.hullDamage > 0 && !isStructure && u.hull > 0 {
                    u.hull -= zone.hullDamage * dt
                    if u.hull <= 0 { u.hull = 0; dying.append(id) }
                }
                if let s = flicker {
                    if u.status.disabled[s.rawValue] <= 0 { offline.append((id, s)) }
                    u.status.disabled[s.rawValue] = max(u.status.disabled[s.rawValue], 2)
                }
            }
            if zone.pull > 0 && !isStructure {
                let to = zone.center - t.position
                let dist = SimMath.length(to)
                if dist > 1 {
                    let step = min(dist, zone.pull * zone.strength(at: t.position) * dt)
                    transforms.withValue(id) { $0.position += to / dist * step }
                }
            }
        }
        for id in revealed { events.append(.decloaked(unit: id)) }
        for (id, s) in offline { events.append(.subsystemOffline(unit: id, subsystem: s)) }
        for id in dying where !pendingDeaths.contains(id) { pendingDeaths.append(id) }
    }
}
