public struct TerrainObstacle: Sendable, Codable {
    public let position: SIMD2<Float>
    public let radius: Float

    public init(position: SIMD2<Float>, radius: Float) {
        self.position = position
        self.radius = radius
    }
}

extension Simulation {
    /// Terrain shares station avoidance but stays out of the unit grid used by weapons and sensors.
    func querySteeringObstacles(center: SIMD2<Float>, radius: Float,
                                _ visit: (EntityID, SIMD2<Float>, Float) -> Void) {
        grid.query(center: center, radius: radius, where: { $0.immobile }) { entry, _ in
            visit(entry.id, entry.position, entry.radius)
        }
        for (index, obstacle) in (terrain ?? []).enumerated()
        where SimMath.length(obstacle.position - center) <= radius + obstacle.radius {
            let key = EntityID(index: .max, generation: UInt32(index))
            visit(key, obstacle.position, obstacle.radius)
        }
    }

    func terrainMoveTarget(_ target: SIMD2<Float>, from origin: SIMD2<Float>, radius: Float) -> SIMD2<Float> {
        var target = target
        for obstacle in terrain ?? [] {
            let clearance = obstacle.radius + radius + 4
            let offset = target - obstacle.position
            let distance = SimMath.length(offset)
            guard distance < clearance else { continue }
            let approach = origin - obstacle.position
            let length = SimMath.length(approach)
            let outward = distance > 0.001 ? offset / distance : (length > 0.001 ? approach / length : SIMD2(1, 0))
            target = obstacle.position + outward * clearance
        }
        return target
    }

    /// Stops the entire segment at the first contact, including a separation push or a tractor pull.
    func terrainContact(from origin: SIMD2<Float>, to target: SIMD2<Float>, radius: Float) -> SIMD2<Float> {
        guard let terrain, !terrain.isEmpty else { return target }
        let step = target - origin
        let stepSquared = (step * step).sum()
        var fraction: Float = 1
        for obstacle in terrain {
            let clearance = obstacle.radius + radius
            let offset = origin - obstacle.position
            let surface = (offset * offset).sum() - clearance * clearance
            if surface < 0 {
                // A ship placed inside the footprint must still be able to leave it.
                let distance = SimMath.length(offset)
                let outward = distance > 0.001 ? offset / distance : SIMD2<Float>(1, 0)
                return obstacle.position + outward * (clearance + 0.01)
            }
            guard stepSquared > 0 else { continue }
            let toward = (offset * step).sum()
            let discriminant = toward * toward - stepSquared * surface
            guard toward < 0, discriminant >= 0 else { continue }
            let contact = (-toward - discriminant.squareRoot()) / stepSquared
            fraction = min(fraction, max(0, contact - 0.001))
        }
        return fraction < 1 ? origin + step * fraction : target
    }
}
