import Foundation

/// The y ranges the plot fits its view to. Every function returns nil instead of a
/// range when there is nothing finite to fit, because a `ClosedRange` built from
/// empty extrema (`+∞...−∞`) or NaN traps.
public enum PlotYExtent {
    /// Lowest and highest finite value, shifted by `shift`; nil when none is finite.
    public static func of(_ values: [Double], shift: Double = 0) -> ClosedRange<Double>? {
        var low = Double.infinity, high = -Double.infinity
        for value in values where value.isFinite {
            low = min(low, value)
            high = max(high, value)
        }
        return range(low + shift, high + shift)
    }

    /// Lowest and highest finite value as drawn through `transform`.
    public static func of(_ values: [Double], transform: TraceTransform) -> ClosedRange<Double>? {
        of(values).map(transform.yRange)
    }

    /// The y extent of a trace over the visible x `window`: every sample inside it,
    /// plus the interpolated values at the window's edges when the data spans them
    /// (for unordered data, wherever a drawn segment spans an edge), so a window
    /// narrower than the sample spacing still has a curve to fit. Nil
    /// when the trace has no data in the window.
    public static func visible(x: [Double], y: [Double], order: SampleOrder, in window: ClosedRange<Double>, shift: Double = 0) -> ClosedRange<Double>? {
        var low = Double.infinity, high = -Double.infinity
        func take(_ value: Double) {
            guard value.isFinite else { return }
            low = min(low, value)
            high = max(high, value)
        }
        for (xi, yi) in zip(x, y) where window.contains(xi) { take(yi) }
        if order == .unordered {
            // The line is drawn in stored order, so any segment can cross the window
            // even when no sample lies inside it (x [0, 2, 1] against 1.4...1.6).
            segmentEdgeValues(x: x, y: y, in: window).forEach(take)
        } else {
            for edge in [window.lowerBound, window.upperBound] {
                if let value = SpectrumSampling.value(atX: edge, x: x, y: y, order: order) { take(value) }
            }
        }
        return range(low + shift, high + shift)
    }

    /// ``visible(x:y:order:in:shift:)`` for a trace drawn through `transform`: the
    /// data under the axis `window`, as drawn.
    public static func visible(x: [Double], y: [Double], order: SampleOrder, in window: ClosedRange<Double>, transform: TraceTransform) -> ClosedRange<Double>? {
        visible(x: x, y: y, order: order, in: transform.dataXRange(in: window)).map(transform.yRange)
    }

    /// The interpolated value at each window edge for every consecutive-sample segment
    /// that spans that edge, in stored order. A segment lying inside the window has
    /// both endpoints inside it, so its samples already cover it.
    static func segmentEdgeValues(x: [Double], y: [Double], in window: ClosedRange<Double>) -> [Double] {
        let count = min(x.count, y.count)
        guard count > 1 else { return [] }
        var values: [Double] = []
        for i in 0..<(count - 1) {
            let x0 = x[i], x1 = x[i + 1], y0 = y[i], y1 = y[i + 1]
            guard x0.isFinite, x1.isFinite, y0.isFinite, y1.isFinite, x0 != x1 else { continue }
            for edge in [window.lowerBound, window.upperBound] where min(x0, x1) <= edge && edge <= max(x0, x1) {
                values.append(y0 + (y1 - y0) * (edge - x0) / (x1 - x0))
            }
        }
        return values
    }

    /// The smallest range covering both; nil only when both are nil.
    public static func union(_ a: ClosedRange<Double>?, _ b: ClosedRange<Double>?) -> ClosedRange<Double>? {
        guard let a else { return b }
        guard let b else { return a }
        return min(a.lowerBound, b.lowerBound)...max(a.upperBound, b.upperBound)
    }

    /// `current` grown to take in `needed` plus 5 % of the result's span on each side
    /// that grew; nil when `needed` already fits, or either range is not finite.
    public static func widened(_ current: ClosedRange<Double>, toInclude needed: ClosedRange<Double>) -> ClosedRange<Double>? {
        guard current.lowerBound.isFinite, current.upperBound.isFinite,
              needed.lowerBound.isFinite, needed.upperBound.isFinite,
              needed.lowerBound < current.lowerBound || needed.upperBound > current.upperBound else { return nil }
        let low = min(current.lowerBound, needed.lowerBound)
        let high = max(current.upperBound, needed.upperBound)
        let pad = (high - low) * 0.05
        let lower = needed.lowerBound < current.lowerBound ? low - pad : low
        let upper = needed.upperBound > current.upperBound ? high + pad : high
        return range(lower, upper) ?? (low...high)
    }

    /// `low...high` when both are finite and ordered, else nil.
    static func range(_ low: Double, _ high: Double) -> ClosedRange<Double>? {
        guard low.isFinite, high.isFinite, low <= high else { return nil }
        return low...high
    }
}
