/// Detection: signatures, contacts and the tools of the sensor war.
///
/// With fog of war on, each player holds a contact level for every unit not on their side:
/// - **detected** (a blip): inside an observer's sensor range × the target's signature, in line of sight.
///   Players see a blip's position and size class, nothing else; weapons can't lock onto it.
/// - **identified**: inside `identifyFraction` of that range, or detected by an observer that `identifies`
///   (sensor ships, the Sensor Array), or revealed by a detector, a ping or a spore net. Fully visible, targetable.
/// Cloaked and veiled ships (and ships in dust) are not detected at all unless a detector, ping or net finds them.
/// Signatures grow with hull size, speed, recent fire, crowding and a ping's flare; jammers shrink their side's.
/// Asteroid belts and nebulae block line of sight past `sightDepth` of cloud.

public enum ContactLevel: UInt8, Sendable, Codable, Comparable {
    case none = 0, detected = 1, identified = 2
    public static func < (a: ContactLevel, b: ContactLevel) -> Bool { a.rawValue < b.rawValue }
}

/// What a blip shows of its size.
public enum SizeClass: UInt8, Sendable, Codable {
    case small, medium, large
    public init(signature: Float) {
        self = signature < 0.75 ? .small : signature < 1.15 ? .medium : .large
    }
}

/// A unit type's part in the sensor war (from content; defaults: a signature by size, nothing else).
public struct DetectionSpec: Sendable, Codable, Equatable {
    /// How visible it is: enemy sensors spot it at their range × this.
    public var signature: Float = 1
    /// Reveals cloaked, veiled and dust-hidden enemies within this radius.
    public var detector: Float = 0
    /// Everything it detects is identified for its side (sensor ships, sensor arrays).
    public var identifies = false
    /// Friendly units inside show enemies a smaller signature (`jamFactor`).
    public var jamRadius: Float = 0
    /// The owner's ships inside are veiled (like cloaked, but they can fight) until they fire.
    public var veilRadius: Float = 0
    /// Enemies moving inside are identified, cloaked or not (spore fields).
    public var netRadius: Float = 0

    public init(signature: Float = 1, detector: Float = 0, identifies: Bool = false, jamRadius: Float = 0,
                veilRadius: Float = 0, netRadius: Float = 0) {
        self.signature = signature
        self.detector = detector
        self.identifies = identifies
        self.jamRadius = jamRadius
        self.veilRadius = veilRadius
        self.netRadius = netRadius
    }
}

/// An active sensor sweep: identifies everything (cloaked too) within `radius` for the owner's side.
public struct Ping: Sendable, Codable, Equatable {
    public var owner: PlayerID
    public var center: SIMD2<Float>
    public var radius: Float
    public var remaining: Float
}

/// A false contact: shows enemies a blip until they get close enough to identify it, then vanishes.
public struct Decoy: Sendable, Codable, Equatable {
    public var id: UInt32
    public var owner: PlayerID
    public var position: SIMD2<Float>
    public var previousPosition: SIMD2<Float>
    public var destination: SIMD2<Float>
    public var speed: Float
    public var signature: Float
    public var remaining: Float
}

/// A blip as the UI sees it: a real unit not yet identified, or a decoy. Deliberately the same for both.
public struct ContactView: Sendable, Equatable {
    /// Stable while the contact lasts (not an entity id: blips don't say what they are).
    public var key: UInt64
    public var position: SIMD2<Float>
    public var previousPosition: SIMD2<Float>
    public var size: SizeClass
}

extension Simulation {
    /// Fraction of detection range inside which a contact is identified.
    public static let identifyFraction: Float = 0.75
    /// Length of blocking cloud (belt, nebula) sensors see through before line of sight is lost.
    public static let sightDepth: Float = 100
    /// Signature after firing (for `fireBloomSeconds`).
    static let fireBloom: Float = 1.3
    static let fireBloomSeconds: Float = 5
    /// Signature at rest and at full speed (linear between).
    static let restSignature: Float = 0.85
    static let fullSpeedSignature: Float = 1.15
    /// Crowding: own ships within this radius each add `crowdStep`, up to `crowdMax`.
    static let crowdRadius: Float = 150
    static let crowdStep: Float = 0.03
    static let crowdMax: Float = 1.3
    /// Signature of friendly units inside a jammer's field, as enemies see it.
    public static let jamFactor: Float = 0.5
    /// A ship counts as moving (for spore nets) above this speed.
    static let netMinSpeed: Float = 3
    /// Veiled ships stay unveiled this long after firing.
    static let veilBreakSeconds: Float = 5

