/// Deterministic math for the simulation.
///
/// The sim must produce bit-identical results on every run (replays, lockstep multiplayer).
/// IEEE add/mul/div/sqrt are correctly rounded and therefore deterministic; libm transcendental
/// functions are not guaranteed to be identical across OS versions, so the sim uses these
/// polynomial approximations instead. Accuracy (~1e-4 rad) is far beyond gameplay needs.
public enum SimMath {
    public static let pi: Float = 3.14159265358979
    public static let twoPi: Float = 6.28318530717959
    public static let halfPi: Float = 1.57079632679490

    /// Wraps an angle to (-pi, pi].
    @inlinable
    public static func wrapAngle(_ a: Float) -> Float {
        var x = a
        if x > pi || x <= -pi {
            x -= twoPi * (x / twoPi).rounded(.toNearestOrEven)
        }
        if x <= -pi { x += twoPi }
        if x > pi { x -= twoPi }
        return x
    }

    /// sin(x) for any x. Range-reduced, then a minimax-style polynomial on [-pi/2, pi/2].
    public static func sin(_ a: Float) -> Float {
        var x = wrapAngle(a)
        // Fold into [-pi/2, pi/2] using sin(pi - x) = sin(x).
        if x > halfPi { x = pi - x } else if x < -halfPi { x = -pi - x }
        let x2 = x * x
        // Taylor-derived coefficients up to x^11; max error ~6e-8 on the folded range.
        let p = 1 + x2 * (-1.0 / 6 + x2 * (1.0 / 120 + x2 * (-1.0 / 5040 + x2 * (1.0 / 362880 + x2 * (-1.0 / 39916800)))))
        return x * p
    }

    public static func cos(_ a: Float) -> Float { sin(a + halfPi) }

    /// atan2(y, x), max error ~1e-5 rad.
    public static func atan2(_ y: Float, _ x: Float) -> Float {
        if x == 0 && y == 0 { return 0 }
        let ax = abs(x), ay = abs(y)
        let swap = ay > ax
        let t = swap ? ax / ay : ay / ax // in [0, 1]
        let r = atanUnit(t)
        var angle = swap ? halfPi - r : r
        if x < 0 { angle = pi - angle }
        if y < 0 { angle = -angle }
        return angle
    }

    /// atan(t) for t in [0, 1]. Range-halved with atan(t) = pi/4 + atan((t-1)/(t+1)).
    private static func atanUnit(_ t: Float) -> Float {
        if t > 0.4142135 { // tan(pi/8)
            let u = (t - 1) / (t + 1) // in [-0.4142, 0]
            return pi / 4 + atanSmall(u)
        }
        return atanSmall(t)
    }

    /// atan for |u| <= tan(pi/8), odd series to u^13.
    private static func atanSmall(_ u: Float) -> Float {
        let u2 = u * u
        let p = 1 + u2 * (-1.0 / 3 + u2 * (1.0 / 5 + u2 * (-1.0 / 7 + u2 * (1.0 / 9 + u2 * (-1.0 / 11 + u2 * (1.0 / 13))))))
        return u * p
    }

    @inlinable
    public static func length(_ v: SIMD2<Float>) -> Float { (v * v).sum().squareRoot() }

    @inlinable
    public static func clamp(_ v: Float, _ lo: Float, _ hi: Float) -> Float { min(max(v, lo), hi) }
}

/// xorshift64* — small, fast, deterministic. The only randomness the sim may use.
public struct SimRandom: Sendable, Codable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }

    public mutating func next() -> UInt64 {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 0x2545_F491_4F6C_DD1D
    }

    /// Uniform Float in [0, 1).
    public mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }

    public mutating func range(_ lo: Float, _ hi: Float) -> Float { lo + (hi - lo) * unit() }
}
