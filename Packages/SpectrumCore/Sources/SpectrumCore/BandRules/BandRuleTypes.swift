import Foundation

// What BandRuleScorer (BandRuleScorer.swift) takes and returns: observed peaks,
// scoring options, per-band evidence, matches and the report.

/// A peak as the band rules see it: a position in cm⁻¹, how strong it is, and how wide.
public struct ObservedBand: Sendable, Hashable, Codable {
    /// Position in cm⁻¹.
    public var position: Double
    /// Size of the peak in absorbance (or the spectrum's y units for non-`%T` spectra),
    /// ≥ 0. Only ratios between peaks are used; `Spectrum.assignBands` converts `%T` to
    /// absorbance (masking `<= 0%T` points) so prominence ratios and FWHM are not
    /// distorted by exponential `%T`.
    public var strength: Double
    /// Full width at half maximum in cm⁻¹, if it was measured.
    public var fwhm: Double?
    /// Where the half-height crossings are, in cm⁻¹, low to high. Used to shade the band.
    public var extent: ClosedRange<Double>?

    public init(position: Double, strength: Double, fwhm: Double? = nil, extent: ClosedRange<Double>? = nil) {
        self.position = position
        self.strength = max(0, strength)
        self.fwhm = fwhm
        self.extent = extent
    }

    /// Converts a picked peak to cm⁻¹. Wavelength axes are converted point by point
    /// (ν̃ = 10⁷ / λ[nm] = 10⁴ / λ[µm]), so the width is measured between the converted
    /// half-height crossings rather than scaled.
    public init(peak: PeakResult, xUnit: XUnit) {
        let convert: (Double) -> Double = switch xUnit {
        // A Raman shift is a vibrational wavenumber already, and pixels are kept as
        // they are; `assignBands` matches nothing on either axis.
        case .wavenumber, .ramanShift, .pixel: { $0 }
        case .wavelengthNanometers: { 1e7 / $0 }
        case .wavelengthMicrometers: { 1e4 / $0 }
        case .electronVolts, .kiloElectronVolts, .terahertz: { XAxisConversion.wavenumber($0, from: xUnit) ?? .nan }
        }
        var extent: ClosedRange<Double>?
        if let width = peak.width {
            let a = convert(width.left)
            let b = convert(width.right)
            if a.isFinite, b.isFinite { extent = min(a, b)...max(a, b) }
        }
        self.init(
            position: convert(peak.position),
            strength: peak.prominence,
            fwhm: extent.map { $0.upperBound - $0.lowerBound },
            extent: extent
        )
    }
}

/// Settings for scoring. The defaults are documented, with their reasons, in SCORING.md.
public struct BandScoringOptions: Sendable, Hashable, Codable {
    /// A peak this far outside an expected range (cm⁻¹) still counts, with a score that
    /// falls linearly from 1 at the range edge to 0 at this distance.
    public var positionTolerance: Double
    /// A "strong" band should be at least this fraction of the strongest peak.
    public var strongFraction: Double
    /// A "medium" band should be at least this fraction of the strongest peak.
    public var mediumFraction: Double
    /// A "broad" band should be at least this wide (FWHM, cm⁻¹).
    public var broadMinimumWidth: Double
    /// A "sharp" band should be at most this wide (FWHM, cm⁻¹).
    public var sharpMaximumWidth: Double
    /// Lowest strength or width factor a band in range can get. Keeps a weak or
    /// misshapen band from counting as absent when overlap may be distorting it.
    public var factorFloor: Double
    /// A band whose combined score is below this counts as not found.
    public var minimumBandScore: Double
    /// Confidence multiplier for a rule when a conflicting rule shares one of its
    /// primary peaks and explains more of the spectrum.
    public var ambiguityPenalty: Double
    /// Matches below this confidence are dropped from the report entirely.
    public var minimumConfidence: Double
    /// How likely a group is to be present before its bands are looked at: the share
    /// of (sample, group) pairs that are present in the band-rule benchmark.
    public var prior: Double
    /// Highest confidence a rule can reach when only one of its bands is found. One
    /// band in the right place is a hint, not an assignment.
    public var singleBandCap: Double
    /// A found peak stronger than this (relative to the strongest) counts as no more
    /// surprising than one this strong. Some peak has to be the strongest, and it is
    /// usually in the crowded fingerprint region, so "the strongest peak is here" is
    /// weaker evidence than the background counts alone suggest.
    public var strengthCreditCap: Double
    /// How crowded each part of a typical spectrum is, which sets how much a found
    /// band counts (``BandBackground/chance(of:positionTolerance:)``).
    public var background: BandBackground
    /// Only peaks in this range (cm⁻¹) can be the "strongest peak" that relative
    /// strengths are measured against. Detector-edge artefacts below 600 cm⁻¹ are
    /// often the tallest peaks in a file and would make every real band look weak.
    public var referenceRange: ClosedRange<Double>
    /// Peaks here are left out of the reference too: atmospheric CO₂ (about 2350 cm⁻¹)
    /// after a poor background subtraction.
    public var referenceExclusion: ClosedRange<Double>

