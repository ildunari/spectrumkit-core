import Foundation

// The per-band and per-series descriptors of a series table: replicate levels,
// Spearman's rank correlation, the endpoints and the coordinate spacing.

extension SeriesTable {
    /// Levels, trend and endpoints of one band from its cells, which are in ascending
    /// coordinate order.
    static func summarize(band: SeriesBand, cells: [(coordinate: Double, cell: SeriesCell)]) -> SeriesBandSummary {
        var levels: [SeriesLevel] = []
        var start = 0
        while start < cells.count {
            var end = start
            while end < cells.count && cells[end].coordinate == cells[start].coordinate { end += 1 }
            let values = cells[start..<end].compactMap(\.cell.value)
            if let stats = SummaryStatistics(values) {
                levels.append(SeriesLevel(
                    coordinate: cells[start].coordinate, count: stats.count, mean: stats.mean,
                    standardDeviation: stats.standardDeviation))
            }
            start = end
        }
        let measured = cells.filter { $0.cell.value != nil }.count
        let first = levels.first.map { SeriesEndpoint(coordinate: $0.coordinate, value: $0.mean, count: $0.count) }
        let last = levels.last.map { SeriesEndpoint(coordinate: $0.coordinate, value: $0.mean, count: $0.count) }
        let change: Double? = levels.count >= 2 ? levels[levels.count - 1].mean - levels[0].mean : nil
        return SeriesBandSummary(
            band: band.name, measuredCount: measured, notAssessedCount: cells.count - measured, levels: levels,
            trend: trend(levels), first: first, last: last, change: change)
    }

    /// Spearman's ρ between the level coordinates (all distinct) and their means.
    static func trend(_ levels: [SeriesLevel]) -> SeriesTrend {
        let n = levels.count
        guard n >= 3 else { return SeriesTrend(spearmanRho: nil, n: n, notAssessed: .tooFewCoordinates) }
        let means = levels.map(\.mean)
        guard let rho = spearman(levels.map(\.coordinate), means) else {
            return SeriesTrend(spearmanRho: nil, n: n, notAssessed: .noVariation)
        }
        return SeriesTrend(spearmanRho: rho, n: n, notAssessed: nil)
    }

    /// Pearson correlation of mid-ranks; nil when either variable has no spread.
    static func spearman(_ a: [Double], _ b: [Double]) -> Double? {
        let ra = ranks(a), rb = ranks(b)
        let n = Double(ra.count)
        let ma = ra.reduce(0, +) / n, mb = rb.reduce(0, +) / n
        var sab = 0.0, saa = 0.0, sbb = 0.0
        for (x, y) in zip(ra, rb) {
            sab += (x - ma) * (y - mb)
            saa += (x - ma) * (x - ma)
            sbb += (y - mb) * (y - mb)
        }
        guard saa > 0, sbb > 0 else { return nil }
        // Rounding can push an exact ±1 a hair past it.
        return min(max(sab / (saa * sbb).squareRoot(), -1), 1)
    }

    /// 1-based ranks; tied values share the mean of the ranks they span.
    static func ranks(_ values: [Double]) -> [Double] {
        let order = values.indices.sorted { values[$0] < values[$1] }
        var result = [Double](repeating: 0, count: values.count)
        var start = 0
        while start < order.count {
            var end = start
            while end + 1 < order.count && values[order[end + 1]] == values[order[start]] { end += 1 }
            let rank = Double(start + end) / 2 + 1
            for k in start...end { result[order[k]] = rank }
            start = end + 1
        }
        return result
    }

    /// Coordinates declared more than once, ascending.
    static func duplicateCoordinates(_ coordinates: [Double]) -> [Double] {
        var counts: [Double: Int] = [:]
        for coordinate in coordinates { counts[coordinate, default: 0] += 1 }
        return counts.filter { $0.value > 1 }.keys.sorted()
    }

    /// Steps between the distinct coordinates, and whether they are even: the largest
    /// and smallest step may differ by `tolerance` × the mean step.
    static func spacing(of coordinates: [Double], tolerance: Double) -> SeriesSpacing {
        let distinct = Array(Set(coordinates)).sorted()
        let steps = zip(distinct.dropFirst(), distinct).map { $0 - $1 }
        guard steps.count >= 2, let low = steps.min(), let high = steps.max() else {
            return SeriesSpacing(assessment: .notAssessed, steps: steps)
        }
        let mean = steps.reduce(0, +) / Double(steps.count)
        let allowed = (tolerance.isFinite ? max(tolerance, 0) : 0.01) * mean
        return SeriesSpacing(assessment: high - low <= allowed ? .uniform : .nonUniform, steps: steps)
    }
}
