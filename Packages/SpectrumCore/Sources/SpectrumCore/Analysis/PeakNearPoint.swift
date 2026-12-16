import Foundation

extension Spectrum {
    /// The peak a click at `x` means: the most prominent local maximum (minimum for
    /// %T, or as `direction` says) whose top lies inside `window`, the few points
    /// around the click. Equal prominences go to the one nearer `x`. nil when no
    /// peak tops out inside the window.
    ///
    /// Prominence and FWHM are measured as ``findPeaks(_:)`` measures them, with
    /// bases looked for within `baseReach` (the Analyze tab's 4 % of the x span by
    /// default) and no minimum prominence, so a small shoulder can be picked on
    /// purpose. The search covers the window widened by the reach on each side, and
    /// always by at least the nearest sample past each edge, so a long spectrum is
    /// not searched end to end for one click and a reach of zero still finds a top.
    public func peak(
        near x: Double,
        within window: ClosedRange<Double>,
        direction: PeakDirection? = nil,
        baseReach: Double? = nil
    ) -> PeakResult? {
        guard x.isFinite, window.lowerBound.isFinite, window.upperBound.isFinite else { return nil }
        let reach = baseReach ?? PeakSearchOptions.defaultBaseReach(for: self) ?? 0
        // A negative or endless reach has no window to search (and would reverse it).
        guard reach.isFinite, reach >= 0 else { return nil }
        // At least one real sample past each edge, so a top inside a window narrower
        // than the sample spacing still has neighbours to be a local extreme against;
        // the reach alone still bounds where prominence and FWHM bases are looked for.
        var below = -Double.infinity, above = Double.infinity
        for sample in xValues {
            if sample < window.lowerBound { below = max(below, sample) }
            if sample > window.upperBound { above = min(above, sample) }
        }
        let lower = below.isFinite ? min(window.lowerBound - reach, below) : window.lowerBound - reach
        let upper = above.isFinite ? max(window.upperBound + reach, above) : window.upperBound + reach
        let searched = lower...upper
        let options = PeakSearchOptions(direction: direction, xRange: searched, baseReach: baseReach ?? PeakSearchOptions.defaultBaseReach(for: self))
        return findPeaks(options)
            .filter { window.contains($0.position) || window.contains($0.sampleX) }
            .max { a, b in
                if a.prominence != b.prominence { return a.prominence < b.prominence }
                return abs(a.position - x) > abs(b.position - x)
            }
    }
}
