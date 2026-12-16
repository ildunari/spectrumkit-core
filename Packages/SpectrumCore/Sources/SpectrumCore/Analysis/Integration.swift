/// The lower boundary an area is measured from.
public enum IntegrationBaseline: String, Sendable, Hashable, Codable, CaseIterable {
    /// y = 0. Sensible only for spectra whose baseline already sits near zero.
    case zero
    /// The straight line joining the curve at the start and end of the range,
    /// Spectragryph's "individual baseline".
    case linear
}

/// Area and centroid over an x range.
public struct IntegrationResult: Sendable, Hashable, Codable {
    /// The envelope of measured intervals, clipped to the request. Consult
    /// `coverage.measuredRanges` before interpreting the envelope as continuous.
    public var range: ClosedRange<Double>
    public var baseline: IntegrationBaseline
    /// Baseline y at the start and end of ``range`` (both 0 for ``IntegrationBaseline/zero``).
    public var baselineStart: Double
    public var baselineEnd: Double
    /// Signed area between the curve and the baseline, in y unit × x unit, taken
    /// from low to high x. Bands above the baseline count positive, so a %T band
    /// (a dip) gives a negative area.
    public var area: Double
    /// Area-weighted mean x ("center of gravity"), or `nil` when the net area is
    /// too close to zero for the ratio to mean anything.
    public var centroid: Double?
    /// Nil only on results saved before coverage was recorded.
    public var coverage: IntegrationCoverage? = nil
}

public enum AnalysisError: Error, Equatable, Sendable {
    /// The requested range does not overlap the spectrum's x range.
    case rangeOutsideData(requested: ClosedRange<Double>, available: ClosedRange<Double>)
    /// The range, after clipping to the data, has zero width.
    case emptyRange
    /// Explicit coverage leaves part of the clipped requested range unmeasured.
    case incompleteCoverage
    case invalidCoverage
}

extension Spectrum {
    /// Integrates between the curve and a baseline over `range`, and finds the centroid.
    ///
    /// Both numbers are exact integrals of the straight lines joining neighbouring
    /// points (the trapezoid rule for the area, and its matching first moment for the
    /// centroid), with the curve's values at the range ends found by the same straight
    /// lines. So the result does not depend on how the range falls between samples
    /// beyond that interpolation, and integrating a straight line gives the exact answer.
    ///
    /// The trapezoid rule's error for a smooth band is about −(h²/12)·∫y″dx. Over a
    /// whole band ∫y″dx is close to zero, so the error is tiny; over part of a band it
    /// is roughly h²/12 times the slope change across the range (see the tests).
    public func integrate(
        over range: ClosedRange<Double>,
        baseline: IntegrationBaseline = .zero,
        coverage: [ClosedRange<Double>]? = nil,
        gapPolicy: IntegrationGapPolicy = .requireComplete
    ) throws(AnalysisError) -> IntegrationResult {
        try prepareIntegration().integrate(over: range, baseline: baseline, coverage: coverage, gapPolicy: gapPolicy)
    }

    /// Prepares exact sample ordering once for repeated range or peak integration.
    /// The returned immutable snapshot is safe to reuse from background tasks.
    public func prepareIntegration() -> PreparedIntegration { PreparedIntegration(self) }
}

/// Reusable exact integration of a spectrum snapshot. Sample ordering is prepared
/// once on construction, rather than scanning/reversing/sorting for every range.
/// Samples with equal x retain their original order; nothing is decimated.
public struct PreparedIntegration: Sendable {
    private let samples: SortedSamples

    public init(_ spectrum: Spectrum) { samples = SortedSamples(spectrum) }

    /// Has the same piecewise-linear, baseline and coverage semantics as
    /// ``Spectrum/integrate(over:baseline:coverage:gapPolicy:)``.
    public func integrate(
        over range: ClosedRange<Double>,
        baseline: IntegrationBaseline = .zero,
        coverage: [ClosedRange<Double>]? = nil,
        gapPolicy: IntegrationGapPolicy = .requireComplete
    ) throws(AnalysisError) -> IntegrationResult {
        guard range.lowerBound.isFinite, range.upperBound.isFinite else { throw .invalidCoverage }
        let available = samples.lowerX...samples.upperX
        guard range.overlaps(available) else {
            throw .rangeOutsideData(requested: range, available: available)
        }
        let start = max(range.lowerBound, available.lowerBound)
        let end = min(range.upperBound, available.upperBound)
        guard start < end else { throw .emptyRange }

        // No metadata means the historical, continuous piecewise-linear model.
        // Explicit windows declare where measurements exist; spacing alone cannot.
        let windows = try integrationWindows(coverage ?? [available], requested: start...end, samples: samples)
        guard !windows.isEmpty else { throw .emptyRange }
        if gapPolicy == .requireComplete, windows != [start...end] { throw .incompleteCoverage }
        let first = windows[0].lowerBound
        let last = windows[windows.count - 1].upperBound
        // One baseline connects the first/last measured endpoints across all
        // windows. The baseline may span a gap, but that gap contributes no area.
        let baselineStart = baseline == .zero ? 0 : samples.interpolate(at: first)!
        let baselineEnd = baseline == .zero ? 0 : samples.interpolate(at: last)!
        let slope = (baselineEnd - baselineStart) / (last - first)
        var area = 0.0
        var moment = 0.0
        var magnitude = 0.0
        for window in windows {
            var xs = [window.lowerBound]
            var ys = [samples.interpolate(at: window.lowerBound)!]
            var i = samples.lowerBound(window.lowerBound)
            // The first exact sample is already the interpolated start above.
            // Preserve later duplicates, which form the outgoing side.
            if i < samples.count, samples.x[i] == window.lowerBound { i += 1 }
            while i < samples.count && samples.x[i] < window.upperBound {
                // Keep the vertical, zero-width segments at a duplicated lower
                // endpoint: the last duplicate starts the outgoing segment.
                xs.append(samples.x[i]); ys.append(samples.y[i])
                i += 1
            }
            xs.append(window.upperBound)
            ys.append(samples.interpolate(at: window.upperBound)!)
            let net = zip(xs, ys).map { x, y in y - (baselineStart + slope * (x - first)) }
            for k in 0..<(xs.count - 1) {
                let h = xs[k + 1] - xs[k]
                let (u0, u1) = (xs[k] - first, xs[k + 1] - first)
                let (y0, y1) = (net[k], net[k + 1])
                area += h * (y0 + y1) / 2
                moment += h * (u0 * (2 * y0 + y1) + u1 * (y0 + 2 * y1)) / 6
                magnitude += h * (abs(y0) + abs(y1)) / 2
            }
        }

        // A net area this small relative to the curve means positive and negative
        // parts cancel, and the centroid would land anywhere.
        let centroid: Double? = abs(area) > 1e-9 * max(magnitude, .leastNormalMagnitude)
            ? first + moment / area
            : nil

        return IntegrationResult(
            range: first...last,
            baseline: baseline,
            baselineStart: baselineStart,
            baselineEnd: baselineEnd,
            area: area,
            centroid: centroid,
            coverage: IntegrationCoverage(requestedRange: range, measuredRanges: windows, policy: gapPolicy)
        )
    }
}