    // MARK: Queries

    /// How well `player` knows `unit`: own and allied units are always identified.
    public func contactLevel(_ player: PlayerID, _ unit: EntityID) -> ContactLevel {
        guard let u = units[unit] else { return .none }
        if allied(u.owner, player) { return .identified }
        guard Int(player) < fog.count else {
            // No fog: everything is in plain sight except cloaked ships (and ships in dust cover).
            return u.status.isCloaked || hiddenInCover(unit, from: player) ? .none : .identified
        }
        return Int(player) < contacts.count ? contacts[Int(player)][unit] ?? .none : .none
    }

    /// Whether `player` has identified `unit`: can see it fully and target it.
    public func canSee(_ player: PlayerID, _ unit: EntityID) -> Bool { contactLevel(player, unit) == .identified }

    public func isVeiled(_ unit: EntityID) -> Bool { veiled.contains(unit) }

    /// Unidentified contacts `player` holds (real blips and decoys), in a stable order.
    public func contactViews(for player: PlayerID) -> [ContactView] {
        guard !fog.isEmpty, Int(player) < contacts.count else { return [] }
        var out: [ContactView] = []
        for d in 0..<units.count {
            let id = units.entities[d]
            guard contacts[Int(player)][id] == .detected, let t = transforms[id] else { continue }
            let p = previousTransforms[id]?.position ?? t.position
            out.append(ContactView(key: UInt64(id.index) | UInt64(id.generation) << 32, position: t.position, previousPosition: p,
                                   size: SizeClass(signature: archetypes[Int(units.values[d].archetype)].detection.signature)))
        }
        for decoy in decoys where Int(player) < decoyContacts.count && decoyContacts[Int(player)].contains(decoy.id) {
            // Keys for decoys look like any other (an index past the entity range would give them away, so mix).
            out.append(ContactView(key: UInt64(decoy.id) &* 0x9E37_79B9_7F4A_7C15, position: decoy.position,
                                   previousPosition: decoy.previousPosition, size: SizeClass(signature: decoy.signature)))
        }
        return out
    }

    /// Decoys `player` (or an ally) owns: drawn as ghosts for their own side.
    public func ownDecoys(for player: PlayerID) -> [Decoy] { decoys.filter { allied($0.owner, player) } }

    public var activePings: [Ping] { pings }

    // MARK: Signatures

    /// How visible a unit is right now (before an enemy's jamming check, which `jammed` covers).
    func signature(_ id: EntityID, _ u: Unit, crowd: Int) -> Float {
        let a = archetypes[Int(u.archetype)]
        var s = a.detection.signature
        guard !a.isStructure else { return s }
        let speed = motions[id]?.speed ?? 0
        let frac = a.maxSpeed > 0 ? SimMath.clamp(speed / a.maxSpeed, 0, 1) : 0
        s *= Simulation.restSignature + (Simulation.fullSpeedSignature - Simulation.restSignature) * frac
        if recentlyFired(u) { s *= Simulation.fireBloom }
        if tick < u.signatureBoostUntil { s *= max(1, u.signatureBoost) }
        s *= min(Simulation.crowdMax, 1 + Simulation.crowdStep * Float(max(0, crowd - 1)))
        return s
    }

    func recentlyFired(_ u: Unit, within seconds: Float = Simulation.fireBloomSeconds) -> Bool {
        u.firedTick > 0 && Float(tick - min(tick, u.firedTick)) < seconds * Float(Simulation.ticksPerSecond)
    }

    // MARK: Line of sight

