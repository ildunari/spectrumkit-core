import Foundation

/// How a moving average weighs the points in its window.
public enum MovingAverageWeighting: String, Sendable, Hashable, Codable, CaseIterable {
    /// Every point counts equally.
    case rectangular
    /// Weight falls linearly with distance: the centre gets `h + 1`, the window ends get 1.
    case triangular
}

/// How a moving average or Savitzky–Golay smoothing treats the first and last
/// `window/2` points. The raw values are written to `project.json`; never rename one.
public enum SmoothingEnds: String, Sendable, Hashable, Codable, CaseIterable {
    /// Mirror the values past the ends (index −1 reads index 1), as Spectragryph does.
    case mirror
    /// Use only the points that exist. A moving average truncates its window and
    /// renormalises the weights; Savitzky–Golay evaluates the polynomial fitted to the
    /// first or last full window at each end point (SciPy's `mode="interp"`).
    /// SpectrumKit smoothed this way before PR #63, and version-1 steps replay with it.
    case truncate
}

public enum SmoothingMethod: Sendable, Hashable, Codable {
    /// Average of the `window` points around each point (odd, at least 3).
    /// By default the values are mirrored past the ends, as Spectragryph does.
    case movingAverage(window: Int, weighting: MovingAverageWeighting = .rectangular, ends: SmoothingEnds = .mirror)
    /// Least-squares polynomial of `polynomialOrder` over `window` points (odd, at least 3).
    /// Works in point index, so it treats points as evenly spaced. By default the
    /// values are mirrored past the ends, as Spectragryph does.
    case savitzkyGolay(window: Int, polynomialOrder: Int, ends: SmoothingEnds = .mirror)
    /// Spectragryph's percentile filter: the value at `percent` (0 to 100) of the
    /// `window` points around each point (odd, at least 3), values mirrored past the
    /// ends. 0 is a rolling minimum, 50 a median, 100 a maximum.
    case percentile(window: Int, percent: Double)
    /// Spectragryph's one-click Simple Smooth: a quadratic Savitzky–Golay over 5 x-axis
    /// units (5 cm⁻¹ on wavenumbers) either side of each point
    /// (``Spectrum/spectragryphSmoothingHalfWidth``), mirrored ends. Works in point index, so uneven x spacing is rejected.
    case simple
}

extension Spectrum {
    public func smoothed(_ method: SmoothingMethod) throws(ProcessingError) -> Spectrum {
        switch method {
        case let .movingAverage(window, weighting, ends):
            guard window >= 3, window % 2 == 1 else {
                throw .invalidParameter("window must be an odd number of points, at least 3")
            }
            try requirePoints(window)
            try requireMonotonicX()
            let halfWidth = window / 2
            return try derived(yValues: ends == .mirror
                ? Self.movingAverage(yValues, halfWidth: halfWidth, weighting: weighting)
                : Self.truncatedMovingAverage(yValues, halfWidth: halfWidth, weighting: weighting))
        case let .savitzkyGolay(window, polynomialOrder, ends):
            try requirePoints(window)
            try requireMonotonicX()
            return try derived(yValues: SavitzkyGolay.apply(
                yValues, window: window, polynomialOrder: polynomialOrder, derivative: 0,
                ends: ends == .mirror ? .mirror : .interpolate))
        case let .percentile(window, percent):
            guard window >= 3, window % 2 == 1 else {
                throw .invalidParameter("window must be an odd number of points, at least 3")
            }
            guard (0...100).contains(percent) else {
                throw .invalidParameter("percentile must be between 0 and 100")
            }
            try requirePoints(window)
            try requireMonotonicX()
            return try derived(yValues: Self.percentileFilter(yValues, halfWidth: window / 2, percent: percent))
        case .simple:
            try requireUniformSpacing()
            let window = try spectragryphSmoothingWindow()
            return try derived(yValues: SavitzkyGolay.apply(
                yValues, window: window, polynomialOrder: 2, derivative: 0, ends: .mirror))
        }
    }

    /// Weighted moving average with mirrored ends (index −1 reads index 1). Matches
    /// Spectragryph 1.2.16.1's Smoothing > Moving average (rectangular and triangular).
    static func movingAverage(_ values: [Double], halfWidth h: Int, weighting: MovingAverageWeighting) -> [Double] {
        if weighting == .rectangular {
            return mirroredMovingAverage(values, halfWidth: h)
        }
        let n = values.count
        guard n > 1 else { return values }
        let total = Double((h + 1) * (h + 1))
        return (0..<n).map { i in
            var sum = 0.0
            for k in -h...h {
                sum += Double(h + 1 - abs(k)) * values[mirroredIndex(i + k, count: n)]
            }
            return sum / total
        }
    }

    /// Weighted moving average whose window is truncated to the points that exist,
    /// with the weights renormalised (``SmoothingEnds/truncate``).
    static func truncatedMovingAverage(_ values: [Double], halfWidth h: Int, weighting: MovingAverageWeighting) -> [Double] {
        if weighting == .rectangular {
            return truncatedMovingAverage(values, halfWidth: h)
        }
        let n = values.count
        return (0..<n).map { i in
            var sum = 0.0
            var weights = 0.0
            for j in max(0, i - h)...min(n - 1, i + h) {
                let weight = Double(h + 1 - abs(j - i))
                sum += weight * values[j]
                weights += weight
            }
            return sum / weights
        }
    }

    /// Index into `0..<count` with values reflected past the ends (no repeated end
    /// point), bouncing back and forth for offsets wider than the array.
    static func mirroredIndex(_ i: Int, count n: Int) -> Int {
        guard n > 1 else { return 0 }
        let period = 2 * (n - 1)
        var j = abs(i) % period
        if j >= n { j = period - j }
        return j
    }
}
