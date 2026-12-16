import Foundation

/// A library search written up as a comparison: the ranked references with the
/// evidence behind each score, an outcome for the top of the list, and what is
/// needed to rerun it (options, policy, query and reference hashes).
///
/// Scores are squared correlations from 0 to 1. They measure shape similarity
/// over the shared range; they are not probabilities that the sample is the
/// reference, and the outcome thresholds are uncalibrated (`ComparisonPolicy`).
public struct ReferenceComparisonResult: Sendable, Hashable, Codable {
    /// Format of a saved comparison. A higher number was written by a newer SpectrumKit.
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    /// The tool that wrote it ("spectrumkit 0.1.7"); nil when the caller did not say.
    public var software: String?
    /// `ReferenceEntry.hash(of:)` of the query spectrum as compared.
    public var queryHash: String
    public var queryName: String
    /// The query's wavenumber range inside the search range, before exclusions.
    public var queryRange: ClosedRange<Double>?
    public var library: LibraryFingerprint
    public var options: ReferenceComparisonOptions
    public var outcome: ComparisonOutcome
    /// Best first, by the ranking score; the first `options.evidenceCount` carry evidence.
    public var candidates: [ReferenceCandidate]
    public var crossMethod: CrossMethodAgreement
    public var technique: TechniqueSummary
    /// Fixed caveats that travel with every result.
    public var notes: [String]

    public static let standardNotes = [
        "Scores are squared correlations (0 to 1) of spectral shape; they are not probabilities of identity.",
        "Outcome thresholds are UNCALIBRATED: no out-of-library, mixture or independent-instrument data has been used to set them.",
        "A best match is the most similar reference in this library, which may not contain the sample's material.",
        "Mixtures and formulations can match their matrix or excipient rather than the active ingredient.",
        "Interpolating onto the common grid does not restore resolution the coarser spectrum lacks.",
        "Residual regions are computed in absorbance after a least-squares scale and offset of the reference; they mark where the shapes differ, not band assignments. Pairs in arbitrary intensity (Raman counts, for example) get no residual.",
    ]
}

/// Which references were searched: their count and a SHA-256 over every entry's
/// id, content hash, stated technique and resolution, in id order. Those are all
/// the comparison reads (ties in score break by id, so order does not matter).
/// Equal fingerprints mean the same references with the same spectra and the
/// same technique and resolution; the library has no other version number.
public struct LibraryFingerprint: Sendable, Hashable, Codable {
    public var entryCount: Int
    public var digest: String

    public init(entries: [ReferenceEntry]) {
        entryCount = entries.count
        var hasher = SHA256Digest.Hasher()
        for entry in entries.sorted(by: { $0.id < $1.id }) {
            let technique = entry.provenance.technique ?? ""
            let resolution = entry.provenance.resolution.map { String($0) } ?? ""
            hasher.update(Array("\(entry.id)\u{0}\(entry.contentHash)\u{0}\(technique)\u{0}\(resolution)\n".utf8))
        }
        digest = hasher.hex()
    }
}

/// What the top of the ranked list supports.
public struct ComparisonOutcome: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable {
        /// The top eligible reference beats the next by at least the margin and
        /// scores at or above the floor. Still a candidate to confirm by eye and
        /// with other evidence, not an identification.
        case candidate
        /// Several eligible references score within the margin of the top one.
        case ambiguous
        /// The top eligible score is below the floor.
        case noConfidentMatch
        /// Nothing could be assessed: no reference overlaps enough, or every one
        /// covers too little of the query or was measured with another technique.
        case notAssessed
    }

    public var kind: Kind
    /// The candidate, or every reference within the margin (best first). Empty
    /// for `noConfidentMatch` and `notAssessed`.
    public var entryIDs: [String]
    /// Top eligible score minus the next eligible score; nil with fewer than two.
    public var topMargin: Double?
    /// One sentence saying why.
    public var reason: String
    /// Mirrors `ComparisonPolicy.calibrated`; false for every shipped policy.
    public var calibrated: Bool
}

/// One reference ranked against the query.
public struct ReferenceCandidate: Sendable, Hashable, Codable {
    public var rank: Int
    public var entryID: String
    public var name: String
    public var contentHash: String
    /// The ranking score (weighted mean over `options.methods`).
    public var score: Double
    /// Whether this reference can take part in the outcome; see `ineligibleReasons`.
    public var eligible: Bool
    public var ineligibleReasons: [String]
    public var techniqueFamily: TechniqueFamily
    public var techniqueCompatibility: TechniqueCompatibility
    public var coverage: Coverage
    /// Present for the first `options.evidenceCount` candidates.
    public var evidence: ReferenceEvidence?
}

