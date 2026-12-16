import Foundation

/// Student's t distribution, for confidence intervals of a mean from a few replicates.
///
/// The CDF comes from the regularized incomplete beta function (continued fraction,
/// modified Lentz), and the quantile from bisection on the CDF. Both agree with
/// published t tables to 1e-6 or better (see `StudentTTests`).
public enum StudentT {
    /// Whether `level` is strictly between 0 and 1 and remains below 1 after
    /// mapping to the upper-tail probability `0.5 + level / 2`.
    public static func isValidConfidenceLevel(_ level: Double) -> Bool {
        level.isFinite && level > 0 && level < 1 && 0.5 + level / 2 < 1
    }

    /// P(T ≤ t) for `degreesOfFreedom` > 0 (standard normal when `degreesOfFreedom` is infinite).
    public static func cdf(_ t: Double, degreesOfFreedom v: Double) -> Double {
        guard v > 0, !t.isNaN else { return .nan }
        guard t.isFinite else { return t > 0 ? 1 : 0 }
        // At infinite (or very large) degrees of freedom, Student's t is the standard
        // normal; switching at 1e7 avoids lgamma cancellation loss and NaN at ∞.
        if !v.isFinite || v >= 1e7 {
            return 0.5 * erfc(-t / 2.0.squareRoot())
        }
        let tail = 0.5 * regularizedIncompleteBeta(v / (v + t * t), a: v / 2, b: 0.5)
        return t >= 0 ? 1 - tail : tail
    }

    /// The t with P(T ≤ t) = `p`, for 0 < p < 1 (standard normal quantile when `degreesOfFreedom` is infinite).
    public static func quantile(_ p: Double, degreesOfFreedom v: Double) -> Double {
        guard v > 0, p > 0, p < 1 else { return .nan }
        if p == 0.5 { return 0 }
        if p < 0.5 { return -quantile(1 - p, degreesOfFreedom: v) }
        // Bracket, then bisect: the CDF is monotonic and cheap, and 200 halvings of
        // any bracket reach full double precision.
        var low = 0.0
        var high = 1.0
        while high.isFinite, cdf(high, degreesOfFreedom: v) < p {
            low = high
            high *= 2
        }
        guard high.isFinite else { return .infinity }
        for _ in 0..<200 {
            let mid = 0.5 * (low + high)
            if mid == low || mid == high { break }
            if cdf(mid, degreesOfFreedom: v) < p { low = mid } else { high = mid }
        }
        return 0.5 * (low + high)
    }

    /// The two-sided critical value for a `level` confidence interval (0.95 → t₀.₉₇₅).
    public static func critical(level: Double, degreesOfFreedom v: Double) -> Double {
        guard isValidConfidenceLevel(level) else { return .nan }
        return quantile(0.5 + level / 2, degreesOfFreedom: v)
    }

    /// I_x(a, b).
    static func regularizedIncompleteBeta(_ x: Double, a: Double, b: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let logFront = lgamma(a + b) - lgamma(a) - lgamma(b) + a * log(x) + b * log(1 - x)
        // The continued fraction converges fast for x < (a + 1)/(a + b + 2); use the
        // symmetry I_x(a, b) = 1 − I_{1−x}(b, a) on the other side.
        if x < (a + 1) / (a + b + 2) {
            return exp(logFront) * continuedFraction(x, a: a, b: b) / a
        }
        return 1 - exp(logFront) * continuedFraction(1 - x, a: b, b: a) / b
    }

    private static func continuedFraction(_ x: Double, a: Double, b: Double) -> Double {
        let tiny = 1e-300
        var c = 1.0
        var d = 1 - (a + b) * x / (a + 1)
        if abs(d) < tiny { d = tiny }
        d = 1 / d
        var h = d
        for m in 1...300 {
            let m = Double(m)
            let even = m * (b - m) * x / ((a + 2 * m - 1) * (a + 2 * m))
            d = 1 + even * d
            if abs(d) < tiny { d = tiny }
            c = 1 + even / c
            if abs(c) < tiny { c = tiny }
            d = 1 / d
            h *= d * c
            let odd = -(a + m) * (a + b + m) * x / ((a + 2 * m) * (a + 2 * m + 1))
            d = 1 + odd * d
            if abs(d) < tiny { d = tiny }
            c = 1 + odd / c
            if abs(c) < tiny { c = tiny }
            d = 1 / d
            let step = d * c
            h *= step
            if abs(step - 1) < 1e-15 { break }
        }
        return h
    }
}
