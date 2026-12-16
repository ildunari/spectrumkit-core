/// Settings for ``Spectrum/findPeaksLikeSpectragryph(_:)``, named after the controls in
/// Spectragryph's Analyze > Peaks & FWHM dialog.
public struct SpectragryphPeakOptions: Sendable, Hashable, Codable {
    /// "peak finding threshold, % of visible spectrum ordinate": a peak's working value
    /// (see ``Spectrum/findPeaksLikeSpectragryph(_:)``) must be at least
    /// `minimum + range × thresholdPercent / 100` of the searched window.
    /// Spectragryph's control does not go below 0.1.
    public var thresholdPercent: Double
    /// Half-width of the comparison window, in points. Spectragryph's "search interval"
    /// box shows 40 when unchecked, and 39 to 42 all reproduce its tables.
    public var searchRadius: Int
    /// Search only this x window (Spectragryph searches the visible range).
    public var xRange: ClosedRange<Double>?
    /// "inverted (find minima/ transm. maxima)": look for dips in the working values
    /// instead of peaks, so %T maxima on a transmittance spectrum.
    public var inverted: Bool

    public init(
        thresholdPercent: Double = 5,
        searchRadius: Int = 40,
        xRange: ClosedRange<Double>? = nil,
        inverted: Bool = false
    ) {
        self.thresholdPercent = thresholdPercent
        self.searchRadius = searchRadius
        self.xRange = xRange
        self.inverted = inverted
    }
}

extension Spectrum {
    /// Picks peaks the way Spectragryph 1.2.16.1's Analyze > Peaks & FWHM does, measured
    /// against its exported peak tables (`TestData/spectra/reference-results/spectragryph/`).
    /// Use ``findPeaks(_:)`` for SciPy-style prominence filtering instead.
    ///
    /// The working values are y for absorbance and other units, and absorbance
    /// (−log10(%T/100)) for %T, so a %T spectrum's bands are found as maxima. The
    /// search starts at the highest x and moves down. At each point i, with r =
    /// `searchRadius` and W the 2r + 1 working values around it (values past either end
    /// count as 0), the point is a peak when all of these hold:
    ///
    /// 1. its value v is at least `minimum + range × thresholdPercent / 100`, with the
    ///    minimum and range taken over the searched window;
    /// 2. nothing in W is greater than v;
    /// 3. v > (1 + r / 1500) × min(W) (and for `inverted`, v > min(W) so flat plateaus
    ///    with negative working values are not picked);
    /// 4. (v − min(W)) / range > r / 15000.
    ///
    /// After a peak the search jumps r points on; otherwise it moves one point. So of two
    /// equal peaks closer than r points, the one at higher x is kept.
    ///
    /// Each position is the vertex of a least-squares parabola through the peak point
    /// and two points on each side. `height` is the sampled y in the spectrum's own
    /// unit. The FWHM is measured at half the sampled working value (half height above
    /// zero, not above a local baseline), crossing points interpolated linearly; it is
    /// `nil` when either side never drops below half before the end of the window, and
    /// its `level` is converted back to the spectrum's stored y unit.
    ///
    /// `prominence` is in the working values (absorbance for %T); `baseHeight` is
    /// converted back to the spectrum's stored y unit and sign.
    /// `direction` describes the spectrum's own y: `.minima` for %T bands and inverted
    /// absorbance picks, `.maxima` for absorbance bands and inverted %T picks.
    ///
    /// With `inverted` the working values are negated (−A for %T), so dips are found.
    /// Spectragryph then compares over a quarter of the radius (10 points at the
    /// default 40), skips rule 4, and reports each dip at its sampled x with no FWHM.
    /// That reproduces its 56-row table of %T maxima on the real spectrum exactly;
    /// only the default radius and a 5 % threshold were probed.
    ///
    /// Agreement with Spectragryph: the same peaks on every synthetic probe table and on
    /// both real %T tables; positions within 0.1 cm⁻¹; FWHM on synthetic absorbance
    /// bands to the printed digits. Not matched: the heights Spectragryph prints (they
    /// differ between identical bands, so they do not come from the data alone), FWHM
    /// on %T spectra, and the FWHM column of its inverted tables.
    public func findPeaksLikeSpectragryph(_ options: SpectragryphPeakOptions = SpectragryphPeakOptions()) -> [PeakResult] {
        let samples = SortedSamples(self)
        let window = samples.window(options.xRange)
        guard window.count >= 3, options.searchRadius >= 1 else { return [] }
        let scan: PeakDirection = options.inverted ? .minima : .maxima
        let sign = scan.sign
        // Reported in the spectrum's own y: a %T band is a dip, an inverted %T pick a rise.
        // Bands in %R are dips too, picked on the depth below the highest value, which
        // keeps the working values at or above zero like absorbance: the zero padding
        // outside the window stays below every candidate.
        let pointsDown = yUnit == .transmittancePercent || yUnit == .reflectancePercent
        let direction: PeakDirection = pointsDown != options.inverted ? .minima : .maxima
        let topReflectance = yUnit == .reflectancePercent ? (samples.y.max() ?? 0) : 0
        let working: [Double] = switch yUnit {
        case .transmittancePercent: samples.y.map { sign * YAxisConversion.absorbance(fromTransmittancePercent: $0) }
        case .reflectancePercent: samples.y.map { sign * (topReflectance - $0) }
        default: samples.y.map { sign * $0 }
        }
        func storedY(fromWorking w: Double) -> Double {
            switch yUnit {
            case .transmittancePercent: YAxisConversion.transmittancePercent(fromAbsorbance: sign * w)
            case .reflectancePercent: topReflectance - sign * w
            default: sign * w
            }
        }
        let r = options.inverted ? max(1, Int((Double(options.searchRadius) / 4).rounded())) : options.searchRadius
        let values = window.map { working[$0] }
        let low = values.min() ?? 0
        let range = (values.max() ?? 0) - low
        guard range > 0 else { return [] }
        let cutoff = low + range * options.thresholdPercent / 100

        func value(_ j: Int) -> Double { window.contains(j) ? working[j] : 0 }
        var picked: [Int] = []
        var i = window.upperBound - 1
        while i >= window.lowerBound {
            let v = working[i]
            var smallest = Double.infinity
            var isHighest = true
            for j in (i - r)...(i + r) {
                let w = value(j)
                if w > v { isHighest = false; break }
                smallest = min(smallest, w)
            }
            if v >= cutoff, isHighest,
               v > (1 + Double(r) / 1500) * smallest,
               !options.inverted || v > smallest,
               options.inverted || (v - smallest) / range > Double(r) / 15000 {
                picked.append(i)
                i -= r
            } else {
                i -= 1
            }
        }

        let finder = PeakFinder(samples: samples, window: window, direction: scan, values: working)
        return picked.reversed().map { index in
            let prominence = finder.prominence(at: index)
            let width = options.inverted ? nil : Self.halfHeightWidth(samples.x, working, at: index, window: window).map {
                PeakWidth(level: storedY(fromWorking: $0.level), left: $0.left, right: $0.right)
            }
            return PeakResult(
                index: samples.originalIndex[index],
                direction: direction,
                position: options.inverted
                    ? samples.x[index]
                    : Self.spectragryphVertex(samples.x, working, at: index, window: window),
                height: samples.y[index],
                sampleX: samples.x[index],
                sampleY: samples.y[index],
                prominence: prominence.value,
                baseHeight: storedY(fromWorking: prominence.base),
                leftBase: samples.x[prominence.left],
                rightBase: samples.x[prominence.right],
                width: width
            )
        }
    }

