import Foundation

// Options and results of ``CheckStandardTrend`` (CheckStandardTrend.swift).

/// Settings for judging later runs against a frozen ``CheckStandardBaseline``.
public struct CheckStandardTrendOptions: Sendable, Hashable, Codable {
    /// A run is outside when |z| exceeds this many baseline SDs.
    public var zLimit: Double
    /// EWMA weight λ on the newest run (0 < λ ≤ 1); nil turns the EWMA off.
    public var ewmaLambda: Double?
    /// EWMA limits sit this many EWMA standard deviations from the baseline mean (L).
    public var ewmaLimit: Double
    /// Take undated runs in the order given instead of leaving order-dependent
    /// checks not assessed. The report records that the order was assumed.
    public var assumeInputOrder: Bool

    public init(zLimit: Double = 3, ewmaLambda: Double? = 0.2, ewmaLimit: Double = 3, assumeInputOrder: Bool = false) {
        self.zLimit = zLimit
        self.ewmaLambda = ewmaLambda
        self.ewmaLimit = ewmaLimit
        self.assumeInputOrder = assumeInputOrder
    }
}

/// The verdict on one metric of one run, or on a whole run.
public enum CheckStandardOutcome: String, Sendable, Hashable, Codable {
    /// Every assessed limit holds. Not a qualification: only "no detected change
    /// from the frozen reference period by these metrics".
    case withinLimits
    /// A limit was crossed: inspect the instrument or reacquire. Spectra are never changed.
    case outsideLimits
    /// The run could not be judged (missing band or value, too few reference runs,
    /// unknown run order, different units). Distinct from passing.
    case notAssessed
}

/// How the evaluated runs were ordered for the EWMA.
public enum CheckStandardRunOrder: String, Sendable, Hashable, Codable {
    /// By acquisition date and time; every run was dated.
    case acquisition
    /// As given, because the caller asked to assume it (``CheckStandardTrendOptions/assumeInputOrder``).
    case assumedInputOrder
    /// Not known: some run is undated. The EWMA is not assessed.
    case unknown
}

/// One metric of one evaluated run.
public struct CheckStandardTrendMetric: Sendable, Hashable, Codable {
    public var metric: String
    public var value: Double?
    /// (value − baseline mean) / baseline SD.
    public var z: Double?
    /// The EWMA after this run, and its limits at this point in the sequence.
    public var ewma: Double?
    public var ewmaLower: Double?
    public var ewmaUpper: Double?
    /// Why the EWMA has no value on this run, when it is on but could not be computed.
    public var ewmaNotAssessedReason: String?
    public var outcome: CheckStandardOutcome
    /// What crossed a limit, or why the metric was not assessed.
    public var reason: String?
}

/// One evaluated run.
public struct CheckStandardTrendRun: Sendable, Hashable, Codable {
    public var name: String
    public var acquired: QCAcquisitionTime?
    public var dateSource: QCDateSource
    public var outcome: CheckStandardOutcome
    public var metrics: [CheckStandardTrendMetric]
    /// What to do or know about this run, in plain words.
    public var notes: [String]
}

/// The result of ``CheckStandardTrend/evaluate(_:against:options:)``. Separate from
/// the raw quality flags (``QualityReport``), which it does not change.
public struct CheckStandardTrendReport: Sendable, Hashable, Codable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var baselineID: UUID
    public var profile: QCProfile
    public var options: CheckStandardTrendOptions
    public var order: CheckStandardRunOrder
    /// The baseline's mean, SD, autocorrelation and readiness per metric, as frozen.
    public var baseline: [CheckStandardMetricStatistics]
    public var baselineFirstAcquired: QCAcquisitionTime?
    public var baselineLastAcquired: QCAcquisitionTime?
    /// In evaluation order.
    public var runs: [CheckStandardTrendRun]
    /// The baseline's warnings plus any about this evaluation.
    public var warnings: [String]

    /// The worst run outcome: outside if any run is outside, else not assessed if
    /// any run is, else within.
    public var outcome: CheckStandardOutcome {
        if runs.contains(where: { $0.outcome == .outsideLimits }) { return .outsideLimits }
        if runs.isEmpty || runs.contains(where: { $0.outcome == .notAssessed }) { return .notAssessed }
        return .withinLimits
    }
}
