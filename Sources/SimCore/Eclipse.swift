/// A central transit at constant angular speed. The schedule begins at first contact
/// and ends at last contact, with penumbra and umbra determined by the two disc sizes.
public struct EclipseSchedule: Codable, Sendable, Equatable {
    public var startTick: UInt64
    public var durationTicks: UInt64
    public var starRadiusDegrees: Float
    public var moonRadiusDegrees: Float

    public init(startTick: UInt64, durationTicks: UInt64, starRadiusDegrees: Float, moonRadiusDegrees: Float) {
        self.startTick = startTick
        self.durationTicks = durationTicks
        self.starRadiusDegrees = starRadiusDegrees
        self.moonRadiusDegrees = moonRadiusDegrees
    }

    public func phase(at tick: UInt64) -> EclipsePhase {
        let elapsed = tick >= startTick ? Float(tick - startTick) : -Float(startTick - tick)
        let progress = SimMath.clamp(2 * elapsed / Float(max(1, durationTicks)) - 1, -3, 3)
        let offset = progress * (starRadiusDegrees + moonRadiusDegrees)
        return EclipsePhase(moonOffsetDegrees: offset, obscuration: Self.coverage(
            distance: abs(offset), starRadius: starRadiusDegrees, moonRadius: moonRadiusDegrees))
    }

    /// Fraction of the apparent stellar disc covered by the moon in the angular plane.
    private static func coverage(distance d: Float, starRadius r: Float, moonRadius m: Float) -> Float {
        if d >= r + m { return 0 }
        if d <= abs(r - m) {
            let ratio = min(r, m) / r
            return ratio * ratio
        }
        let r2 = r * r
        let m2 = m * m
        let x = (d * d + r2 - m2) / (2 * d)
        let halfChord = max(0, r2 - x * x).squareRoot()
        let starSector = r2 * SimMath.atan2(halfChord, x)
        let moonSector = m2 * SimMath.atan2(halfChord, d - x)
        return SimMath.clamp((starSector + moonSector - d * halfChord) / (SimMath.pi * r2), 0, 1)
    }
}

public struct EclipsePhase: Sendable, Equatable {
    public let moonOffsetDegrees: Float
    /// 0 in full light, 1 in the umbra and between 0 and 1 in the penumbra.
    public let obscuration: Float
}
