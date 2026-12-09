/// A finite, one-sided shield plane carried alongside the projecting hull.
public struct DeflectorScreen: Sendable, Codable, Equatable {
    public static let deployTime: Float = 0.48
    public static let retractTime: Float = 0.36
    public var side: Float
    public var remaining: Float
    public let duration: Float
    public var charge: Float
    public let capacity: Float
    public let halfLength: Float
    public let offset: Float

    public var openness: Float {
        min(1, max(0, (duration - remaining) / Self.deployTime), remaining / Self.retractTime)
    }

    public var intercepts: Bool {
        charge > 0 && duration - remaining >= Self.deployTime && remaining > Self.retractTime
    }

    public func axis(heading: Float) -> SIMD2<Float> {
        SIMD2(SimMath.cos(heading), SimMath.sin(heading))
    }

    public func normal(heading: Float) -> SIMD2<Float> {
        let forward = axis(heading: heading)
        return SIMD2(-forward.y, forward.x) * side
    }
}

extension Simulation {
    func activeDeflectors() -> [EntityID] {
        units.entities.filter { id in
            guard let u = units[id], u.status.deflector?.intercepts == true else { return false }
            return u.hull > 0 && !hulks.has(id) && !isOffline(u, .shields)
        }.sorted()
    }

    @discardableResult
    mutating func interceptShot(from start: SIMD2<Float>, to end: SIMD2<Float>, by owner: PlayerID,
                                weapon: WeaponID, damage: Float, beamSource: EntityID? = nil,
                                shields: [EntityID]) -> Bool {
        var nearest: (id: EntityID, fraction: Float, point: SIMD2<Float>, along: Float, shield: DeflectorScreen)?
        for id in shields {
            guard let u = units[id], hostile(owner, u.owner), u.hull > 0, !isOffline(u, .shields), let t = transforms[id],
                  let shield = u.status.deflector, shield.intercepts else { continue }
            let normal = shield.normal(heading: t.heading)
            let center = t.position + normal * shield.offset
            let outside = ((start - center) * normal).sum()
            let inside = ((end - center) * normal).sum()
            guard outside > 0, inside <= 0 else { continue }
            let fraction = outside / (outside - inside)
            let point = start + (end - start) * fraction
            let along = ((point - center) * shield.axis(heading: t.heading)).sum() / shield.halfLength
            guard abs(along) <= 1, fraction < (nearest?.fraction ?? .infinity) else { continue }
            nearest = (id, fraction, point, along, shield)
        }
        guard let hit = nearest else { return false }
        var shield = hit.shield
        shield.charge = max(0, shield.charge - damage)
        if shield.charge == 0 { shield.remaining = min(shield.remaining, DeflectorScreen.retractTime) }
        units.withValue(hit.id) { $0.status.deflector = shield }
        events.append(.deflectorHit(unit: hit.id, weapon: weapon, at: hit.point, along: hit.along,
                                    beamSource: beamSource))
        return true
    }
}
