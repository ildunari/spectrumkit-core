import Foundation

/// Smoothing that copies Spectragryph 1.2.16.1 tools with no common textbook name:
/// its percentile filter, its one-click Simple Smooth, and the smoothing its
/// Derivative dialog applies when "smooth before derivation" is checked. Each was
/// measured from black-box probe exports
/// (`TestData/spectra/reference-results/spectragryph/probes/`).
extension Spectrum {
    /// Half-width in points of Spectragryph's Simple Smooth for this spectrum: 5 cm⁻¹ on
    /// wavenumber/Raman axes (5 nm on nanometre axes, 0.005 µm on micrometre axes, 5 px on
    /// pixel axes, and matching ``XUnit/peakDistance(fromSetting:)`` for eV, keV and THz),
    /// rounded half up, at least 3.
    /// The probes give 10 points on a 0.5 cm⁻¹ grid, 5 on 1 cm⁻¹ and 3 on 2 cm⁻¹; the
    /// floor of 3 is a reading of the 2 cm⁻¹ case (2.5 rounded half up gives 3 too), so
    /// coarser grids are untested. Only wavenumber spectra were probed; non-wavenumber
    /// target widths scale from the 5 cm⁻¹ / 5 nm equivalents so fine µm/eV/keV/THz grids
    /// do not overflow the spectrum.
    /// For an unrepresentable width this nonthrowing display helper saturates at
    /// the largest half-width whose `2h + 1` fits in Int. Processing validates the
    /// requested floating-point width against the actual sample count instead.
    public var spectragryphSmoothingHalfWidth: Int {
        let maximum = (Int.max - 1) / 2
        guard let width = Int(exactly: requestedSpectragryphHalfWidth), width <= maximum else { return maximum }
        return width
    }

    /// Target half-width in this spectrum's x unit: 5 cm⁻¹ on wavenumber/Raman,
    /// 5 nm on nanometre axes, 0.005 µm on micrometre axes, 5 px on pixel axes,
    /// and matching ``XUnit/peakDistance(fromSetting:)`` for eV (5 cm⁻¹ in eV),
    /// keV (5 eV in keV) and THz (5 cm⁻¹ in THz).
    var spectragryphSmoothingTargetWidth: Double {
        switch xUnit {
        case .wavelengthMicrometers: 0.005
        default: xUnit.peakDistance(fromSetting: 5)
        }
    }

    private var requestedSpectragryphHalfWidth: Double {
        let step = abs(meanXStep)
        guard step > 0 else { return 3 }
        return max(3, (spectragryphSmoothingTargetWidth / step).rounded(.toNearestOrAwayFromZero))
    }

    /// Check the derived width before converting to Int or doubling. Finite input
    /// can still produce an infinite quotient, or a width larger than Int holds.
    func spectragryphSmoothingWindow() throws(ProcessingError) -> Int {
        try requirePoints(7)
        let requested = requestedSpectragryphHalfWidth
        guard requested.isFinite, requested <= Double((pointCount - 1) / 2),
              let halfWidth = Int(exactly: requested), halfWidth <= (pointCount - 1) / 2 else {
            throw .invalidParameter("Simple Smooth window exceeds the spectrum's point count")
        }
        return 2 * halfWidth + 1
    }

    /// Value at `percent` (0 to 100) of each window of `2h + 1` points, values mirrored
    /// past the ends (index −1 reads index 1). 0 is a rolling minimum, 50 the median,
    /// 100 the maximum. Between ranks the value is interpolated linearly, with rank
    /// `percent / 100 × (window − 1)` counted from 0 at the smallest value.
    static func percentileFilter(_ values: [Double], halfWidth h: Int, percent: Double) -> [Double] {
        let n = values.count
        guard n > 1, h > 0 else { return values }
        let rank = percent / 100 * Double(2 * h)
        let lower = Int(rank.rounded(.down))
        let upper = min(lower + 1, 2 * h)
        let fraction = rank - Double(lower)
        var window = [Double](repeating: 0, count: 2 * h + 1)
        return (0..<n).map { i in
            for k in -h...h { window[k + h] = values[mirroredIndex(i + k, count: n)] }
            window.sort()
            return fraction == 0 ? window[lower] : window[lower] + fraction * (window[upper] - window[lower])
        }
    }

    /// The smoothing behind Spectragryph's "smooth before derivation" checkbox, which
    /// shows no settings. Two passes with half-width h = ``spectragryphSmoothingHalfWidth``:
    ///
    /// 1. a rectangular moving average over 2h + 1 points, values mirrored past the ends;
    /// 2. a quadratic Savitzky–Golay over 2h + 1 points run in place, from high x to low
    ///    x: each point's new value is computed from the points before it that are
    ///    already smoothed and the points after it that are not. That makes the
    ///    response to a single spike trail off over about 80 points on the low-x side
    ///    instead of stopping at h. Past the ends values are mirrored (index −1 reads
    ///    index 1, from whatever the array holds at that moment).
    ///
    /// Probe agreement (1 cm⁻¹ grid, h = 5, second derivative): every interior point
    /// within 4 × 10⁻⁵ of the largest value, which is the noise in Spectragryph's own
    /// Savitzky–Golay weights. The first and last few points are off by up to 9 % of
    /// the end transient: the probes do not pin down how Spectragryph treats the ends
    /// of the in-place pass. How h scales with the point spacing is assumed to follow
    /// Simple Smooth; only 1 cm⁻¹ data was probed. The window is a fixed number of
    /// points, so uneven x spacing is rejected (`nonUniformSpacing`).
    func spectragryphDerivativeSmoothing() throws(ProcessingError) -> [Double] {
        try requireUniformSpacing()
        let window = try spectragryphSmoothingWindow()
        let h = window / 2
        let weights = try SavitzkyGolay.coefficients(window: window, polynomialOrder: 2)
        // Work high x first, as Spectragryph lists the spectrum.
        let descending = xValues[0] > xValues[pointCount - 1]
        var values = Self.mirroredMovingAverage(descending ? yValues : yValues.reversed(), halfWidth: h)
        let n = values.count
        for i in 0..<n {
            var sum = 0.0
            for k in -h...h { sum += weights[k + h] * values[Self.mirroredIndex(i + k, count: n)] }
            values[i] = sum
        }
        return descending ? values : values.reversed()
    }
}