    /// Vertex of the least-squares parabola through points i − 2 … i + 2, or the
    /// sampled x when those points are not all inside the window, the parabola does
    /// not open downward, or its vertex is three or more point spacings away.
    static func spectragryphVertex(_ x: [Double], _ y: [Double], at i: Int, window: Range<Int>) -> Double {
        guard i - 2 >= window.lowerBound, i + 2 < window.upperBound else { return x[i] }
        // Centre x for a well-conditioned solve of the 3×3 normal equations.
        var s = [Double](repeating: 0, count: 5) // Σ t^k, k = 0…4
        var b = [Double](repeating: 0, count: 3) // Σ y t^k, k = 0…2
        for j in (i - 2)...(i + 2) {
            let t = x[j] - x[i]
            var power = 1.0
            for k in 0..<5 {
                s[k] += power
                if k < 3 { b[k] += y[j] * power }
                power *= t
            }
        }
        // Solve [[s0 s1 s2] [s1 s2 s3] [s2 s3 s4]] · [c0 c1 c2] = b by Cramer's rule.
        func det(_ m: [[Double]]) -> Double {
            m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1])
                - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
                + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0])
        }
        let matrix = [[s[0], s[1], s[2]], [s[1], s[2], s[3]], [s[2], s[3], s[4]]]
        let d = det(matrix)
        guard d != 0 else { return x[i] }
        var forC1 = matrix, forC2 = matrix
        for row in 0..<3 { forC1[row][1] = b[row]; forC2[row][2] = b[row] }
        let c1 = det(forC1) / d
        let c2 = det(forC2) / d
        guard c2 < 0 else { return x[i] }
        let vertex = x[i] - c1 / (2 * c2)
        // Up to three point spacings away is accepted; a flat-topped plateau can put the
        // vertex just past the fitted points, and Spectragryph reports it there too.
        let spacing = abs(x[i + 2] - x[i - 2]) / 4
        return abs(vertex - x[i]) < 3 * spacing ? vertex : x[i]
    }

    /// Full width at half the sampled value above zero, or nil when a side never drops
    /// below half inside the window.
    static func halfHeightWidth(_ x: [Double], _ y: [Double], at i: Int, window: Range<Int>) -> PeakWidth? {
        let level = y[i] / 2
        guard y[i] > 0 else { return nil }
        var j = i
        while j > window.lowerBound && y[j] >= level { j -= 1 }
        guard y[j] < level else { return nil }
        var k = i
        while k < window.upperBound - 1 && y[k] >= level { k += 1 }
        guard y[k] < level else { return nil }
        func crossing(_ a: Int, _ b: Int) -> Double { x[a] + (level - y[a]) / (y[b] - y[a]) * (x[b] - x[a]) }
        return PeakWidth(level: level, left: crossing(j, j + 1), right: crossing(k - 1, k))
    }
}