/// How much of the query a reference lets the comparison see.
public struct Coverage: Sendable, Hashable, Codable {
    /// The wavenumber range both spectra cover, inside the search range.
    public var shared: ClosedRange<Double>
    /// Excluded ranges that fall inside `shared`, clipped to it.
    public var excluded: [ClosedRange<Double>]
    /// cm⁻¹ actually compared: `shared` minus `excluded`.
    public var comparedWidth: Double
    /// `comparedWidth` over the query's own compared width (its range inside the
    /// search range, minus exclusions). 1 means the reference covers all of it.
    public var fractionOfQuery: Double
}

/// The detail behind one candidate's score.
public struct ReferenceEvidence: Sendable, Hashable, Codable {
    /// Each method's own score (`ReferenceMatchMethod.identifier` → score); a
    /// method that cannot score the pair is missing.
    public var methodScores: [String: Double]
    public var resolution: ResolutionComparison
    public var residual: ResidualSummary?
    public var provenance: CandidateProvenance
}

/// The reference's own description, so the person sees what was measured.
public struct CandidateProvenance: Sendable, Hashable, Codable {
    public var technique: String?
    public var resolution: Double?
    public var instrument: String?
    public var sampleDescription: String?
    public var source: String
    public var license: String?
    public var attribution: String?

    init(_ provenance: ReferenceProvenance) {
        technique = provenance.technique
        resolution = provenance.resolution
        instrument = provenance.instrument
        sampleDescription = provenance.sampleDescription
        source = provenance.source
        license = provenance.license
        attribution = provenance.attribution
    }
}

/// Query minus the reference after the reference is scaled and offset to fit the
/// query by least squares, on the common grid in absorbance, outside the
/// excluded ranges.
public struct ResidualSummary: Sendable, Hashable, Codable {
    /// Grid points the residual rests on.
    public var points: Int
    /// Root mean square residual, in the query's absorbance units.
    public var rms: Double
    /// `rms` over the query's standard deviation: 0 for an exact fit, about 1
    /// when the reference explains none of the query's shape.
    public var relativeRMS: Double?
    /// Fitted reference = offset + scale × reference. A scale of 0 means the
    /// reference correlates negatively and was given no weight.
    public var scale: Double
    public var offset: Double
    /// Residuals beyond this count towards a region: the larger of 2 × rms and 5 %
    /// of the query's peak-to-peak range.
    public var threshold: Double
    /// Where the query absorbs more than the fitted reference: bands the reference
    /// lacks. Largest area first.
    public var queryExcess: [ResidualRegion]
    /// Where the fitted reference absorbs more than the query: reference bands
    /// the query lacks. Largest area first.
    public var referenceExcess: [ResidualRegion]
}

public struct ResidualRegion: Sendable, Hashable, Codable {
    public var range: ClosedRange<Double>
    /// Wavenumber of the largest residual in the region.
    public var peak: Double
    /// The residual there (positive for query excess, negative for reference excess).
    public var peakResidual: Double
    /// Sum of |residual| × grid step over the region (absorbance · cm⁻¹).
    public var area: Double
}

/// Whether the absorbance and first-derivative rankings put the same reference
/// first among the eligible ones. A diagnostic only: agreement does not make a
/// match right, and disagreement often means baseline or band-shape effects.
public struct CrossMethodAgreement: Sendable, Hashable, Codable {
    public enum Status: String, Sendable, Hashable, Codable {
        case agree
        case disagree
        /// One method scored no eligible reference.
        case notAssessed
    }

    public var status: Status
    public var absorbanceTop: String?
    public var absorbanceScore: Double?
    public var firstDerivativeTop: String?
    public var firstDerivativeScore: Double?
}

/// What the technique policy did, so nothing is dropped silently.
public struct TechniqueSummary: Sendable, Hashable, Codable {
    public struct Stratum: Sendable, Hashable, Codable {
        public var family: TechniqueFamily
        /// References of this family that were scored.
        public var count: Int
        public var bestEntryID: String?
        public var bestScore: Double?
    }

    public var query: TechniqueFamily
    public var policy: TechniquePolicy
    /// The best scored reference of each family, unknown included.
    public var strata: [Stratum]
    /// Ids the technique policy left out before scoring.
    public var excludedByPolicy: [String]
    /// References that could not be scored at all (too little overlap, flat, or
    /// arbitrary intensity against absorbance).
    public var unscored: [String]
}
