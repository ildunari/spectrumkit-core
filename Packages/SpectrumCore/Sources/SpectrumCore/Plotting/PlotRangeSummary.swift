import Foundation

/// Exact finite extrema for repeated visible-range fits. Construction is linear;
/// each query reads at most two 128-point boundaries and O(log n) block summaries.
/// Original arrays remain copy-on-write shared, and the index uses O(n / 128) space.
/// Includes the same edge neighbours as `MinMaxDecimator`, preserving stacked fits.
public struct PlotRangeSummary: Sendable {
    static let blockSize = 128
    private let y: [Double]
    private let lower: [Double]
    private let upper: [Double]
    private let leafCount: Int
    private let lows: [Double]
    private let highs: [Double]

    public init(y: [Double], lower: [Double] = [], upper: [Double] = []) {
        self.y = y
        self.lower = lower
        self.upper = upper
        let blocks = (y.count + Self.blockSize - 1) / Self.blockSize
        var leaves = 1
        while leaves < blocks { leaves *= 2 }
        leafCount = leaves
        var lows = [Double](repeating: .infinity, count: leaves * 2)
        var highs = [Double](repeating: -.infinity, count: leaves * 2)
        for values in [y, lower, upper] {
            for index in 0..<min(y.count, values.count) {
                let leaf = leaves + index / Self.blockSize
                let value = values[index]
                guard value.isFinite else { continue }
                lows[leaf] = min(lows[leaf], value)
                highs[leaf] = max(highs[leaf], value)
            }
        }
        if leaves > 1 {
            for index in stride(from: leaves - 1, through: 1, by: -1) {
                lows[index] = min(lows[index * 2], lows[index * 2 + 1])
                highs[index] = max(highs[index * 2], highs[index * 2 + 1])
            }
        }
        self.lows = lows
        self.highs = highs
    }

    public func extent(x: [Double], in window: ClosedRange<Double>, order: SampleOrder) -> ClosedRange<Double>? {
        let indices = MinMaxDecimator.visibleIndices(x: x, count: min(x.count, y.count), xRange: window, order: order)
        return extent(in: indices)
    }

    func extent(in indices: Range<Int>) -> ClosedRange<Double>? {
        guard !indices.isEmpty else { return nil }
        var low = Double.infinity, high = -Double.infinity
        func take(_ value: Double) {
            guard value.isFinite else { return }
            low = min(low, value)
            high = max(high, value)
        }
        func takeSample(_ index: Int) {
            take(y[index])
            if index < lower.count { take(lower[index]) }
            if index < upper.count { take(upper[index]) }
        }
        var first = indices.lowerBound, end = indices.upperBound
        while first < end && first % Self.blockSize != 0 { takeSample(first); first += 1 }
        while first < end && end % Self.blockSize != 0 { end -= 1; takeSample(end) }
        first = first / Self.blockSize + leafCount
        end = end / Self.blockSize + leafCount
        while first < end {
            if first % 2 == 1 {
                low = min(low, lows[first]); high = max(high, highs[first]); first += 1
            }
            if end % 2 == 1 {
                end -= 1; low = min(low, lows[end]); high = max(high, highs[end])
            }
            first /= 2
            end /= 2
        }
        return PlotYExtent.range(low, high)
    }
}
