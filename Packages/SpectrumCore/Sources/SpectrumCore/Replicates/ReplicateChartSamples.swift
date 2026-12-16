import Foundation

// The mean spectrum and its band thinned for a chart (the batch sheet's
// Replicates view), keeping what a uniform stride would drop.

extension ReplicateSpectrumStatistics {
    /// One point of the mean spectrum with its band's edges.
    public struct ChartSample: Sendable, Hashable {
        /// Index into ``ReplicateSpectrumStatistics/mean``'s values.
        public var index: Int
        public var x: Double
        public var mean: Double
        public var lower: Double
        public var upper: Double
    }

    /// The mean and `band` at a few points per chart column, for a chart that would
    /// look the same but redraw slower with every point.
    ///
    /// The points are split into `columns` runs along x, as ``MinMaxDecimator``
    /// does, and each run keeps its first and last point, the mean's lowest and
    /// highest, the lower edge's lowest and the upper edge's highest, in their
    /// original order (at most six). So a narrow peak, the widest spread and both
    /// ends of the spectrum always survive. Spectra already short enough come back
    /// whole.
    public func chartSamples(_ band: ReplicateBand, columns: Int = 300) -> [ChartSample] {
        let x = mean.xValues, y = mean.yValues
        let edges = bounds(band)
        let count = min(x.count, y.count, edges.lower.count, edges.upper.count)
        func sample(_ i: Int) -> ChartSample {
            ChartSample(index: i, x: x[i], mean: y[i], lower: edges.lower[i], upper: edges.upper[i])
        }
        let finiteX = x.prefix(count).filter(\.isFinite)
        guard columns > 0, count > columns * 6, let low = finiteX.min(), let high = finiteX.max(), high > low else {
            return (0..<count).map(sample)
        }
        let scale = Double(columns) / (high - low)
        var picked: [ChartSample] = []
        picked.reserveCapacity(columns * 6 + 6)
        var bucket = Int.min
        var first = 0, last = 0, meanLow = 0, meanHigh = 0, edgeLow = 0, edgeHigh = 0

        func flush() {
            for i in Set([first, meanLow, meanHigh, edgeLow, edgeHigh, last]).sorted() {
                picked.append(sample(i))
            }
        }

        for i in 0..<count {
            let raw = ((x[i] - low) * scale).rounded(.down)
            let column = raw.isFinite ? Int(min(max(raw, 0), Double(columns))) : bucket
            if column != bucket {
                if bucket != Int.min { flush() }
                bucket = column
                first = i; last = i; meanLow = i; meanHigh = i; edgeLow = i; edgeHigh = i
            } else {
                last = i
                if y[i] < y[meanLow] { meanLow = i }
                if y[i] > y[meanHigh] { meanHigh = i }
                if edges.lower[i] < edges.lower[edgeLow] { edgeLow = i }
                if edges.upper[i] > edges.upper[edgeHigh] { edgeHigh = i }
            }
        }
        flush()
        return picked
    }

    /// The lowest to highest value of the mean and `band` over every point, not
    /// just the charted ones; nil without a finite value.
    public func chartYExtent(_ band: ReplicateBand) -> ClosedRange<Double>? {
        let edges = bounds(band)
        let values = (edges.lower + edges.upper + mean.yValues).filter(\.isFinite)
        guard let low = values.min(), let high = values.max() else { return nil }
        return low...high
    }
}
