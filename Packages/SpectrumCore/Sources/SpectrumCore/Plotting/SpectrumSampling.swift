import Foundation

/// Reads a spectrum's value at an arbitrary x, for the hover readout.
public enum SpectrumSampling {
    /// The y value at `x`, linearly interpolated between the two nearest samples.
    /// At a sample's own x it returns that sample's y exactly. Returns nil outside
    /// the data's x range. Pass `order` when it is already known to skip detecting it.
    ///
    /// Only the first `min(x.count, y.count)` points are read. Unordered samples are
    /// treated as if sorted by x: the result interpolates between the closest sample
    /// at or below `x` and the closest at or above it, and where x repeats the first
    /// stored point wins. That costs one pass over the points per call.
    public static func value(atX target: Double, x: [Double], y: [Double], order: SampleOrder? = nil) -> Double? {
        let count = min(x.count, y.count)
        guard count > 0 else { return nil }
        if count == 1 { return x[0] == target ? y[0] : nil }

        switch order ?? SampleOrder.detect(x, count: count) {
        case .ascending, .descending:
            let ascending = x[count - 1] >= x[0]
            let lowest = ascending ? x[0] : x[count - 1]
            let highest = ascending ? x[count - 1] : x[0]
            guard target >= lowest, target <= highest else { return nil }

            // First index at or past the target along the array's own direction.
            var low = 0, high = count - 1
            while low < high {
                let mid = (low + high) / 2
                let reached = ascending ? x[mid] >= target : x[mid] <= target
                if reached { high = mid } else { low = mid + 1 }
            }
            if x[low] == target || low == 0 { return y[low] }
            let x0 = x[low - 1], x1 = x[low]
            let t = (target - x0) / (x1 - x0)
            return y[low - 1] + t * (y[low] - y[low - 1])
        case .unordered:
            return unorderedValue(atX: target, x: x, y: y, count: count)
        }
    }

    /// Interpolation for unordered points without sorting them: one pass finds the
    /// bracketing samples. Strict comparisons keep the first of any repeated x.
    private static func unorderedValue(atX target: Double, x: [Double], y: [Double], count: Int) -> Double? {
        var below: Int?
        var above: Int?
        for i in 0..<count {
            let xi = x[i]
            if xi == target { return y[i] }
            if xi < target, below.map({ xi > x[$0] }) ?? true { below = i }
            if xi > target, above.map({ xi < x[$0] }) ?? true { above = i }
        }
        guard let below, let above else { return nil }
        let t = (target - x[below]) / (x[above] - x[below])
        return y[below] + t * (y[above] - y[below])
    }

    /// Index of the sample whose x is closest to `target`. Uses binary search when
    /// x is sorted.
    public static func nearestIndex(toX target: Double, x: [Double], order: SampleOrder? = nil) -> Int? {
        guard !x.isEmpty else { return nil }
        let order = order ?? SampleOrder.detect(x)
        if order != .unordered {
            let ascending = order == .ascending
            var low = 0, high = x.count
            while low < high {
                let mid = (low + high) / 2
                if ascending ? x[mid] < target : x[mid] > target { low = mid + 1 } else { high = mid }
            }
            // `low` is the first sample at or past the target; its predecessor may be closer.
            if low == x.count { return x.count - 1 }
            if low > 0, abs(x[low - 1] - target) <= abs(x[low] - target) { return low - 1 }
            return low
        }
        var best = 0
        var bestDistance = abs(x[0] - target)
        for i in 1..<x.count {
            let distance = abs(x[i] - target)
            if distance < bestDistance {
                best = i
                bestDistance = distance
            }
        }
        return best
    }
}

/// Layout helpers for the Stacked and Offset arrangements.
public enum PlotStacking {
    /// The panel height ``panelFrames(count:in:gap:minimumHeight:)`` narrows the
    /// gaps to keep, in points.
    public static let minimumPanelHeight = 24.0

    /// Splits `frame` into `count` equal panels from top to bottom with up to `gap`
    /// points between them. Panel 0 is at the top, and the panels always fill the
    /// frame exactly, never past its bottom.
    ///
    /// With many panels the gaps narrow first, down to none, so each panel keeps
    /// `minimumHeight`. When even gapless panels would be shorter than that, they
    /// split the frame evenly and are thinner than the minimum, but every one
    /// still has a height and lies inside the frame.
    public static func panelFrames(count: Int, in frame: PlotRect, gap: Double, minimumHeight: Double = minimumPanelHeight) -> [PlotRect] {
        guard count > 0 else { return [] }
        let available = max(frame.height, 0)
        let gaps = Double(count - 1)
        var spacing = max(gap, 0)
        if gaps > 0, (available - spacing * gaps) / Double(count) < minimumHeight {
            spacing = min(spacing, max((available - minimumHeight * Double(count)) / gaps, 0))
        }
        let height = (available - spacing * gaps) / Double(count)
        return (0..<count).map { index in
            PlotRect(x: frame.x, y: frame.y + Double(index) * (height + spacing), width: frame.width, height: height)
        }
    }

    /// Vertical shifts for the Offset arrangement: trace `i` moves up by `i × step`,
    /// where `step` is `fraction` of the largest trace's y span. Trace 0 stays put.
    public static func offsets(forYSpans spans: [Double], fraction: Double) -> [Double] {
        let step = (spans.max() ?? 0) * fraction
        return spans.indices.map { Double($0) * step }
    }
}
