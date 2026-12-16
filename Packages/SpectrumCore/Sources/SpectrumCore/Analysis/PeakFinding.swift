/// Which way peaks point.
public enum PeakDirection: String, Sendable, Hashable, Codable, CaseIterable {
    /// Peaks rise above their surroundings (absorbance, intensity).
    case maxima
    /// Peaks dip below their surroundings (bands in a %T spectrum).
    case minima

    /// Minima for a transmittance or percent reflectance spectrum, where bands are
    /// dips; maxima for everything else, Kubelka–Munk included.
    public static func natural(for unit: YUnit) -> PeakDirection {
        unit == .transmittancePercent || unit == .reflectancePercent ? .minima : .maxima
    }

    /// +1 for maxima, −1 for minima. Multiplying y by this turns every peak into a maximum.
    var sign: Double { self == .maxima ? 1 : -1 }
}

/// What "half height" is measured from when computing a full width at half maximum.
public enum HalfHeightReference: Sendable, Hashable, Codable {
    /// Halfway between the peak top and the higher of the two lowest points that
    /// separate the peak from taller neighbours (its prominence base). Works for
    /// raw data in either direction. This is how SciPy's `peak_widths` measures
    /// at `rel_height = 0.5`.
    case prominenceBase
    /// Halfway between the peak top and a fixed y, for example 0 for a
    /// baseline-corrected absorbance spectrum or 100 for %T. Passing `.baseline(0)`
    /// for `.minima` dips on a `.transmittancePercent` spectrum resolves to 100 %T
    /// (the zero-absorbance baseline). This gives the textbook FWHM of an isolated band.
    case baseline(Double)
}

/// Settings for ``Spectrum/findPeaks(_:)``.
public struct PeakSearchOptions: Sendable, Hashable, Codable {
    /// Peak direction. `nil` picks ``PeakDirection/natural(for:)`` from the spectrum's y unit.
    public var direction: PeakDirection?
    /// Search only this x window (the visible range, usually). Prominence is then
    /// judged within the window, as Spectragryph does for its visible range.
    public var xRange: ClosedRange<Double>?
    /// Smallest prominence to keep, in y units. Prominence is how far a peak rises
    /// above the higher of the two valleys that separate it from taller peaks.
    /// This is the main noise filter; set it to a few times the noise amplitude.
    public var minimumProminence: Double
    /// Peaks closer than this in x (in x units, e.g. cm⁻¹) are thinned out,
    /// keeping the taller one.
    public var minimumDistance: Double
    /// For maxima, ignore peaks whose y is below this value; for minima, peaks above it.
    public var threshold: Double?
    /// Reference level for each peak's FWHM.
    public var halfHeightReference: HalfHeightReference
    /// Move each peak off the sampling grid to the vertex of a parabola through
    /// the top point and its two neighbours.
    public var refinesPosition: Bool
    /// How far from the peak, in x units, each side's base is looked for when
    /// measuring the reported prominence, bases and FWHM. `nil` searches all the
    /// way to a higher point or the window edge, as SciPy does without `wlen`.
    ///
    /// Without a reach, a small band on a broad hump takes its base from a dip far
    /// away, so its half height falls below the hump and the FWHM spans the whole
    /// hump (880 cm⁻¹ for the 2827 cm⁻¹ top of aspirin's acid O–H band, with bases
    /// at 1792 and 3649 cm⁻¹). The reach only changes what is measured:
    /// ``minimumProminence`` still filters on the unbounded prominence, so the same
    /// peaks are picked either way.
    public var baseReach: Double?

    public init(
        direction: PeakDirection? = nil,
        xRange: ClosedRange<Double>? = nil,
        minimumProminence: Double = 0,
        minimumDistance: Double = 0,
        threshold: Double? = nil,
        halfHeightReference: HalfHeightReference = .prominenceBase,
        refinesPosition: Bool = true,
        baseReach: Double? = nil
    ) {
        self.direction = direction
        self.xRange = xRange
        self.minimumProminence = minimumProminence
        self.minimumDistance = minimumDistance
        self.threshold = threshold
        self.halfHeightReference = halfHeightReference
        self.refinesPosition = refinesPosition
        self.baseReach = baseReach
    }
}

