import Foundation

extension Spectrum {
    /// The x range left after trimming noisy stretches off either end, or nil when
    /// neither end is noisy. Feeds the Cut step: it suggests a range, it never cuts.
    ///
    /// FTIR detectors run out of light at the ends of their range, where the
    /// spectrum is the ratio of two near-zero single channels and turns into a
    /// spike (the low-wavenumber edge of an MCT or DTGS measurement is the usual
    /// case). The test is point-to-point roughness, the size of each point's second
    /// difference. An end is noisy while the median roughness over a short window
    /// there stays above `threshold` times the median over the middle of the
    /// spectrum. Real bands are smooth over several points at FTIR resolution, so
    /// they do not trip it, and a median ignores one sharp band in the window.
    /// The defaults take only the spike: on the OPUS sample 12SA18_4 they keep
    /// 455–7492 cm⁻¹ of 368–7498, and they leave clean files alone. Neither end
    /// loses more than `maximumFraction` of the points, and an end that would lose
    /// fewer than `minimumTrim` points is kept whole.
    ///
    /// Settings outside their meaning return nil rather than trapping: `threshold`
    /// must be finite and above 0, `maximumFraction` finite and between 0 and 0.5,
    /// and `minimumTrim` at least 0.
    public func noiseFreeRange(
        threshold: Double = 20,
        maximumFraction: Double = 0.05,
        minimumTrim: Int = 3
    ) -> ClosedRange<Double>? {
        guard threshold.isFinite, threshold > 0,
              maximumFraction.isFinite, (0...0.5).contains(maximumFraction),
              minimumTrim >= 0
        else { return nil }
        let n = pointCount
        guard n >= 50 else { return nil }
        // Work in ascending x so "low" and "high" mean the same for any stored order.
        let order = xValues.indices.sorted { xValues[$0] < xValues[$1] }
        let x = order.map { xValues[$0] }
        let y = order.map { yValues[$0] }

        var roughness = [Double](repeating: 0, count: n)
        for i in 1..<(n - 1) {
            roughness[i] = abs(y[i - 1] - 2 * y[i] + y[i + 1])
        }
        roughness[0] = roughness[1]
        roughness[n - 1] = roughness[n - 2]

        let middle = Array(roughness[(n / 5)..<(n - n / 5)])
        let reference = Self.median(middle)
        guard reference > 0, reference.isFinite else { return nil }
        let limit = reference * threshold

        let window = 9
        let maxTrim = Int(Double(n) * maximumFraction)
        func isNoisy(at start: Int) -> Bool {
            Self.median(Array(roughness[start..<min(n, start + window)])) > limit
        }

        var low = 0
        while low < maxTrim, isNoisy(at: low) { low += 1 }
        var high = n - 1
        while n - 1 - high < maxTrim, isNoisy(at: max(0, high - window + 1)) { high -= 1 }

        if low < minimumTrim { low = 0 }
        if n - 1 - high < minimumTrim { high = n - 1 }
        guard low > 0 || high < n - 1, low < high else { return nil }
        return x[low]...x[high]
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