    /// Whether blocking cloud (belts, nebulae) between `a` and `b` is deeper than `sightDepth`.
    public func sightBlocked(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Bool {
        for zone in nebulae where zone.blocksSight {
            if Simulation.lengthInside(zone, a, b, limit: Simulation.sightDepth) > Simulation.sightDepth { return true }
        }
        return false
    }

    /// Length of segment a→b inside the zone (stops counting past `limit`).
    static func lengthInside(_ zone: NebulaZone, _ a: SIMD2<Float>, _ b: SIMD2<Float>, limit: Float) -> Float {
        let ab = b - a
        let len = SimMath.length(ab)
        guard len > 0 else { return 0 }
        guard let end = zone.end else {
            // Circle: the chord, clipped to the segment.
            let dir = ab / len
            let m = ((zone.center - a) * dir).sum()
            let closest = a + dir * m
            let h2 = zone.radius * zone.radius - ((zone.center - closest) * (zone.center - closest)).sum()
            guard h2 > 0 else { return 0 }
            let h = h2.squareRoot()
            let t0 = max(0, m - h), t1 = min(len, m + h)
            return max(0, t1 - t0)
        }
        // Capsule: skip quickly if the segment never comes within the radius of the spine.
        guard segmentDistance(a, b, zone.center, end) < zone.radius else { return 0 }
        let step: Float = 20
        let n = max(1, Int((len / step).rounded(.up)))
        let ds = len / Float(n)
        var inside: Float = 0
        for i in 0..<n {
            let p = a + ab * ((Float(i) + 0.5) / Float(n))
            if zone.contains(p) {
                inside += ds
                if inside > limit { return inside }
            }
        }
        return inside
    }

    /// Shortest distance between segments p1-q1 and p2-q2.
    static func segmentDistance(_ p1: SIMD2<Float>, _ q1: SIMD2<Float>, _ p2: SIMD2<Float>, _ q2: SIMD2<Float>) -> Float {
        func pointSeg(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            let ab = b - a, l2 = (ab * ab).sum()
            let t = l2 > 0 ? SimMath.clamp(((p - a) * ab).sum() / l2, 0, 1) : 0
            return SimMath.length(a + ab * t - p)
        }
        func cross(_ u: SIMD2<Float>, _ v: SIMD2<Float>) -> Float { u.x * v.y - u.y * v.x }
        let r = q1 - p1, s = q2 - p2, denom = cross(r, s)
        if denom != 0 {
            let t = cross(p2 - p1, s) / denom, u = cross(p2 - p1, r) / denom
            if t >= 0 && t <= 1 && u >= 0 && u <= 1 { return 0 }
        }
        return min(pointSeg(p1, p2, q2), pointSeg(q1, p2, q2), pointSeg(p2, p1, q1), pointSeg(q2, p1, q1))
    }

    // MARK: The pass

    private struct Observer {
        var owner: PlayerID
        var position: SIMD2<Float>
        var range: Float
        var detector: Float
        var identifies: Bool
        var net: Float
    }

    private struct Field {
        var owner: PlayerID
        var position: SIMD2<Float>
        var radius: Float
    }

    /// Recomputes veils and every player's contacts (runs with the fog update, 4 Hz).
    mutating func detectionPass() {
        let players = fog.count
        guard players > 0 else { return }
        if contacts.count != players { contacts = Array(repeating: [:], count: players) }
        if decoyContacts.count != players { decoyContacts = Array(repeating: [], count: players) }

        // Observers and fields: complete (or at least spawned) units with sensors.
        var observers: [Observer] = []
        var jams: [Field] = []
        var veils: [Field] = []
        observers.reserveCapacity(units.count)
        for d in 0..<units.count {
            let u = units.values[d], id = units.entities[d]
            guard let t = transforms[id], !hulks.has(id), u.hull > 0 else { continue }
            let a = archetypes[Int(u.archetype)]
            let built = !constructions.has(id)
            let spec = a.detection
            observers.append(Observer(owner: u.owner, position: t.position, range: max(sensorRange(id, u), 40),
                                      detector: built ? spec.detector : 0, identifies: built && spec.identifies,
                                      net: built ? spec.netRadius : 0))
            if built && spec.jamRadius > 0 { jams.append(Field(owner: u.owner, position: t.position, radius: spec.jamRadius)) }
            if built && spec.veilRadius > 0 { veils.append(Field(owner: u.owner, position: t.position, radius: spec.veilRadius)) }
        }

        // Veils: the owner's ships inside a veil that haven't fired lately.
        var nowVeiled: Set<EntityID> = []
        if !veils.isEmpty {
            for d in 0..<units.count {
                let u = units.values[d], id = units.entities[d]
                guard !archetypes[Int(u.archetype)].isStructure, let t = transforms[id], !hulks.has(id),
                      !recentlyFired(u, within: Simulation.veilBreakSeconds) else { continue }
                if veils.contains(where: { $0.owner == u.owner && SimMath.length($0.position - t.position) <= $0.radius }) {
                    nowVeiled.insert(id)
                }
            }
        }
        veiled = nowVeiled

        // Targets: every unit's signature as enemies see it.
        struct Target { var id: EntityID; var owner: PlayerID; var position: SIMD2<Float>; var radius: Float
                        var signature: Float; var hidden: Bool; var moving: Bool; var dust: Bool }
        var targets: [Target] = []
        targets.reserveCapacity(units.count)
        for d in 0..<units.count {
            let u = units.values[d], id = units.entities[d]
            guard let t = transforms[id] else { continue }
            let a = archetypes[Int(u.archetype)]
            var crowd = 1
            if !a.isStructure {
                crowd = 0
                grid.query(center: t.position, radius: Simulation.crowdRadius) { e, _ in
                    if e.owner == u.owner && !e.immobile { crowd += 1 }
                }
            }
            var s = signature(id, u, crowd: crowd)
            if jams.contains(where: { allied($0.owner, u.owner) && SimMath.length($0.position - t.position) <= $0.radius }) {
                s *= Simulation.jamFactor
            }
            let zone = nebula(at: t.position)
            targets.append(Target(id: id, owner: u.owner, position: t.position, radius: a.radius, signature: s,
                                  hidden: u.status.isCloaked || nowVeiled.contains(id),
                                  moving: (motions[id]?.speed ?? 0) > Simulation.netMinSpeed,
                                  dust: zone?.hidesInside == true))
        }

        for p in 0..<players {
            let player = PlayerID(p)
            var levels: [EntityID: ContactLevel] = [:]
            let mine = observers.filter { sharesVision($0.owner, player) }
            let sweeps = pings.filter { sharesVision($0.owner, player) }
            for tg in targets where !allied(tg.owner, player) {
                var level = ContactLevel.none
                for s in sweeps where SimMath.length(s.center - tg.position) <= s.radius + tg.radius {
                    level = .identified
                    break
                }
                if level < .identified {
                    for o in mine {
                        let dist = SimMath.length(o.position - tg.position)
                        if o.detector > 0 && dist <= o.detector + tg.radius { level = .identified; break }
                        if o.net > 0 && tg.moving && dist <= o.net + tg.radius { level = .identified; break }
                        if tg.hidden { continue }
                        if tg.dust && dist > NebulaZone.revealRange + tg.radius { continue }
                        let reach = o.range * tg.signature + tg.radius
                        guard dist <= reach else { continue }
                        let identify = o.identifies || dist <= reach * Simulation.identifyFraction
                        // Only check sight when it would raise the level.
                        if level == .detected && !identify { continue }
                        if sightBlocked(o.position, tg.position) { continue }
                        if identify { level = .identified; break }
                        level = .detected
                    }
                }
                if level > .none { levels[tg.id] = level }
            }
            contacts[p] = levels
        }

        // Decoys: blips until someone would identify them; then they're exposed and gone.
        var exposed: Set<UInt32> = []
        for p in 0..<players {
            let player = PlayerID(p)
            var seen: [UInt32] = []
            let mine = observers.filter { sharesVision($0.owner, player) }
            let sweeps = pings.filter { sharesVision($0.owner, player) }
            for decoy in decoys where !allied(decoy.owner, player) {
                var level = ContactLevel.none
                if sweeps.contains(where: { SimMath.length($0.center - decoy.position) <= $0.radius }) { level = .identified }
                if level < .identified {
                    for o in mine {
                        let dist = SimMath.length(o.position - decoy.position)
                        if o.detector > 0 && dist <= o.detector { level = .identified; break }
                        if o.net > 0 && dist <= o.net { level = .identified; break }
                        let reach = o.range * decoy.signature
                        guard dist <= reach else { continue }
                        let identify = o.identifies || dist <= reach * Simulation.identifyFraction
                        if level == .detected && !identify { continue }
                        if sightBlocked(o.position, decoy.position) { continue }
                        if identify { level = .identified; break }
                        level = .detected
                    }
                }
                if level == .identified { exposed.insert(decoy.id) } else if level == .detected { seen.append(decoy.id) }
            }
            decoyContacts[p] = seen
        }
        if !exposed.isEmpty {
            for decoy in decoys where exposed.contains(decoy.id) {
                events.append(.decoyExposed(owner: decoy.owner, at: decoy.position))
            }
            decoys.removeAll { exposed.contains($0.id) }
            for p in decoyContacts.indices { decoyContacts[p].removeAll { exposed.contains($0) } }
        }

        // Pings tick down at the pass rate.
        let passSeconds = Float(Simulation.visibilityInterval) * Simulation.dt
        for i in pings.indices { pings[i].remaining -= passSeconds }
        pings.removeAll { $0.remaining <= 0 }
    }

    /// Moves decoys toward their destination and expires them (every tick, so they glide like ships).
    mutating func decoySystem() {
        guard !decoys.isEmpty else { return }
        let dt = Simulation.dt
        for i in decoys.indices {
            decoys[i].previousPosition = decoys[i].position
            decoys[i].remaining -= dt
            let to = decoys[i].destination - decoys[i].position
            let dist = SimMath.length(to)
            if dist > 1 { decoys[i].position += to / dist * min(dist, decoys[i].speed * dt) }
        }
        let gone = Set(decoys.filter { $0.remaining <= 0 }.map(\.id))
        guard !gone.isEmpty else { return }
        decoys.removeAll { gone.contains($0.id) }
        for p in decoyContacts.indices { decoyContacts[p].removeAll { gone.contains($0) } }
    }

    // MARK: Effects

    mutating func startPing(caster: EntityID, radius: Float, duration: Float, bloom: Float) {
        guard let u = units[caster], let t = transforms[caster] else { return }
        pings.append(Ping(owner: u.owner, center: t.position, radius: radius, remaining: duration))
        if Int(u.owner) < fog.count { fog[Int(u.owner)].reveal(center: t.position, radius: radius) }
        units.withValue(caster) {
            $0.signatureBoost = bloom
            $0.signatureBoostUntil = tick + UInt64(Simulation.pingBloomSeconds * Float(Simulation.ticksPerSecond))
        }
    }

    /// Seconds a ping's flare lasts on the caster's signature.
    static let pingBloomSeconds: Float = 10

    /// A ghost fleet of `count` blips appears at `point` and heads for the nearest enemy structure.
    mutating func spawnDecoys(caster: EntityID, at point: SIMD2<Float>, count: Int, duration: Float, speed: Float,
                              signature: Float) {
        guard let owner = units[caster]?.owner else { return }
        var best: (SIMD2<Float>, Float)?
        for d in 0..<units.count {
            let v = units.values[d]
            guard hostile(v.owner, owner), archetypes[Int(v.archetype)].isStructure,
                  let t = transforms[units.entities[d]] else { continue }
            let dist = SimMath.length(t.position - point)
            if best == nil || dist < best!.1 { best = (t.position, dist) }
        }
        let destination = best?.0 ?? point
        let heading = destination - point
        let len = SimMath.length(heading)
        let forward = len > 0 ? heading / len : SIMD2<Float>(1, 0)
        let side = SIMD2<Float>(-forward.y, forward.x)
        for i in 0..<max(1, count) {
            // A loose wedge, as a real fleet would fly.
            let row = Float((i + 1) / 2), col = Float(i % 2 == 0 ? 1 : -1) * Float((i + 1) / 2)
            let offset = side * col * 35 - forward * row * 30
            let id = nextDecoyID
            nextDecoyID &+= 1
            decoys.append(Decoy(id: id, owner: owner, position: point + offset, previousPosition: point + offset,
                                destination: destination + offset, speed: speed, signature: signature, remaining: duration))
        }
    }
}