/// One picked peak.
public struct PeakResult: Sendable, Hashable, Codable {
    /// Index of the peak's top point in the spectrum's own arrays (file order).
    /// For a flat top this is the middle point of the flat run.
    public var index: Int
    public var direction: PeakDirection
    /// Peak position in x units, refined between samples when requested.
    public var position: Double
    /// y at ``position``. Equal to the sampled y when no refinement was done.
    public var height: Double
    /// The measured point the peak was found at. On a flat top ``position`` is the
    /// centre of the flat run, which can lie between two points.
    public var sampleX: Double
    public var sampleY: Double
    /// How far the sampled peak rises above (or for minima, dips below) its base, always ≥ 0.
    public var prominence: Double
    /// y of the prominence base: `sampleY − prominence` for maxima, `sampleY + prominence` for minima.
    public var baseHeight: Double
    /// x of the lowest point on each side that defines the prominence.
    public var leftBase: Double
    public var rightBase: Double
    /// Full width at half maximum, or `nil` when one side never falls to half height
    /// inside the searched window.
    public var width: PeakWidth?
}

/// A full width at half maximum and where it was measured.
public struct PeakWidth: Sendable, Hashable, Codable {
    /// The half-height level, in y units.
    public var level: Double
    /// Where the curve crosses ``level`` on the low-x and high-x sides, found by
    /// straight-line interpolation between the two points around each crossing.
    public var left: Double
    public var right: Double

    public var fwhm: Double { right - left }
}

// MARK: - Search

extension Spectrum {
    /// Finds peaks, measures their prominence and FWHM, and returns them in ascending x.
    ///
    /// How it works, in order:
    /// 1. Every point higher than its left neighbour and at least as high as its right
    ///    neighbour is a candidate; a flat top counts once, at its middle point. The
    ///    first and last points of the window are never peaks. Its position is the
    ///    centre of the flat run.
    /// 2. Candidates past ``PeakSearchOptions/threshold`` are dropped.
    /// 3. Prominence is computed the way SciPy's `peak_prominences` does, without a
    ///    window length, and candidates below ``PeakSearchOptions/minimumProminence``
    ///    are dropped.
    /// 4. Of the survivors, the tallest peak removes every other peak within
    ///    ``PeakSearchOptions/minimumDistance``, then the next tallest left, and so on.
    ///    SciPy thins by distance *before* prominence; doing it after means a noise
    ///    spike on a big band's flank cannot remove a real neighbour and then be
    ///    discarded itself.
    /// 5. Positions are refined by a parabola through three points; widths are
    ///    measured from the refined height.
    ///
    /// Two peaks of exactly equal sampled height are not "higher" than each other, so
    /// the prominence walk from one passes over the other (as in SciPy). Their
    /// prominence is then measured to the outer valleys and their prominence-based
    /// FWHM spans both. Real data rarely ties exactly.
    ///
    /// Known limits (see the tests for measured numbers):
    /// - Two equal Gaussian bands only show two maxima when their centres are more
    ///   than 2σ (0.85 × FWHM) apart. Closer than that they merge into one peak; that
    ///   needs curve fitting, not peak picking. Just above 2σ apart the maxima are
    ///   pulled toward each other: each moves by 0.15σ at 2.5σ apart, 0.037σ at 3σ
    ///   and 0.0014σ at 4σ.
    /// - Noise: a noise blip's prominence reaches about 6× the noise standard
    ///   deviation over a 3 600-point spectrum, so ``PeakSearchOptions/minimumProminence``
    ///   needs to be roughly 10× the noise level. The top of a broad band is flat, so
    ///   noise also moves its picked position: with noise at 1% of a σ = 12 band's
    ///   height the position moved about 1 cm⁻¹, and 3 cm⁻¹ for a σ = 15 band at
    ///   5% noise. Smooth first, or fit, when the position matters more than that.
    /// - For partly overlapping bands the prominence-based FWHM of the smaller band is
    ///   measured from the valley between them, so it is narrower than the true band.
    /// - Parabolic refinement of a Gaussian sampled at 1/10 σ is off by a few
    ///   thousandths of the spacing; on noisy data the refined position is only as
    ///   good as the three points it uses.
    /// - Spectragryph refines with a cubic polynomial and its exact prominence scale
    ///   (1–10) is not documented, so positions and peak counts are not yet checked
    ///   against Spectragryph output.
    /// Returns no peaks if the current task is cancelled. Batch callers must
    /// check cancellation before publishing so this is not saved as a new result.
    public func findPeaks(_ options: PeakSearchOptions = PeakSearchOptions()) -> [PeakResult] {
        guard !Task.isCancelled else { return [] }
        let direction = options.direction ?? .natural(for: yUnit)
        let samples = SortedSamples(self)
        let window = samples.window(options.xRange)
        guard window.count >= 3, !Task.isCancelled else { return [] }
        let finder = PeakFinder(samples: samples, window: window, direction: direction)
        var resolved = options
        resolved.halfHeightReference = resolvedHalfHeightReference(options.halfHeightReference, direction: direction)
        return finder.find(resolved)
    }

