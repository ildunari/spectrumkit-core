import Foundation

/// The query-minus-reference residual behind `ResidualSummary`: where the shapes
/// differ once the reference is scaled and offset to the query.
enum ResidualAnalysis {
    /// Nil when the pair shares no usable grid (the same cases `ReferenceSearch`
    /// cannot score), when either spectrum is in arbitrary intensity (its values
    /// are not absorbance, so an absorbance residual would mislabel them), or when
    /// fewer than `ReferenceSearch.minimumPoints` points remain outside the
    /// excluded ranges.
    static func summary(
        _ query: SpectralSimilarity.Sampled,
        _ reference: SpectralSimilarity.Sampled,
        options: ReferenceSearchOptions,
        regions: Int
    ) -> ResidualSummary? {
        guard !query.isArbitrary, !reference.isArbitrary,
              let pair = SpectralSimilarity.pairedAbsorbance(
                  query, reference, points: options.points, minimumOverlap: options.minimumOverlap, within: options.range
              ) else { return nil }
        let excluded = options.excludedRanges
        let kept = pair.wavenumbers.indices.filter { i in !excluded.contains { $0.contains(pair.wavenumbers[i]) } }
        guard kept.count >= ReferenceSearch.minimumPoints else { return nil }
        let x = kept.map { pair.wavenumbers[$0] }
        let q = kept.map { pair.a[$0] }
        let r = kept.map { pair.b[$0] }

        // Least squares q ≈ offset + scale · r; a negative scale would turn the
        // reference upside down, so it is held at 0 (the reference explains nothing).
        let n = Double(q.count)
        let meanQ = q.reduce(0, +) / n, meanR = r.reduce(0, +) / n
        var sqr = 0.0, srr = 0.0, sqq = 0.0
        for (vq, vr) in zip(q, r) {
            sqr += (vq - meanQ) * (vr - meanR)
            srr += (vr - meanR) * (vr - meanR)
            sqq += (vq - meanQ) * (vq - meanQ)
        }
        let scale = srr > 0 ? max(sqr / srr, 0) : 0
        let offset = meanQ - scale * meanR
        let residual = zip(q, r).map { $0 - (offset + scale * $1) }
        let rms = (residual.reduce(0) { $0 + $1 * $1 } / n).squareRoot()
        let deviation = (sqq / n).squareRoot()
        let span = (q.max() ?? 0) - (q.min() ?? 0)
        let threshold = max(2 * rms, 0.05 * span)
        let step = (pair.overlap.upperBound - pair.overlap.lowerBound) / Double(max(options.points - 1, 1))

        // Runs of neighbouring grid points beyond the threshold with one sign. A gap
        // in the grid (an excluded range, or points one spectrum cannot read) ends a run.
        var excess: [ResidualRegion] = [], lack: [ResidualRegion] = []
        var start: Int?
        func close(_ end: Int) {
            guard let first = start else { return }
            start = nil
            let run = first...end
            let peakIndex = run.max { abs(residual[$0]) < abs(residual[$1]) } ?? first
            let region = ResidualRegion(
                range: x[first]...x[end], peak: x[peakIndex], peakResidual: residual[peakIndex],
                area: run.reduce(0) { $0 + abs(residual[$1]) } * step
            )
            if residual[peakIndex] > 0 { excess.append(region) } else { lack.append(region) }
        }
        for i in residual.indices {
            let sign = residual[i] > threshold ? 1 : (residual[i] < -threshold ? -1 : 0)
            if let first = start {
                let previousSign = residual[first] > 0 ? 1 : -1
                let contiguous = x[i] - x[i - 1] <= step * 1.5
                if sign != previousSign || !contiguous { close(i - 1) }
            }
            if sign != 0, start == nil { start = i }
        }
        if start != nil { close(residual.count - 1) }
        func largest(_ list: [ResidualRegion]) -> [ResidualRegion] {
            Array(list.sorted { $0.area > $1.area }.prefix(max(regions, 0)))
        }
        return ResidualSummary(
            points: q.count, rms: rms, relativeRMS: deviation > 0 ? rms / deviation : nil,
            scale: scale, offset: offset, threshold: threshold,
            queryExcess: largest(excess), referenceExcess: largest(lack)
        )
    }
}
