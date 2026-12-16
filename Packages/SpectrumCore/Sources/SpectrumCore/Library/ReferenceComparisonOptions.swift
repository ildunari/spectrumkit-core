import Foundation

/// The thresholds that turn a ranked list into a comparison outcome.
///
/// **The defaults are uncalibrated.** They are round numbers, checked only against
/// the bundled held-out spectra, which come from the same datasets as the bundled
/// references and so cannot calibrate them (`ReferenceComparisonValidationTests`).
/// Calibration needs out-of-library, mixture, poor-spectrum and
/// independent-instrument data, which this project does not yet have. Until such a calibration exists the
/// outcome is a reading aid that says when the list does not single out one
/// reference; it is not an accept/reject decision, and scores are not
/// probabilities. `calibrated` stays false until a validated policy replaces these.
public struct ComparisonPolicy: Sendable, Hashable, Codable {
    /// The top eligible candidate must beat the next by at least this much (in
    /// score units) to be reported as `candidate`; otherwise every eligible hit
    /// within the margin is listed as `ambiguous`.
    public var margin: Double
    /// A top eligible score below this is `noConfidentMatch`.
    public var floor: Double
    /// A reference must cover at least this fraction of the query's compared
    /// range to take part in the outcome.
    public var minimumCoverage: Double
    /// False for every policy this version ships: no threshold has been
    /// calibrated against independent data.
    public var calibrated: Bool

    public init(
        margin: Double = ComparisonPolicy.uncalibratedDefault.margin,
        floor: Double = ComparisonPolicy.uncalibratedDefault.floor,
        minimumCoverage: Double = ComparisonPolicy.uncalibratedDefault.minimumCoverage
    ) {
        self.margin = margin
        self.floor = floor
        self.minimumCoverage = minimumCoverage
        calibrated = false
    }

    private init(margin: Double, floor: Double, minimumCoverage: Double, calibrated: Bool) {
        self.margin = margin
        self.floor = floor
        self.minimumCoverage = minimumCoverage
        self.calibrated = calibrated
    }

    /// Margin 0.05, floor 0.80, coverage 0.50. UNCALIBRATED: see the type's notes.
    public static let uncalibratedDefault = ComparisonPolicy(margin: 0.05, floor: 0.80, minimumCoverage: 0.5, calibrated: false)
}

/// Everything a comparison needs besides the query and the references. It is
/// stored with the result so a saved comparison can be rerun exactly.
public struct ReferenceComparisonOptions: Sendable, Hashable, Codable {
    public struct MethodWeight: Sendable, Hashable, Codable {
        /// `ReferenceMatchMethod.identifier`.
        public var method: String
        public var weight: Double

        public init(method: ReferenceMatchMethod, weight: Double) {
            self.method = method.identifier
            self.weight = weight
        }
    }

    /// Grid, range, exclusions and minimum overlap, as `ReferenceSearch.rank` uses
    /// them. `limit` and `minimumScore` are ignored: every reference is scored so
    /// the outcome sees the whole list.
    public var search: ReferenceSearchOptions
    /// The ranking methods and relative weights; the ranking score is their
    /// weighted mean (`ReferenceSearch.rank(_:against:methods:options:)`).
    public var methods: [MethodWeight]
    /// How the query was measured; `unknown` when not declared.
    public var queryTechnique: TechniqueFamily
    public var techniquePolicy: TechniquePolicy
    /// The query's nominal resolution in cm⁻¹, when known.
    public var queryResolution: Double?
    public var policy: ComparisonPolicy
    /// How many of the best hits carry full evidence (coverage, residuals, provenance).
    public var evidenceCount: Int
    /// How many residual regions of each sign are kept per candidate.
    public var residualRegionCount: Int

    public init(
        search: ReferenceSearchOptions = ReferenceSearchOptions(),
        methods: [(method: ReferenceMatchMethod, weight: Double)] = [(.firstDerivative, 1)],
        queryTechnique: TechniqueFamily = .unknown,
        techniquePolicy: TechniquePolicy = .report,
        queryResolution: Double? = nil,
        policy: ComparisonPolicy = .uncalibratedDefault,
        evidenceCount: Int = 5,
        residualRegionCount: Int = 3
    ) {
        self.search = search
        self.methods = methods.map { MethodWeight(method: $0.method, weight: $0.weight) }
        self.queryTechnique = queryTechnique
        self.techniquePolicy = techniquePolicy
        self.queryResolution = queryResolution
        self.policy = policy
        self.evidenceCount = evidenceCount
        self.residualRegionCount = residualRegionCount
    }

    /// The methods this version knows, with their weights; unknown names are skipped.
    var resolvedMethods: [(method: ReferenceMatchMethod, weight: Double)] {
        methods.compactMap { item in ReferenceMatchMethod(identifier: item.method).map { ($0, item.weight) } }
    }
}