    public init(
        positionTolerance: Double = 15,
        strongFraction: Double = 0.4,
        mediumFraction: Double = 0.08,
        broadMinimumWidth: Double = 100,
        sharpMaximumWidth: Double = 50,
        factorFloor: Double = 0.3,
        minimumBandScore: Double = 0.2,
        ambiguityPenalty: Double = 0.5,
        minimumConfidence: Double = 0.05,
        prior: Double = 0.12,
        singleBandCap: Double = 0.5,
        strengthCreditCap: Double = 0.5,
        background: BandBackground = .typical,
        referenceRange: ClosedRange<Double> = 600...4000,
        referenceExclusion: ClosedRange<Double> = 2280...2400
    ) {
        self.positionTolerance = positionTolerance
        self.strongFraction = strongFraction
        self.mediumFraction = mediumFraction
        self.broadMinimumWidth = broadMinimumWidth
        self.sharpMaximumWidth = sharpMaximumWidth
        self.factorFloor = factorFloor
        self.minimumBandScore = minimumBandScore
        self.ambiguityPenalty = ambiguityPenalty
        self.minimumConfidence = minimumConfidence
        self.prior = prior
        self.singleBandCap = singleBandCap
        self.strengthCreditCap = strengthCreditCap
        self.background = background
        self.referenceRange = referenceRange
        self.referenceExclusion = referenceExclusion
    }
}

/// How one expected band fared.
public struct BandEvidence: Sendable, Hashable {
    public enum Status: String, Sendable, Hashable {
        case found
        /// The spectrum covers the range but no peak fits well enough.
        case missing
        /// The spectrum does not reach this range, so the band neither helps nor hurts.
        case notMeasured
    }

    public var band: ExpectedBand
    public var status: Status
    /// The peak used for this band, if any.
    public var peak: ObservedBand?
    /// 1 inside the expected range, falling to 0 at ``BandScoringOptions/positionTolerance`` outside it.
    public var positionScore: Double
    public var strengthScore: Double
    public var widthScore: Double
    /// Peak strength as a fraction of the strongest peak.
    public var relativeStrength: Double?
    /// position × strength × width; 0 when missing.
    public var score: Double
    /// Probability that a spectrum without the group would still have a peak matching
    /// this band (``BandBackground/chance(of:positionTolerance:)``). 0 when not measured.
    public var chance: Double
    /// Natural log of how much this band multiplies the odds that the group is
    /// present: positive when found, negative when missing, 0 when not measured.
    public var evidence: Double
    /// Id of a more confident rule that uses the same peak, which lowers how much this
    /// band counts.
    public var explainedBy: String?
    /// One sentence saying what was expected and what was found.
    public var explanation: String
}

/// One rule's verdict on a spectrum.
public struct BandRuleMatch: Sendable, Hashable, Identifiable {
    public var rule: BandRule
    /// Confidence from 0 to 1 after the ambiguity penalty. Calibrated on the band-rule
    /// benchmark (SCORING.md), so across those spectra the share of groups really
    /// present tracks the confidence shown; it is not a measured probability for a new
    /// sample.
    public var confidence: Double
    /// Confidence before any ambiguity penalty.
    public var baseConfidence: Double
    /// Sum of weight × band score over the found bands: how much of the spectrum this
    /// rule explains. The last tie-breaker when conflicts are settled.
    public var explainedWeight: Double
    public var evidence: [BandEvidence]
    /// Ids of conflicting rules that matched the same primary peak.
    public var alternatives: [String]
    /// Whether a conflicting rule won on the same peak, lowering this one.
    public var isPenalized: Bool
    /// Sentences explaining the confidence, most important first.
    public var explanation: [String]

    public var id: String { rule.id }

    /// The peak the rule's first primary band matched; the label sits here.
    public var primaryPeak: ObservedBand? {
        evidence.first { $0.band.role == .primary }?.peak
    }

    /// Expected bands found, out of the bands the spectrum covers ("2 of 3").
    public var foundCount: Int { evidence.filter { $0.status == .found }.count }
    public var measuredCount: Int { evidence.filter { $0.status != .notMeasured }.count }
    public var supportSummary: String { "\(foundCount) of \(measuredCount)" }

    /// A tentative assignment for the project, placed on the primary peak (its
    /// half-height span when measured) with the other found bands as support.
    public func assignment(entryID: UUID?, markerSetID: UUID? = nil, id: UUID = UUID()) -> BandAssignment {
        let used = evidence.compactMap(\.peak)
        let supporting = used.dropFirst().map(Self.location)
        return BandAssignment(
            id: id,
            entryID: entryID,
            location: primaryPeak.map(Self.location) ?? .range(rule.primaryBands[0].range),
            groupName: rule.group,
            ruleID: rule.id,
            markerSetID: markerSetID,
            confidence: confidence,
            supportingBands: Array(supporting),
            isUserEdited: false
        )
    }

    private static func location(_ peak: ObservedBand) -> BandLocation {
        if let extent = peak.extent { .range(extent) } else { .position(peak.position) }
    }
}

/// Everything the rules found in one spectrum: what the band report and the likely
/// groups card show.
public struct BandRuleReport: Sendable, Hashable {
    /// Matches, highest confidence first.
    public var matches: [BandRuleMatch]
    /// All peaks that were scored.
    public var peaks: [ObservedBand]
    /// Peaks no reported match used.
    public var unassignedPeaks: [ObservedBand]
    public var catalogVersion: String

    /// Matches at or above `threshold` (the likely groups card uses 0.6).
    public func likely(threshold: Double = 0.6) -> [BandRuleMatch] {
        matches.filter { $0.confidence >= threshold }
    }

    /// How many matches sit below `threshold` ("2 hidden below 60%").
    public func hiddenCount(threshold: Double = 0.6) -> Int {
        matches.count - likely(threshold: threshold).count
    }
}