    /// FWHM of the peak whose top is at `index` (the spectrum's own index), measured
    /// from the sampled height. `nil` when the curve does not fall to half height on
    /// both sides before reaching the peak's prominence bases.
    public func peakWidth(
        atIndex index: Int,
        direction: PeakDirection? = nil,
        reference: HalfHeightReference = .prominenceBase
    ) -> PeakWidth? {
        guard xValues.indices.contains(index) else { return nil }
        let direction = direction ?? .natural(for: yUnit)
        let samples = SortedSamples(self)
        guard let sorted = samples.originalIndex.firstIndex(of: index) else { return nil }
        let finder = PeakFinder(samples: samples, window: 0..<samples.count, direction: direction)
        let resolved = resolvedHalfHeightReference(reference, direction: direction)
        return finder.width(atSorted: sorted, top: finder.s[sorted], reference: resolved)
    }

    /// Resolves a zero-baseline width reference to 100 %T when measuring `.minima`
    /// dips on a `.transmittancePercent` spectrum, matching the zero-absorbance baseline.
    private func resolvedHalfHeightReference(
        _ reference: HalfHeightReference,
        direction: PeakDirection
    ) -> HalfHeightReference {
        if case .baseline(0) = reference, yUnit == .transmittancePercent, direction == .minima {
            return .baseline(100)
        }
        return reference
    }
}

extension SortedSamples {
    /// Indices of the points inside `range`, or all points when `range` is `nil`.
    func window(_ range: ClosedRange<Double>?) -> Range<Int> {
        guard let range else { return 0..<count }
        let lower = lowerBound(range.lowerBound)
        var upper = lowerBound(range.upperBound)
        while upper < count && x[upper] == range.upperBound { upper += 1 }
        return lower..<max(lower, upper)
    }
}

/// The search itself, on sorted data flipped so every peak is a maximum.
struct PeakFinder {
    let samples: SortedSamples
    let window: Range<Int>
    let direction: PeakDirection
    /// `y × direction.sign`: peaks are maxima of `s`.
    let s: [Double]
    /// Instance-local observation at the existing cooperative scan checkpoints.
    /// Nil in production; tests can cancel the current task after a pass has
    /// built partial state, without sleeps or a shared mutable hook.
    let checkpoint: ((Scan, Int) -> Void)?

    enum Scan: Sendable, Hashable, CaseIterable {
        case localMaxima, prominenceForward, prominenceBackward, widthForward, widthBackward
    }

    init(samples: SortedSamples, window: Range<Int>, direction: PeakDirection,
         checkpoint: ((Scan, Int) -> Void)? = nil) {
        self.samples = samples
        self.window = window
        self.direction = direction
        self.checkpoint = checkpoint
        let sign = direction.sign
        s = samples.y.map { $0 * sign }
    }

    /// A finder on values other than y (Spectragryph's absorbance view of a %T
    /// spectrum), already oriented so peaks are maxima.
    init(samples: SortedSamples, window: Range<Int>, direction: PeakDirection, values: [Double]) {
        self.samples = samples
        self.window = window
        self.direction = direction
        checkpoint = nil
        s = values
    }

    func isCancelled(at scan: Scan, point: Int) -> Bool {
        checkpoint?(scan, point)
        return Task.isCancelled
    }

