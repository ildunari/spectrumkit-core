import Foundation

/// Spike removal, with settings from `SpikeRemovalParameters`.
///
/// Detection follows Whitaker & Hayes, "A simple algorithm for despiking Raman
/// spectra", Chemometrics and Intelligent Laboratory Systems 179 (2018) 82–84: a
/// spike is far steeper than anything else in the spectrum, so its edges stand out
/// among the point-to-point steps Δᵢ = yᵢ₊₁ − yᵢ. Each step gets the modified
/// z-score of Iglewicz & Hoaglin, zᵢ = 0.6745 (Δᵢ − median Δ) / MAD, where MAD is the
/// median absolute deviation of the steps from their median. A step with |z| above
/// `threshold` is an edge.
///
/// Whitaker & Hayes flag every point with a large step. Here a spike must also have
/// both edges: an upward spike is one rising edge, then within `maxWidthPoints`
/// points a falling edge, with every point between them above the straight line
/// joining the unflagged points on either side. A run of rising steps counts as one
/// edge, so a spike may be pointed. A band rises and falls over more points than
/// `maxWidthPoints`, so it is left alone, as is a step in the baseline (one edge with
/// no return). Spikes touching the first or last point have no neighbour on one side
/// and are left alone too.
///
/// Each spike's points are replaced by linear interpolation in x between the points
/// just outside it, as Whitaker & Hayes replace them from their neighbours.
///
/// The defaults are a width of 3 points and a threshold of 7. The usual outlier cut-off
/// of 3.5 also flags band flanks on a smooth, high signal-to-noise FTIR spectrum,
/// whose steps are tiny away from bands; 7 leaves the real spectra in TestData alone.
/// `direction` refers to y as stored: an upward spike on a %T spectrum is a dip in
/// absorbance.
extension Spectrum {
    /// This spectrum with its spikes interpolated over.
    public func removingSpikes(_ parameters: SpikeRemovalParameters) throws(ProcessingError) -> Spectrum {
        let spikes = try spikeRanges(parameters)
        guard !spikes.isEmpty else { return try derived(yValues: yValues) }
        var y = yValues
        let x = xValues
        for spike in spikes {
            let left = spike.lowerBound - 1, right = spike.upperBound + 1
            for i in spike {
                let t = (x[i] - x[left]) / (x[right] - x[left])
                y[i] = yValues[left] + t * (yValues[right] - yValues[left])
            }
        }
        return try derived(yValues: y)
    }

    /// Index ranges of the spikes `removingSpikes` would replace, in storage order.
    public func spikeRanges(_ parameters: SpikeRemovalParameters) throws(ProcessingError) -> [ClosedRange<Int>] {
        guard parameters.maxWidthPoints >= 1 else {
            throw .invalidParameter("the largest spike width must be at least 1 point")
        }
        guard parameters.threshold.isFinite, parameters.threshold > 0 else {
            throw .invalidParameter("the spike threshold must be above 0")
        }
        try requirePoints(3)
        try requireMonotonicX()

        let n = pointCount
        let steps = (0..<(n - 1)).map { yValues[$0 + 1] - yValues[$0] }
        guard let z = Self.modifiedZScores(steps) else { return [] }
        let limit = parameters.threshold

        var spikes = [ClosedRange<Int>]()
        var k = 0
        while k < steps.count {
            let signs: [Double] = switch parameters.direction {
            case .up: [1]
            case .down: [-1]
            case .both: [1, -1]
            }
            let found = signs.lazy.compactMap { sign in
                Self.spike(startingAfter: k, z: z, sign: sign, limit: limit, maxWidth: parameters.maxWidthPoints)
                    .flatMap { self.isOutlying($0, sign: sign) ? $0 : nil }
            }.first
            if let spike = found {
                spikes.append(spike)
                k = spike.upperBound + 1
            } else {
                k += 1
            }
        }
        return spikes
    }

    /// The spike whose entering edge is the step from point `k` to `k + 1`, if any:
    /// the points from `k + 1` to the end of the first opposite edge run, when that
    /// is at most `maxWidth` points. `sign` is +1 for upward spikes, −1 for downward.
    private static func spike(
        startingAfter k: Int, z: [Double], sign: Double, limit: Double, maxWidth: Int
    ) -> ClosedRange<Int>? {
        func entering(_ i: Int) -> Bool { i >= 0 && i < z.count && sign * z[i] > limit }
        func leaving(_ i: Int) -> Bool { i >= 0 && i < z.count && sign * z[i] < -limit }
        // The first step of an entering run, so point k is outside the spike.
        guard entering(k), !entering(k - 1) else { return nil }
        let first = k + 1
        var j = first
        // Step j runs from point j to j + 1: past the entering run, find the leaving one.
        // Points first...j are in the spike so far, so stop once that passes maxWidth.
        while entering(j), j - first < maxWidth { j += 1 }
        while j < z.count, !leaving(j), j - first < maxWidth { j += 1 }
        guard leaving(j) else { return nil }
        while leaving(j + 1), j - first < maxWidth { j += 1 }
        // Point j is the spike's last; step j exists, so point j + 1 does too.
        guard j - first + 1 <= maxWidth else { return nil }
        return first...j
    }

    /// Whether every point of `spike` lies beyond the line joining its two outside
    /// neighbours, on the side `sign` points to.
    private func isOutlying(_ spike: ClosedRange<Int>, sign: Double) -> Bool {
        let left = spike.lowerBound - 1, right = spike.upperBound + 1
        guard left >= 0, right < pointCount else { return false }
        let x = xValues, y = yValues
        return spike.allSatisfy { i in
            let t = (x[i] - x[left]) / (x[right] - x[left])
            let line = y[left] + t * (y[right] - y[left])
            return sign * (y[i] - line) > 0
        }
    }

    /// Iglewicz & Hoaglin's modified z-scores, 0.6745 (v − median) / MAD. When over
    /// half the values are equal the MAD is 0; the mean absolute deviation × 1.2533
    /// stands in, as Iglewicz & Hoaglin suggest. Nil when the values are all equal.
    static func modifiedZScores(_ values: [Double]) -> [Double]? {
        guard !values.isEmpty else { return nil }
        let center = median(of: values)
        let deviations = values.map { abs($0 - center) }
        var scale = median(of: deviations) / 0.6745
        if scale == 0 {
            scale = 1.253314 * deviations.reduce(0, +) / Double(deviations.count)
        }
        guard scale > 0, scale.isFinite else { return nil }
        return values.map { ($0 - center) / scale }
    }

    private static func median(of values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
