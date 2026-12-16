import Foundation

/// Distribution functions the calibration statistics need: Student's t and the F
/// distribution, both through the regularized incomplete beta function.
///
/// Checked against SciPy (`scipy.stats.t.ppf`, `scipy.stats.f.cdf`) in
/// `QuantStatisticsTests`.
enum QuantStatistics {
    /// Regularized incomplete beta function I_x(a, b), by Lentz's continued fraction
    /// (Numerical Recipes §6.4), using the symmetry I_x(a,b) = 1 − I_{1−x}(b,a) where
    /// the fraction converges faster.
    static func incompleteBeta(_ x: Double, _ a: Double, _ b: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let logFront = lgamma(a + b) - lgamma(a) - lgamma(b) + a * log(x) + b * log1p(-x)
        if x < (a + 1) / (a + b + 2) {
            return exp(logFront) * continuedFraction(x, a, b) / a
        }
        let logFlipped = lgamma(a + b) - lgamma(a) - lgamma(b) + b * log1p(-x) + a * log(x)
        return 1 - exp(logFlipped) * continuedFraction(1 - x, b, a) / b
    }

    private static func continuedFraction(_ x: Double, _ a: Double, _ b: Double) -> Double {
        let tiny = 1e-300
        var c = 1.0
        var d = 1 - (a + b) * x / (a + 1)
        if abs(d) < tiny { d = tiny }
        d = 1 / d
        var h = d
        for m in 1...300 {
            let m = Double(m)
            let even = m * (b - m) * x / ((a + 2 * m - 1) * (a + 2 * m))
            d = 1 + even * d; if abs(d) < tiny { d = tiny }
            c = 1 + even / c; if abs(c) < tiny { c = tiny }
            d = 1 / d
            h *= d * c
            let odd = -(a + m) * (a + b + m) * x / ((a + 2 * m) * (a + 2 * m + 1))
            d = 1 + odd * d; if abs(d) < tiny { d = tiny }
            c = 1 + odd / c; if abs(c) < tiny { c = tiny }
            d = 1 / d
            let step = d * c
            h *= step
            if abs(step - 1) < 1e-15 { break }
        }
        return h
    }

    /// P(T ≤ t) for Student's t with `df` degrees of freedom.
    static func studentTCDF(_ t: Double, df: Double) -> Double {
        let tail = 0.5 * incompleteBeta(df / (df + t * t), df / 2, 0.5)
        return t >= 0 ? 1 - tail : tail
    }

    /// The t value with P(T ≤ t) = p, by bisection on the CDF (monotone, so it always
    /// converges). The bracket starts at ±10 and doubles until it holds p, since with
    /// one degree of freedom a very high confidence level needs t in the millions.
    static func studentTQuantile(_ p: Double, df: Double) -> Double {
        precondition(p > 0 && p < 1 && df > 0)
        var low = -10.0
        var high = 10.0
        while studentTCDF(high, df: df) < p, high < 1e300 { low = high; high *= 2 }
        while studentTCDF(low, df: df) > p, low > -1e300 { high = low; low *= 2 }
        for _ in 0..<2000 {
            let mid = (low + high) / 2
            if studentTCDF(mid, df: df) < p { low = mid } else { high = mid }
            if high - low <= 1e-14 * max(1, abs(mid)) { break }
        }
        return (low + high) / 2
    }

    /// P(F ≤ f) for the F distribution with `d1` and `d2` degrees of freedom.
    static func fCDF(_ f: Double, d1: Double, d2: Double) -> Double {
        guard f > 0 else { return 0 }
        return incompleteBeta(d1 * f / (d1 * f + d2), d1 / 2, d2 / 2)
    }
}

extension ClosedRange where Bound == Double {
    /// Whether `value` lies in the range, allowing for rounding: a standard predicted
    /// back at the lowest or highest calibration concentration can land a few units
    /// in the last place outside it, and is not an extrapolation. The slack is a
    /// billionth of the range's width, or a few hundred units in the last place of
    /// its ends when that is larger, so a narrow range far from zero is not widened
    /// by its magnitude.
    func containsAllowingRounding(_ value: Double) -> Bool {
        let slack = Swift.max((upperBound - lowerBound) * 1e-9, 256 * Swift.max(lowerBound.ulp, upperBound.ulp))
        return value >= lowerBound - slack && value <= upperBound + slack
    }
}