    func find(_ options: PeakSearchOptions) -> [PeakResult] {
        let maxima = localMaxima()
        guard !Task.isCancelled else { return [] }
        let flatTops = maxima.flatTops
        var candidates = maxima.peaks

        if let threshold = options.threshold {
            let limit = threshold * direction.sign
            candidates.removeAll { s[$0] < limit }
        }

        // All at once from monotonic stacks; the same values as prominence(at:) for each.
        let values = self.prominences(of: candidates)
        guard !Task.isCancelled else { return [] }
        let prominences = Dictionary(uniqueKeysWithValues: zip(candidates, values))
        candidates.removeAll { prominences[$0]!.value < options.minimumProminence }

        if options.minimumDistance > 0 {
            candidates = thinned(candidates, minimumDistance: options.minimumDistance)
        }

        guard !Task.isCancelled else { return [] }
        let measured = options.baseReach.map { self.prominences(of: candidates, reach: $0) }
            ?? candidates.map { prominences[$0]! }
        guard !Task.isCancelled else { return [] }
        let tops = candidates.map { index -> (x: Double, top: Double) in
            if let flat = flatTops[index] {
                // An even-length flat top has no middle point; its centre lies between two.
                ((samples.x[flat.lowerBound] + samples.x[flat.upperBound]) / 2, s[index])
            } else if options.refinesPosition {
                refined(at: index)
            } else {
                (samples.x[index], s[index])
            }
        }
        // Widths stop at the bases just measured, so they reuse them.
        let widths = self.widths(candidates.indices.map { k in
            let reference: HalfHeightReference = switch options.halfHeightReference {
            case .prominenceBase: .baseline(measured[k].base * direction.sign)
            case .baseline: options.halfHeightReference
            }
            return WidthRequest(index: candidates[k], top: tops[k].top, reference: reference, bases: measured[k])
        })

        guard !Task.isCancelled else { return [] }
        let result = candidates.indices.map { k in
            let index = candidates[k]
            return PeakResult(
                index: samples.originalIndex[index],
                direction: direction,
                position: tops[k].x,
                height: tops[k].top * direction.sign,
                sampleX: samples.x[index],
                sampleY: samples.y[index],
                prominence: measured[k].value,
                baseHeight: measured[k].base * direction.sign,
                leftBase: samples.x[measured[k].left],
                rightBase: samples.x[measured[k].right],
                width: widths[k]
            )
        }
        return Task.isCancelled ? [] : result
    }

    /// Local maxima of `s` inside the window. A flat top is reported once, at its
    /// middle point, and its first and last points are kept in `flatTops`.
    func localMaxima() -> (peaks: [Int], flatTops: [Int: ClosedRange<Int>]) {
        var peaks: [Int] = []
        var flatTops: [Int: ClosedRange<Int>] = [:]
        var i = window.lowerBound + 1
        let last = window.upperBound - 1
        while i < last {
            if i.isMultiple(of: 1024), isCancelled(at: .localMaxima, point: i) { return ([], [:]) }
            guard s[i - 1] < s[i] else { i += 1; continue }
            var ahead = i + 1
            while ahead < last && s[ahead] == s[i] {
                if ahead.isMultiple(of: 1024), Task.isCancelled { return ([], [:]) }
                ahead += 1
            }
            if s[ahead] < s[i] {
                let middle = (i + ahead - 1) / 2
                peaks.append(middle)
                if ahead - 1 > i { flatTops[middle] = i...(ahead - 1) }
            }
            i = ahead
        }
        return (peaks, flatTops)
    }

    struct Prominence {
        var value: Double
        /// Base level in the flipped (`s`) frame.
        var base: Double
        /// Sorted indices of the lowest point on each side.
        var left: Int
        var right: Int
    }

    /// Walk outward from the peak until a strictly higher point or the window edge,
    /// remembering the lowest point passed on each side. The higher of those two
    /// minima is the base. With a `reach`, each walk also stops past that x distance
    /// from the peak, but always takes in the first point past the peak (or past its
    /// flat top) on each side, so sparse or gapped data still gets a base,
    /// prominence and width.
    func prominence(at peak: Int, reach: Double? = nil) -> Prominence {
        let top = s[peak]
        let lowestX = reach.map { samples.x[peak] - $0 } ?? -.infinity
        let highestX = reach.map { samples.x[peak] + $0 } ?? .infinity
        // A flat top's ends, so the walks always get past the whole plateau.
        var plateauLow = peak, plateauHigh = peak
        while plateauLow > window.lowerBound && s[plateauLow - 1] == top { plateauLow -= 1 }
        while plateauHigh < window.upperBound - 1 && s[plateauHigh + 1] == top { plateauHigh += 1 }
        var left = peak
        var j = peak
        while j >= window.lowerBound && s[j] <= top && (samples.x[j] >= lowestX || j >= plateauLow - 1) {
            if s[j] < s[left] { left = j }
            j -= 1
        }
        var right = peak
        j = peak
        while j < window.upperBound && s[j] <= top && (samples.x[j] <= highestX || j <= plateauHigh + 1) {
            if s[j] < s[right] { right = j }
            j += 1
        }
        let base = max(s[left], s[right])
        return Prominence(value: top - base, base: base, left: left, right: right)
    }

