import Foundation

/// How a sample is compared with each reference.
public enum ReferenceMatchMethod: String, Sendable, Hashable, Codable, CaseIterable {
    /// Squared correlation of the first derivatives (slope against wavenumber) of
    /// both spectra in absorbance. A sloping or offset baseline adds little to a
    /// derivative, so this ranks references by band positions and shapes. The
    /// default: it identified 275 of 293 held-out spectra in the known-answer
    /// tests, against 269 for absorbance (`ReferenceSearchValidationTests`).
    case firstDerivative
    /// Squared correlation of the spectra in absorbance, the same hit quality as
    /// ``SpectralSimilarity/hitQuality(_:_:points:minimumOverlap:)``.
    case absorbance

    public var displayName: String {
        switch self {
        case .firstDerivative: "First derivative"
        case .absorbance: "Absorbance"
        }
    }

    /// The name a saved identification and the command line use: `first-derivative`
    /// or `absorbance`.
    public var identifier: String {
        switch self {
        case .firstDerivative: "first-derivative"
        case .absorbance: "absorbance"
        }
    }

    /// The method an ``identifier`` names; nil for a name this version does not know.
    public init?(identifier: String) {
        guard let method = Self.allCases.first(where: { $0.identifier == identifier }) else { return nil }
        self = method
    }
}

public struct ReferenceSearchOptions: Sendable, Hashable, Codable {
    public var method: ReferenceMatchMethod
    /// Points on the shared wavenumber grid.
    public var points: Int
    /// A reference must share at least this many cm⁻¹ with the sample.
    public var minimumOverlap: Double
    /// Compare only inside this wavenumber range; nil uses all the shared range.
    /// The default starts at 650 cm⁻¹ because below that many detectors and ATR
    /// crystals are mostly noise, and a derivative turns noise into large values:
    /// in the known-answer tests the whole shared range identified 257 of 293
    /// held-out spectra, against 275 for 650–4000 cm⁻¹.
    public var range: ClosedRange<Double>?
    /// Wavenumber ranges left out of the comparison, such as atmospheric CO₂
    /// (2280–2400 cm⁻¹) or a solvent band.
    public var excludedRanges: [ClosedRange<Double>]
    /// Hits scoring below this are dropped.
    public var minimumScore: Double
    /// Keep at most this many hits; nil keeps all.
    public var limit: Int?

    public init(
        method: ReferenceMatchMethod = .firstDerivative,
        points: Int = 1_024,
        minimumOverlap: Double = 200,
        range: ClosedRange<Double>? = ReferenceSearchOptions.defaultRange,
        excludedRanges: [ClosedRange<Double>] = [ReferenceSearchOptions.carbonDioxideRange],
        minimumScore: Double = 0,
        limit: Int? = nil
    ) {
        self.method = method
        self.points = points
        self.minimumOverlap = minimumOverlap
        self.range = range
        self.excludedRanges = excludedRanges
        self.minimumScore = minimumScore
        self.limit = limit
    }

    public static let defaultRange: ClosedRange<Double> = 650...4_000

    /// The atmospheric CO₂ stretch, left out by default: it changes with the
    /// background, not the sample.
    public static let carbonDioxideRange: ClosedRange<Double> = 2_280...2_400
}

/// One reference ranked against a sample.
public struct ReferenceHit: Sendable, Hashable, Codable, Identifiable {
    public var entryID: String
    public var name: String
    /// 0 to 1; 1 means the same shape up to scale and offset.
    public var score: Double
    /// The wavenumber range the comparison used.
    public var overlap: ClosedRange<Double>
    /// The entry's content hash, so a project can record exactly what it matched.
    public var contentHash: String

    public var id: String { entryID }
}

