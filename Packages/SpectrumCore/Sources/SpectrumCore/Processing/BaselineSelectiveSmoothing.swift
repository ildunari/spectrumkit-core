import Foundation

/// The window each point of a baseline-selective smoothing gets, and the y range
/// those windows were mapped over (``Spectrum/baselineSelectivePlan(_:)``).
public struct BaselineSelectivePlan: Sendable, Hashable {
    /// The y range the window is mapped over, the step's own or the automatic one.
    public var yRange: ClosedRange<Double>
    /// Whether `yRange` came from the guide curve's percentiles.
    public var isAutomatic: Bool
    /// The Savitzky–Golay window of each point, in points (odd).
    public var windows: [Int]
}

extension Spectrum {
    /// Baseline-selective smoothing (``BaselineSelectiveSmoothParameters``): a
    /// Savitzky–Golay smoothing whose window grows from `minWindowPoints` at the top
    /// of the y range to `maxWindowPoints` at its bottom.
    ///
    /// For each point i, with h_min = (minWindowPoints − 1)/2, h_max = (maxWindowPoints − 1)/2
    /// and γ = `gradient`:
    ///
    /// 1. g = the Savitzky–Golay smoothing of y with `minWindowPoints` (the guide
    ///    curve), so noise does not make the window jump from point to point;
    /// 2. the y range is `yRange`, or the 10th to 90th percentile of g;
    /// 3. t_i = clamp((y_high − g_i)/(y_high − y_low), 0, 1)^γ, 1 on the baseline and 0
    ///    on the peaks;
    /// 4. h_i = h_min + round((h_max − h_min) · t_i), halves rounded away from zero;
    /// 5. the result at i is the Savitzky–Golay value of y at i with window 2h_i + 1
    ///    and `polynomialOrder`, values mirrored past the ends as in Savitzky–Golay
    ///    smoothing.
    ///
    /// When the y range is empty (a flat guide curve) every point gets the largest
    /// window. Like Savitzky–Golay smoothing it works in point index.
    public func smoothedBaselineSelective(_ parameters: BaselineSelectiveSmoothParameters) throws(ProcessingError) -> Spectrum {
        if parameters.replaysVersion1 {
            return try smoothedBaselineSelectiveStored(parameters)
        }
        if yUnit == .reflectancePercent {
            throw .incompatibleUnits(
                "baseline-selective smoothing assumes bands point up from a low baseline, and %R bands are dips; "
                    + "convert to absorbance (log 1/R) or Kubelka–Munk first")
        }
        return try inAbsorbance { spectrum throws(ProcessingError) in
            try spectrum.smoothedBaselineSelectiveStored(parameters)
        }
    }

    /// The y range and per-point windows ``smoothedBaselineSelective(_:)`` uses, for
    /// the inspector's readout and the plot's markers. For v2 steps on `%T`, `yRange`
    /// and the guide curve are measured in absorbance.
    public func baselineSelectivePlan(_ parameters: BaselineSelectiveSmoothParameters) throws(ProcessingError) -> BaselineSelectivePlan {
        if parameters.replaysVersion1 {
            return try baselineSelectivePlanStored(parameters)
        }
        if yUnit == .reflectancePercent {
            throw .incompatibleUnits(
                "baseline-selective smoothing assumes bands point up from a low baseline, and %R bands are dips; "
                    + "convert to absorbance (log 1/R) or Kubelka–Munk first")
        }
        guard yUnit == .transmittancePercent else {
            return try baselineSelectivePlanStored(parameters)
        }
        return try absorbanceForProcessing().baselineSelectivePlanStored(parameters)
    }

    private func smoothedBaselineSelectiveStored(_ parameters: BaselineSelectiveSmoothParameters) throws(ProcessingError) -> Spectrum {
        let plan = try baselineSelectivePlanStored(parameters)
        let n = pointCount
        var weights: [Int: [Double]] = [:]
        var result = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let window = plan.windows[i]
            let centre: [Double]
            if let cached = weights[window] {
                centre = cached
            } else {
                centre = try SavitzkyGolay.coefficients(window: window, polynomialOrder: parameters.polynomialOrder)
                weights[window] = centre
            }
            let half = window / 2
            var sum = 0.0
            for j in 0..<window {
                sum += centre[j] * yValues[Self.mirroredIndex(i - half + j, count: n)]
            }
            result[i] = sum
        }
        return try derived(yValues: result)
    }

    private func baselineSelectivePlanStored(_ parameters: BaselineSelectiveSmoothParameters) throws(ProcessingError) -> BaselineSelectivePlan {
        let minimum = parameters.minWindowPoints, maximum = parameters.maxWindowPoints
        for window in [minimum, maximum] {
            guard window >= 3, window % 2 == 1 else {
                throw .invalidParameter("windows must be odd numbers of points, at least 3")
            }
        }
        guard minimum <= maximum else {
            throw .invalidParameter("the smallest window cannot be larger than the largest")
        }
        guard parameters.polynomialOrder >= 0, parameters.polynomialOrder < minimum else {
            throw .invalidParameter("the polynomial order must be below the smallest window")
        }
        guard parameters.gradient.isFinite, parameters.gradient > 0 else {
            throw .invalidParameter("the gradient must be a number above 0")
        }
        try requirePoints(maximum)
        try requireMonotonicX()

        let guide = try SavitzkyGolay.apply(
            yValues, window: minimum, polynomialOrder: parameters.polynomialOrder, derivative: 0, ends: .mirror)
        let range: ClosedRange<Double>
        if let chosen = parameters.yRange {
            guard chosen.lowerBound.isFinite, chosen.upperBound.isFinite else {
                throw .invalidParameter("the y range must be finite numbers")
            }
            range = chosen
        } else {
            let sorted = guide.sorted()
            let percentiles = BaselineSelectiveSmoothParameters.automaticPercentiles
            range = Self.percentile(sorted, percentiles.lowerBound)...Self.percentile(sorted, percentiles.upperBound)
        }

        let lowHalf = minimum / 2, highHalf = maximum / 2
        let span = range.upperBound - range.lowerBound
        let windows = guide.map { g -> Int in
            let t: Double
            if span > 0 {
                t = pow(min(max((range.upperBound - g) / span, 0), 1), parameters.gradient)
            } else {
                t = 1
            }
            let half = lowHalf + Int((Double(highHalf - lowHalf) * t).rounded(.toNearestOrAwayFromZero))
            return 2 * half + 1
        }
        return BaselineSelectivePlan(yRange: range, isAutomatic: parameters.yRange == nil, windows: windows)
    }

    /// The value at `percent` of `sorted`, interpolated between ranks counted from 0
    /// (rank = percent/100 × (count − 1)), as NumPy's default percentile.
    static func percentile(_ sorted: [Double], _ percent: Double) -> Double {
        guard sorted.count > 1 else { return sorted.first ?? 0 }
        let rank = percent / 100 * Double(sorted.count - 1)
        let lower = Int(rank.rounded(.down))
        let upper = min(lower + 1, sorted.count - 1)
        let fraction = rank - Double(lower)
        return sorted[lower] + fraction * (sorted[upper] - sorted[lower])
    }
}