    /// Keep the tallest peaks, removing any lower peak closer than `minimumDistance`.
    func thinned(_ peaks: [Int], minimumDistance: Double) -> [Int] {
        var keep = Array(repeating: true, count: peaks.count)
        let priority = peaks.indices.sorted { s[peaks[$0]] > s[peaks[$1]] || (s[peaks[$0]] == s[peaks[$1]] && $0 < $1) }
        for p in priority where keep[p] {
            if Task.isCancelled { return [] }
            let x = samples.x[peaks[p]]
            var k = p - 1
            while k >= 0 && x - samples.x[peaks[k]] < minimumDistance {
                if k.isMultiple(of: 1024), Task.isCancelled { return [] }
                keep[k] = false; k -= 1
            }
            k = p + 1
            while k < peaks.count && samples.x[peaks[k]] - x < minimumDistance {
                if k.isMultiple(of: 1024), Task.isCancelled { return [] }
                keep[k] = false; k += 1
            }
        }
        return peaks.indices.filter { keep[$0] }.map { peaks[$0] }
    }

    /// Vertex of the parabola through the peak point and its two neighbours, in the
    /// flipped frame. Falls back to the sample itself on a flat top or at an edge.
    func refined(at i: Int) -> (x: Double, top: Double) {
        let fallback = (samples.x[i], s[i])
        guard i > 0, i + 1 < samples.count else { return fallback }
        let (x0, x1, x2) = (samples.x[i - 1], samples.x[i], samples.x[i + 1])
        let (s0, s1, s2) = (s[i - 1], s[i], s[i + 1])
        guard x0 < x1, x1 < x2, s0 != s1, s2 != s1 else { return fallback }
        let slope01 = (s1 - s0) / (x1 - x0)
        let slope12 = (s2 - s1) / (x2 - x1)
        let curvature = (slope12 - slope01) / (x2 - x0)
        guard curvature < 0 else { return fallback }
        let vertex = (x0 + x1) / 2 - slope01 / (2 * curvature)
        guard vertex > x0, vertex < x2 else { return fallback }
        let top = s0 + slope01 * (vertex - x0) + curvature * (vertex - x0) * (vertex - x1)
        return (vertex, top)
    }

    /// Half-height crossings on each side of sorted index `i`.
    ///
    /// The walk outward stops at the peak's prominence bases (found within `reach`
    /// of the peak when one is given). Without that stop, a
    /// fixed baseline below the valley between two overlapping bands would carry the
    /// walk over the neighbouring band and report a width spanning both; stopping
    /// returns `nil` instead, which is the honest answer.
    func width(atSorted i: Int, top: Double, reference: HalfHeightReference, reach: Double? = nil) -> PeakWidth? {
        let bases = prominence(at: i, reach: reach)
        let referenceS: Double = switch reference {
        case .baseline(let y): y * direction.sign
        case .prominenceBase: bases.base
        }
        guard top > referenceS else { return nil }
        let level = (top + referenceS) / 2
        let lowest = bases.left
        let highest = bases.right

        var j = i
        while j > lowest && s[j] > level { j -= 1 }
        guard s[j] <= level, j < i else { return nil }
        let left = crossing(from: j, to: j + 1, level: level)

        j = i
        while j < highest && s[j] > level { j += 1 }
        guard s[j] <= level, j > i else { return nil }
        let right = crossing(from: j - 1, to: j, level: level)

        return PeakWidth(level: level * direction.sign, left: left, right: right)
    }

    func crossing(from a: Int, to b: Int, level: Double) -> Double {
        let (xa, xb, sa, sb) = (samples.x[a], samples.x[b], s[a], s[b])
        guard sa != sb else { return xa }
        return xa + (level - sa) / (sb - sa) * (xb - xa)
    }
}

extension Spectrum {
    /// Whether the bands look like dips from a high background, as in transmittance:
    /// the median y sits in the top 40% of the y range. The range runs from the 2nd
    /// to the 98th percentile, so a few spikes or dropouts do not decide it. See
    /// ``alignmentBandDirection``.
    public var bandsLikelyPointDown: Bool {
        let ys = yValues.filter(\.isFinite).sorted()
        guard !ys.isEmpty else { return false }
        let low = ys[ys.count / 50], high = ys[ys.count - 1 - ys.count / 50]
        guard high > low else { return false }
        let median = ys[ys.count / 2]
        return median - low > 0.6 * (high - low)
    }

    /// The way bands point for one-band alignment. Absorbance and %T say so
    /// themselves. Intensity (a.u.) can be either, so data shaped like %T (dips
    /// from a high background) is searched for dips; otherwise a "band" would be
    /// the top between two dips, which need not move with the bands.
    public var alignmentBandDirection: PeakDirection {
        yUnit == .arbitrary && bandsLikelyPointDown ? .minima : PeakDirection.natural(for: yUnit)
    }
}