/// Ranks library entries against a sample spectrum.
public enum ReferenceSearch {
    /// Best match first. References that share too little range with the sample
    /// (after excluded ranges), are flat there, or are arbitrary intensity when the
    /// sample is not (or the other way round) are left out. Ties keep the
    /// library's order.
    public static func rank(
        _ sample: Spectrum,
        against entries: [ReferenceEntry],
        options: ReferenceSearchOptions = ReferenceSearchOptions()
    ) -> [ReferenceHit] {
        let sampled = SpectralSimilarity.Sampled(sample)
        let scored: [(index: Int, hit: ReferenceHit)] = entries.enumerated().compactMap { index, entry in
            guard let (score, overlap) = score(sampled, SpectralSimilarity.Sampled(entry.spectrum), options: options),
                  score >= options.minimumScore else { return nil }
            return (index, ReferenceHit(entryID: entry.id, name: entry.name, score: score, overlap: overlap, contentHash: entry.contentHash))
        }
        let ranked = scored.sorted { $0.hit.score != $1.hit.score ? $0.hit.score > $1.hit.score : $0.index < $1.index }.map(\.hit)
        if let limit = options.limit { return Array(ranked.prefix(max(limit, 0))) }
        return ranked
    }

    // MARK: Weighted methods

    /// The methods that count, with weights scaled to sum to 1. A weight of 0, a
    /// negative or non-finite weight is ignored. A single method keeps weight
    /// exactly 1, so its score is unchanged.
    static func normalizedTerms(
        _ methods: [(method: ReferenceMatchMethod, weight: Double)]
    ) -> [(method: ReferenceMatchMethod, weight: Double)] {
        let counted = methods.filter { $0.weight.isFinite && $0.weight > 0 }
        // Scaled by the largest first, so weights near Double.greatestFiniteMagnitude
        // still sum to a finite number.
        guard let largest = counted.map(\.weight).max() else { return [] }
        let scaled = counted.map { ($0.method, $0.weight / largest) }
        let total = scaled.reduce(0) { $0 + $1.1 }
        guard total > 0, total.isFinite else { return [] }
        return scaled.map { ($0.0, $0.1 / total) }
    }

    /// Best match first, scoring each reference with several methods at once: the
    /// weighted mean of every method's own 0 to 1 score (so a weight of 0.7 and one of
    /// 0.3 give the same result as 7 and 3). A reference that any counted method
    /// cannot score is left out, so a mix never rests on fewer methods than asked.
    /// `options.method` is ignored; with one method this is `rank(_:against:options:)`
    /// with that method. No counted method gives no hits.
    public static func rank(
        _ sample: Spectrum,
        against entries: [ReferenceEntry],
        methods: [(method: ReferenceMatchMethod, weight: Double)],
        options: ReferenceSearchOptions = ReferenceSearchOptions()
    ) -> [ReferenceHit] {
        let terms = normalizedTerms(methods)
        guard !terms.isEmpty else { return [] }
        let sampled = SpectralSimilarity.Sampled(sample)
        let scored: [(index: Int, hit: ReferenceHit)] = entries.enumerated().compactMap { index, entry in
            guard let (score, overlap) = weightedScore(sampled, SpectralSimilarity.Sampled(entry.spectrum), terms: terms, options: options),
                  score >= options.minimumScore else { return nil }
            return (index, ReferenceHit(entryID: entry.id, name: entry.name, score: score, overlap: overlap, contentHash: entry.contentHash))
        }
        let ranked = scored.sorted { $0.hit.score != $1.hit.score ? $0.hit.score > $1.hit.score : $0.index < $1.index }.map(\.hit)
        if let limit = options.limit { return Array(ranked.prefix(max(limit, 0))) }
        return ranked
    }

    /// The weighted score and shared range of one sample against any other spectrum,
    /// the project-spectrum counterpart of `rank(_:against:methods:options:)`. Nil when
    /// a counted method cannot score the pair or the mean is below `options.minimumScore`.
    public static func match(
        _ sample: Spectrum,
        _ other: Spectrum,
        methods: [(method: ReferenceMatchMethod, weight: Double)],
        options: ReferenceSearchOptions = ReferenceSearchOptions()
    ) -> (score: Double, overlap: ClosedRange<Double>)? {
        let terms = normalizedTerms(methods)
        guard !terms.isEmpty,
              let match = weightedScore(SpectralSimilarity.Sampled(sample), SpectralSimilarity.Sampled(other), terms: terms, options: options),
              match.score >= options.minimumScore else { return nil }
        return match
    }

