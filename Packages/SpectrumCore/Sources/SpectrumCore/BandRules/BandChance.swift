import Foundation

// How much one found band says about a group: the chance that a spectrum without the
// group still has a qualifying peak there, from how crowded that part of a typical
// mid-IR spectrum is. SCORING.md ("Evidence") explains the model and where the
// numbers come from.

/// How many picked peaks a typical mid-IR spectrum has per cm⁻¹, by region and by
/// how strong they are relative to the strongest peak.
///
/// Measured on the 24 real spectra of the band-rule benchmark
/// (Tests/…/Fixtures/BandBenchmark), peaks picked as `Spectrum.assignBands` does,
/// counting peaks in each region over all spectra regardless of what the samples
/// contain. The sample mix leans towards proteins and polysaccharides, which
/// crowds 1500–1700 cm⁻¹ more than, say, a set of synthetic small molecules would.
public struct BandBackground: Sendable, Hashable, Codable {
    public struct Region: Sendable, Hashable, Codable {
        public var range: ClosedRange<Double>
        /// Peaks per cm⁻¹ of any strength, at least ``BandScoringOptions/mediumFraction``,
        /// and at least ``BandScoringOptions/strongFraction`` of the strongest peak.
        public var any: Double
        public var medium: Double
        public var strong: Double
        /// Share of the region's peaks (at least `mediumAt` strong) narrower than
        /// ``BandScoringOptions/sharpMaximumWidth``, and at least
        /// ``BandScoringOptions/broadMinimumWidth`` wide.
        public var sharpShare: Double
        public var broadShare: Double

        public init(
            _ range: ClosedRange<Double>, any: Double, medium: Double, strong: Double,
            sharpShare: Double, broadShare: Double
        ) {
            self.range = range
            self.any = any
            self.medium = medium
            self.strong = strong
            self.sharpShare = sharpShare
            self.broadShare = broadShare
        }
    }

    public var regions: [Region]
    /// The relative strengths the `medium` and `strong` densities were counted at.
    public var mediumAt: Double
    public var strongAt: Double
    /// Above `strongAt`: share of peaks at least this strong, as a fraction of those
    /// at least `strongAt` strong, as (relative strength, share) low to high.
    public var strongTail: [StrengthShare]

    public struct StrengthShare: Sendable, Hashable, Codable {
        public var strength: Double
        public var share: Double
        public init(_ strength: Double, _ share: Double) {
            self.strength = strength
            self.share = share
        }
    }

    public init(
        regions: [Region], mediumAt: Double, strongAt: Double, strongTail: [StrengthShare]
    ) {
        self.regions = regions
        self.mediumAt = mediumAt
        self.strongAt = strongAt
        self.strongTail = strongTail
    }

    /// The densities measured on the benchmark spectra: peaks per 100 cm⁻¹ of any
    /// strength, medium and strong in the comments, then the sharp and broad shares.
    /// Regions with no broad peaks in the benchmark get 0.02 so one broad peak there
    /// is not treated as near impossible.
    public static let typical = BandBackground(
        regions: [
            Region(600...900, any: 0.0119, medium: 0.0081, strong: 0.0036, sharpShare: 0.90, broadShare: 0.03),   // 1.2, 0.8, 0.36
            Region(900...1200, any: 0.0100, medium: 0.0074, strong: 0.0044, sharpShare: 0.77, broadShare: 0.17),  // 1.0, 0.74, 0.44
            Region(1200...1500, any: 0.0131, medium: 0.0082, strong: 0.0036, sharpShare: 0.83, broadShare: 0.05), // 1.3, 0.82, 0.36
            Region(1500...1700, any: 0.0217, medium: 0.0127, strong: 0.0075, sharpShare: 0.66, broadShare: 0.08), // 2.2, 1.3, 0.75
            Region(1700...1800, any: 0.0163, medium: 0.0054, strong: 0.0029, sharpShare: 1.00, broadShare: 0.02), // 1.6, 0.54, 0.29
            Region(1800...2800, any: 0.0045, medium: 0.0008, strong: 0.0002, sharpShare: 0.73, broadShare: 0.13), // 0.45, 0.08, 0.02
            Region(2800...3000, any: 0.0052, medium: 0.0033, strong: 0.0010, sharpShare: 0.38, broadShare: 0.44), // 0.52, 0.33, 0.10
            Region(3000...3700, any: 0.0075, medium: 0.0030, strong: 0.0009, sharpShare: 0.66, broadShare: 0.30), // 0.75, 0.30, 0.09
            Region(3700...4000, any: 0.0157, medium: 0.0081, strong: 0.0010, sharpShare: 1.00, broadShare: 0.02), // 1.6, 0.81, 0.10
        ],
        mediumAt: 0.08,
        strongAt: 0.25,
        strongTail: [
            StrengthShare(0.25, 1), StrengthShare(0.35, 0.72), StrengthShare(0.5, 0.49),
            StrengthShare(0.7, 0.29), StrengthShare(0.9, 0.18), StrengthShare(1, 0.15),
        ],
    )

    /// Probability that a spectrum without the group has a peak that would match this
    /// band anyway: 1 − e^(−expected number of such peaks). The expected number is the
    /// density of peaks at least `strength` strong (relative to the strongest peak),
    /// summed over the band's range widened by half the position tolerance on each
    /// side, times the region's share of peaks with the band's width. Kept between 0.01 and 0.99.
    ///
    /// `strength` is the found peak's relative strength; when it is unknown the band's
    /// own class is used (strong `strongAt`, medium `mediumAt`, weak and variable 0).
    public func chance(of band: ExpectedBand, strength: Double?, positionTolerance: Double) -> Double {
        let classLevel: Double = switch band.strength {
        case .strong: strongAt
        case .medium: mediumAt
        case .weak, .variable: 0
        }
        let level = strength ?? classLevel
        let low = band.range.lowerBound - positionTolerance / 2
        let high = band.range.upperBound + positionTolerance / 2
        var expected = 0.0
        for region in regions {
            let overlap = min(high, region.range.upperBound) - max(low, region.range.lowerBound)
            guard overlap > 0 else { continue }
            let share = switch band.width {
            case .sharp: region.sharpShare
            case .broad: region.broadShare
            case .any: 1.0
            }
            expected += density(region, atLeast: level) * overlap * share
        }
        return min(0.99, max(0.01, 1 - exp(-expected)))
    }

    /// Peaks per cm⁻¹ at least `strength` strong: log-linear between the three counted
    /// levels, then the strong density scaled by ``strongTail``.
    func density(_ region: Region, atLeast strength: Double) -> Double {
        func between(_ a: Double, _ b: Double, _ t: Double) -> Double {
            guard a > 0, b > 0 else { return a + (b - a) * t }
            return exp(log(a) + (log(b) - log(a)) * t)
        }
        if strength <= 0 { return region.any }
        if strength <= mediumAt { return between(region.any, region.medium, strength / mediumAt) }
        if strength <= strongAt { return between(region.medium, region.strong, (strength - mediumAt) / (strongAt - mediumAt)) }
        guard let last = strongTail.last else { return region.strong }
        if strength >= last.strength { return region.strong * last.share }
        for (a, b) in zip(strongTail, strongTail.dropFirst()) where strength <= b.strength {
            let t = (strength - a.strength) / (b.strength - a.strength)
            return region.strong * (a.share + (b.share - a.share) * t)
        }
        return region.strong * last.share
    }
}
