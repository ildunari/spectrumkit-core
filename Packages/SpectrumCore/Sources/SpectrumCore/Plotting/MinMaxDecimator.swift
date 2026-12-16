import Foundation

/// Reduces a trace to at most four points per pixel column before drawing.
///
/// For each column it keeps the first, lowest, highest and last point (the "M4"
/// scheme), in their original order. A line through those points covers exactly the
/// same pixels as a line through every point, so narrow peaks never disappear, and a
/// 50 000-point trace draws as fast as a few-thousand-point one. The full arrays stay
/// untouched for readouts and export.
public enum MinMaxDecimator {
    /// Returns the points to draw for the visible `xRange`, spread over `columns`
    /// pixel columns. One point just outside each edge is included so the line runs
    /// to the edge of the plot. When there are already few points, they are returned
    /// unchanged. Pass `order` when it is already known to skip detecting it.
    public static func decimate(
        x: [Double],
        y: [Double],
        xRange: ClosedRange<Double>,
        columns: Int,
        order: SampleOrder? = nil
    ) -> [PlotPoint] {
        let count = min(x.count, y.count)
        guard count > 0 else { return [] }

        let indices = visibleIndices(x: x, count: count, xRange: xRange, order: order ?? SampleOrder.detect(x, count: count))
        guard !indices.isEmpty else { return [] }

        let span = xRange.upperBound - xRange.lowerBound
        if columns <= 0 || span <= 0 || indices.count <= columns * 4 {
            return indices.map { PlotPoint(x: x[$0], y: y[$0]) }
        }

        var result: [PlotPoint] = []
        result.reserveCapacity(columns * 4 + 8)
        let scale = Double(columns) / span

        var bucket = Int.min
        var first = 0, last = 0, low = 0, high = 0

        func flush() {
            // Emit the bucket's distinct extreme points in index order. Sorted with a
            // five-compare network instead of an array, since this runs once per
            // pixel column per trace on every frame.
            var a = first, b = low, c = high, d = last
            if a > b { swap(&a, &b) }
            if c > d { swap(&c, &d) }
            if a > c { swap(&a, &c) }
            if b > d { swap(&b, &d) }
            if b > c { swap(&b, &c) }
            result.append(PlotPoint(x: x[a], y: y[a]))
            if b != a { result.append(PlotPoint(x: x[b], y: y[b])) }
            if c != b { result.append(PlotPoint(x: x[c], y: y[c])) }
            if d != c { result.append(PlotPoint(x: x[d], y: y[d])) }
        }

        for i in indices {
            // Points outside the range land in buckets -1 and `columns`, so the edge
            // neighbours are kept as they are.
            let raw = ((x[i] - xRange.lowerBound) * scale).rounded(.down)
            let column = Int(min(max(raw, -1), Double(columns)))
            if column != bucket {
                if bucket != Int.min { flush() }
                bucket = column
                first = i; last = i; low = i; high = i
            } else {
                last = i
                if y[i] < y[low] { low = i }
                if y[i] > y[high] { high = i }
            }
        }
        flush()
        return result
    }

    /// The edges of a shaded band (a mean ± spread) for the visible `xRange`, at most
    /// one point per edge per pixel column: the band's highest upper and lowest lower
    /// value in each column, so the shading never looks narrower than the data. Fill
    /// the polygon `upper` followed by `lower` reversed. Few points come back as they are.
    public static func envelope(
        x: [Double],
        lower: [Double],
        upper: [Double],
        xRange: ClosedRange<Double>,
        columns: Int,
        order: SampleOrder? = nil
    ) -> (upper: [PlotPoint], lower: [PlotPoint]) {
        let count = min(x.count, lower.count, upper.count)
        guard count > 0 else { return ([], []) }
        let indices = visibleIndices(x: x, count: count, xRange: xRange, order: order ?? SampleOrder.detect(x, count: count))
        guard !indices.isEmpty else { return ([], []) }

        let span = xRange.upperBound - xRange.lowerBound
        if columns <= 0 || span <= 0 || indices.count <= columns * 2 {
            return (indices.map { PlotPoint(x: x[$0], y: upper[$0]) }, indices.map { PlotPoint(x: x[$0], y: lower[$0]) })
        }
        var top: [PlotPoint] = []
        var bottom: [PlotPoint] = []
        top.reserveCapacity(columns + 2)
        bottom.reserveCapacity(columns + 2)
        let scale = Double(columns) / span
        var bucket = Int.min
        var xSum = 0.0, n = 0.0, high = -Double.infinity, low = Double.infinity
        func flush() {
            let xMean = xSum / n
            top.append(PlotPoint(x: xMean, y: high))
            bottom.append(PlotPoint(x: xMean, y: low))
        }
        for i in indices {
            let raw = ((x[i] - xRange.lowerBound) * scale).rounded(.down)
            let column = Int(min(max(raw, -1), Double(columns)))
            if column != bucket {
                if bucket != Int.min { flush() }
                bucket = column
                xSum = 0; n = 0; high = -Double.infinity; low = Double.infinity
            }
            xSum += x[i]
            n += 1
            high = max(high, upper[i])
            low = min(low, lower[i])
        }
        flush()
        return (top, bottom)
    }

    /// Indices worth drawing: the points inside `xRange` plus one neighbour on each
    /// side. Uses binary search when x is sorted (either direction). Returns an empty
    /// range when a sorted trace lies completely outside `xRange`.
    static func visibleIndices(x: [Double], count: Int, xRange: ClosedRange<Double>, order: SampleOrder) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        switch order {
        case .ascending:
            let start = firstIndex(in: x, count: count) { $0 >= xRange.lowerBound }
            let end = firstIndex(in: x, count: count) { $0 > xRange.upperBound }
            guard start < count, end > 0 else { return 0..<0 }
            return max(start - 1, 0)..<min(end + 1, count)
        case .descending:
            let start = firstIndex(in: x, count: count) { $0 <= xRange.upperBound }
            let end = firstIndex(in: x, count: count) { $0 < xRange.lowerBound }
            guard start < count, end > 0 else { return 0..<0 }
            return max(start - 1, 0)..<min(end + 1, count)
        case .unordered:
            return 0..<count
        }
    }

    /// The run of samples whose x lies inside `xRange`, found by binary search, without
    /// the edge neighbours `visibleIndices` adds; empty when none does. Nil for
    /// unordered x, where the samples inside need not be one run.
    public static func insideIndices(x: [Double], xRange: ClosedRange<Double>, order: SampleOrder) -> Range<Int>? {
        let count = x.count
        switch order {
        case .ascending:
            let start = firstIndex(in: x, count: count) { $0 >= xRange.lowerBound }
            let end = firstIndex(in: x, count: count) { $0 > xRange.upperBound }
            return start..<max(start, end)
        case .descending:
            let start = firstIndex(in: x, count: count) { $0 <= xRange.upperBound }
            let end = firstIndex(in: x, count: count) { $0 < xRange.lowerBound }
            return start..<max(start, end)
        case .unordered:
            return nil
        }
    }

    /// Binary search for the first index where `predicate` becomes true; the predicate
    /// must be false then true along the array.
    private static func firstIndex(in x: [Double], count: Int, where predicate: (Double) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if predicate(x[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}