    static func weightedScore(
        _ sample: SpectralSimilarity.Sampled,
        _ reference: SpectralSimilarity.Sampled,
        terms: [(method: ReferenceMatchMethod, weight: Double)],
        options: ReferenceSearchOptions
    ) -> (score: Double, overlap: ClosedRange<Double>)? {
        var total = 0.0
        var overlap: ClosedRange<Double>?
        for term in terms {
            var options = options
            options.method = term.method
            guard let result = score(sample, reference, options: options) else { return nil }
            total += result.score * term.weight
            overlap = overlap ?? result.overlap
        }
        guard let overlap else { return nil }
        return (total, overlap)
    }

    /// Fewest grid points (or slopes) a score may rest on.
    static let minimumPoints = 16

    /// The score of one sample against one reference spectrum.
    public static func score(
        _ sample: Spectrum,
        _ reference: Spectrum,
        options: ReferenceSearchOptions = ReferenceSearchOptions()
    ) -> Double? {
        score(SpectralSimilarity.Sampled(sample), SpectralSimilarity.Sampled(reference), options: options)?.score
    }

    /// The score and shared range of one sample against any other spectrum, with the
    /// same rules as `rank`: how the band report ranks a project's other spectra next
    /// to library references. Nil when the pair cannot be compared or scores below
    /// `options.minimumScore`.
    public static func match(
        _ sample: Spectrum,
        _ other: Spectrum,
        options: ReferenceSearchOptions = ReferenceSearchOptions()
    ) -> (score: Double, overlap: ClosedRange<Double>)? {
        guard let match = score(SpectralSimilarity.Sampled(sample), SpectralSimilarity.Sampled(other), options: options),
              match.score >= options.minimumScore else { return nil }
        return match
    }

    static func score(
        _ sample: SpectralSimilarity.Sampled,
        _ reference: SpectralSimilarity.Sampled,
        options: ReferenceSearchOptions
    ) -> (score: Double, overlap: ClosedRange<Double>)? {
        // Absorbance and %T compare in absorbance; %R, Kubelka–Munk and arbitrary
        // intensity only compare against their own y unit.
        guard sample.isYUnitCompatible(with: reference) else { return nil }
        guard let pair = SpectralSimilarity.pairedAbsorbance(
            sample, reference, points: options.points, minimumOverlap: options.minimumOverlap, within: options.range
        ) else { return nil }
        let excluded = options.excludedRanges
        func isExcluded(_ wavenumber: Double) -> Bool { excluded.contains { $0.contains(wavenumber) } }

        var a: [Double] = [], b: [Double] = []
        switch options.method {
        case .absorbance:
            for i in pair.wavenumbers.indices where !isExcluded(pair.wavenumbers[i]) {
                a.append(pair.a[i])
                b.append(pair.b[i])
            }
        case .firstDerivative:
            // Slopes between adjacent unmasked grid points; a pair touching an excluded
            // range or spanning a masked non-positive %T gap is dropped so edges do not
            // become artificial derivative spikes.
            for i in pair.wavenumbers.indices.dropLast() {
                guard pair.gridIndices[i + 1] == pair.gridIndices[i] + 1 else { continue }
                let w0 = pair.wavenumbers[i], w1 = pair.wavenumbers[i + 1]
                guard w1 > w0, !isExcluded(w0), !isExcluded(w1) else { continue }
                a.append((pair.a[i + 1] - pair.a[i]) / (w1 - w0))
                b.append((pair.b[i + 1] - pair.b[i]) / (w1 - w0))
            }
        }
        // The overlap must still be wide enough once the excluded ranges are cut
        // out: a correlation over a handful of points is close to 1 by chance.
        let step = (pair.overlap.upperBound - pair.overlap.lowerBound) / Double(max(options.points - 1, 1))
        guard a.count >= minimumPoints, Double(a.count) * step >= options.minimumOverlap else { return nil }
        guard let score = SpectralSimilarity.squaredCorrelation(a, b) else { return nil }
        return (score, pair.overlap)
    }
}
