import Foundation

// The result of ``RecipeQualification/run(spectra:recipes:objective:groups:applier:)``.
// Codable and versioned so it can be printed as JSON now and saved beside a recipe
// later. Nothing in it is a probability, a calibrated uncertainty or a pass mark.

/// What a qualification concludes about one band, never chosen by smoothness.
public enum QualificationVerdict: String, Sendable, Hashable, Codable {
    /// Every recipe (other than the unchanged control) measured the band, and every
    /// pair agreed within the declared tolerance. Agreement is not correctness: the
    /// recipes may share the same bias, which the delta against the control shows.
    case consistent
    /// At least two recipes differ by more than the tolerance. The qualification
    /// abstains; ``QualificationOutcome/disagreements`` lists which.
    case candidatesDisagree
    /// The comparison could not be made: a recipe failed, the band is outside the
    /// data or too narrow for the grid, units differ, or fewer than two recipes ran.
    case notAssessed
}

/// Two candidates whose values differ by more than the tolerance.
public struct QualificationDisagreement: Sendable, Hashable, Codable {
    public var first: String
    public var second: String
    /// The difference that broke the tolerance: percent of the larger magnitude,
    /// or sampling intervals for centroid and position.
    public var difference: Double
    /// The spectrum it was seen in; nil in a per-spectrum outcome.
    public var spectrum: String?
}

/// The verdict for one band, in one spectrum or over all of them.
public struct QualificationOutcome: Sendable, Hashable, Codable {
    public var band: String
    public var verdict: QualificationVerdict
    /// Why it was not assessed, or what was missing beside a disagreement.
    public var reasons: [String]
    public var disagreements: [QualificationDisagreement]
    /// Largest pairwise difference among the recipes that measured the band, in the
    /// unit of ``toleranceUnit``; nil when fewer than two measured it.
    public var largestDifference: Double?
    public var tolerance: Double
    /// "percent" or "sampling intervals".
    public var toleranceUnit: String
}

/// One candidate as the result lists it. Index 0 is always the unchanged control.
public struct QualificationCandidateInfo: Sendable, Hashable, Codable {
    public var name: String
    public var isControl: Bool
    public var recipeID: UUID?
    public var recipeVersion: Int?
    /// Kinds of the enabled steps it runs, in order. Empty for the control.
    public var steps: [String]
}

/// One measurement of one band by one candidate.
public struct QualificationMeasurement: Sendable, Hashable, Codable {
    public var band: String
    public var value: Double?
    /// Why there is no value.
    public var notAssessedReason: String?
    /// value − control's value; nil without both, or when y units differ.
    public var deltaVsControl: Double?
    /// 100 · delta / |control| for area, height and FWHM; nil for positions or a zero control.
    public var deltaVsControlPercent: Double?
}

/// How much signal a recipe took away: raw minus processed on the raw grid.
public struct QualificationRemovedSignal: Sendable, Hashable, Codable {
    /// Raw points compared (outside excluded regions, inside the processed range).
    public var comparedPoints: Int
    /// Raw points inside excluded regions, left out by declaration.
    public var excludedPoints: Int
    /// Raw points outside the processed spectrum's x range: data a step deleted.
    public var deletedPoints: Int
    /// Whether the processed spectrum had to be interpolated onto the raw grid.
    public var interpolated: Bool
    public var rms: Double
    public var maxAbsolute: Double
    /// Share of the removed signal's sum of squares that falls inside the target
    /// bands. Compare with ``bandPointFraction``: a share well above it means the
    /// processing took most from where the measurement is.
    public var bandShare: Double?
    /// Share of the compared points that lie inside the target bands.
    public var bandPointFraction: Double
}

/// The processed spectrum in a declared band-free region.
public struct QualificationRegionResidual: Sendable, Hashable, Codable {
    public var region: String
    public var points: Int
    /// Mean processed y: the baseline level left there.
    public var mean: Double?
    /// RMS about that mean: structure left there.
    public var rmsAboutMean: Double?
    public var notAssessedReason: String?
}

/// One candidate run on one spectrum.
public struct QualificationCandidateRun: Sendable, Hashable, Codable {
    public var candidate: String
    public var failed: Bool
    /// The step failure, newer-schema refusal or other reason it produced nothing.
    public var failureReason: String?
    /// Non-fatal flags from the recipe run, other than raw quality (reported once).
    public var notes: [String]
    public var xUnit: XUnit?
    public var yUnit: YUnit?
    public var pointCount: Int?
    public var measurements: [QualificationMeasurement]
    /// Nil for the control, a failed run, or when units changed (``removedSignalNotAssessed``).
    public var removedSignal: QualificationRemovedSignal?
    public var removedSignalNotAssessed: String?
    public var referenceRegions: [QualificationRegionResidual]
}

/// One input spectrum's qualification.
public struct QualificationSpectrumResult: Sendable, Hashable, Codable {
    public var id: UUID
    public var name: String
    public var xUnit: XUnit
    public var yUnit: YUnit
    /// Median spacing of the raw x values; nil when it could not be found.
    public var samplingInterval: Double?
    /// Raw quality checks, run once on the spectrum as given.
    public var rawQuality: QualityReport
    public var candidates: [QualificationCandidateRun]
    public var outcomes: [QualificationOutcome]
}

/// Between-replicate spread of one candidate's measurement of one band.
public struct QualificationReplicateSummary: Sendable, Hashable, Codable {
    public var group: String
    public var candidate: String
    public var band: String
    /// Members that gave a value, of ``memberCount``.
    public var measuredCount: Int
    public var memberCount: Int
    /// Mean, SD and RSD (with its Student-t interval) of the members' values; nil
    /// when none gave one or the members' units differ. SD and RSD are nil below two values.
    public var statistics: SummaryStatistics?
    /// Why there are no statistics although members gave values (mixed units).
    public var notAssessedReason: String?
}

public struct RecipeQualificationResult: Sendable, Hashable, Codable {
    /// Raise when a field changes meaning or a required field is added.
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var objective: QualificationObjective
    public var candidates: [QualificationCandidateInfo]
    public var spectra: [QualificationSpectrumResult]
    /// One outcome per band over every spectrum: disagreement anywhere wins, then
    /// anything not assessed; consistent only when every spectrum is.
    public var outcomes: [QualificationOutcome]
    public var replicates: [QualificationReplicateSummary]
    /// Problems that stopped the whole qualification (an unusable objective, no
    /// spectra); every band is then not assessed.
    public var problems: [String]
}
