import Foundation

/// Mean and spread of a check-standard metric over a declared reference period,
/// frozen once. Later runs are judged against these numbers; they never change them.
///
/// The limits this supports are drift monitoring for one instrument and protocol,
/// not an instrument-independent pass threshold or a qualification (docs/cli.md,
/// `quality baseline`). A reset is a new baseline that records why.
public struct CheckStandardBaseline: Sendable, Hashable, Codable {
    public static let currentSchemaVersion = 1
    /// Fewer reference runs than this leave a metric not assessed in a trend.
    public static let defaultMinimumRuns = 5
    /// A lag-1 autocorrelation above this (in size) gets a warning.
    public static let autocorrelationWarningLevel = 0.5

    public let schemaVersion: Int
    public let id: UUID
    public let profile: QCProfile
    public let metrics: [CheckStandardMetric]
    /// Units every reference run had; later runs in other units are not assessed.
    public let xUnit: XUnit
    public let yUnit: YUnit
    /// The reference runs, in acquisition order when every one is dated, otherwise as given.
    public let runs: [CheckStandardRun]
    /// Earliest and latest reference acquisition; nil unless every run is dated.
    public let firstAcquired: QCAcquisitionTime?
    public let lastAcquired: QCAcquisitionTime?
    public let minimumRuns: Int
    /// Per metric, in the order of ``metrics``.
    public let statistics: [CheckStandardMetricStatistics]
    /// Set when this baseline replaces an earlier one: its id and the user's reason.
    public let replaces: UUID?
    public let resetReason: String?
    /// Plain warnings about the reference period (undated runs, autocorrelation).
    public let warnings: [String]

    /// Freezes a baseline from reference runs. Throws on a reset without a reason,
    /// on runs in different units, or on runs measured for other metrics.
    public static func freeze(
        runs: [CheckStandardRun],
        metrics: [CheckStandardMetric],
        profile: QCProfile = QCProfile(),
        minimumRuns: Int = defaultMinimumRuns,
        replacing previous: CheckStandardBaseline? = nil,
        resetReason: String? = nil,
        id: UUID = UUID()
    ) throws(CheckStandardError) -> CheckStandardBaseline {
        guard !runs.isEmpty else { throw .noRuns }
        guard !metrics.isEmpty else { throw .noMetrics }
        guard minimumRuns >= 2 else { throw .invalidMinimumRuns(minimumRuns) }
        let ids = metrics.map(\.id)
        guard Set(ids).count == ids.count else { throw .duplicateMetric }
        let reason = resetReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        if previous != nil, reason?.isEmpty ?? true { throw .resetNeedsReason }
        let (xUnit, yUnit) = (runs[0].xUnit, runs[0].yUnit)
        if let other = runs.first(where: { $0.xUnit != xUnit || $0.yUnit != yUnit }) {
            throw .mixedUnits(other.name)
        }
        if let other = runs.first(where: { $0.measurements.map(\.metric) != ids }) {
            throw .metricsDoNotMatch(other.name)
        }

        var warnings: [String] = []
        let dated = runs.allSatisfy { $0.acquired != nil }
        // Sorting is stable, so runs with equal times keep the order given.
        let ordered = dated ? runs.enumerated().sorted { ($0.element.acquired!, $0.offset) < ($1.element.acquired!, $1.offset) }.map(\.element) : runs
        if !dated {
            let missing = runs.filter { $0.acquired == nil }.count
            warnings.append("\(missing) of \(runs.count) reference runs have no acquisition date, so the period's date range and run order are unknown and its autocorrelation was not estimated.")
        }
        // Runs sharing one time have no known order, so the autocorrelation is not estimated.
        let times = ordered.compactMap(\.acquired)
        let tied = dated && zip(times, times.dropFirst()).contains { $0 == $1 }
        if tied {
            warnings.append("Some reference runs share an acquisition time, so their order is unknown and the autocorrelation was not estimated.")
        }
        let statistics = metrics.map { metric in
            CheckStandardMetricStatistics(metric: metric.id, values: ordered.map { $0.value(of: metric.id)?.value },
                                          ordered: dated && !tied, minimumRuns: minimumRuns)
        }
        for stat in statistics {
            if let r = stat.lag1Autocorrelation, abs(r) > autocorrelationWarningLevel {
                warnings.append("\(stat.metric): lag-1 autocorrelation over the reference period is \(String(format: "%.2f", r)). EWMA and z limits assume independent runs; with correlated runs they raise false alarms (positive) or miss drift (negative).")
            }
        }
        if let previous, previous.metrics != metrics {
            warnings.append("The metrics differ from the baseline this replaces, so trends before and after the reset are not comparable.")
        }
        return CheckStandardBaseline(
            schemaVersion: currentSchemaVersion, id: id, profile: profile, metrics: metrics,
            xUnit: xUnit, yUnit: yUnit, runs: ordered,
            firstAcquired: dated ? ordered.first?.acquired : nil, lastAcquired: dated ? ordered.last?.acquired : nil,
            minimumRuns: minimumRuns, statistics: statistics,
            replaces: previous?.id, resetReason: previous == nil ? nil : reason, warnings: warnings)
    }

    private init(schemaVersion: Int, id: UUID, profile: QCProfile, metrics: [CheckStandardMetric],
                 xUnit: XUnit, yUnit: YUnit, runs: [CheckStandardRun],
                 firstAcquired: QCAcquisitionTime?, lastAcquired: QCAcquisitionTime?, minimumRuns: Int,
                 statistics: [CheckStandardMetricStatistics], replaces: UUID?, resetReason: String?, warnings: [String]) {
        (self.schemaVersion, self.id, self.profile, self.metrics) = (schemaVersion, id, profile, metrics)
        (self.xUnit, self.yUnit, self.runs) = (xUnit, yUnit, runs)
        (self.firstAcquired, self.lastAcquired, self.minimumRuns) = (firstAcquired, lastAcquired, minimumRuns)
        (self.statistics, self.replaces, self.resetReason, self.warnings) = (statistics, replaces, resetReason, warnings)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, profile, metrics, xUnit, yUnit, runs, firstAcquired, lastAcquired
        case minimumRuns, statistics, replaces, resetReason, warnings
    }

    /// Rejects a baseline from a newer SpectrumKit instead of misreading it.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .schemaVersion)
        guard version == Self.currentSchemaVersion else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: c,
                debugDescription: "Unsupported check-standard baseline version \(version); this SpectrumKit reads version \(Self.currentSchemaVersion).")
        }
        self.init(
            schemaVersion: version, id: try c.decode(UUID.self, forKey: .id),
            profile: try c.decode(QCProfile.self, forKey: .profile),
            metrics: try c.decode([CheckStandardMetric].self, forKey: .metrics),
            xUnit: try c.decode(XUnit.self, forKey: .xUnit), yUnit: try c.decode(YUnit.self, forKey: .yUnit),
            runs: try c.decode([CheckStandardRun].self, forKey: .runs),
            firstAcquired: try c.decodeIfPresent(QCAcquisitionTime.self, forKey: .firstAcquired),
            lastAcquired: try c.decodeIfPresent(QCAcquisitionTime.self, forKey: .lastAcquired),
            minimumRuns: try c.decode(Int.self, forKey: .minimumRuns),
            statistics: try c.decode([CheckStandardMetricStatistics].self, forKey: .statistics),
            replaces: try c.decodeIfPresent(UUID.self, forKey: .replaces),
            resetReason: try c.decodeIfPresent(String.self, forKey: .resetReason),
            warnings: try c.decodeIfPresent([String].self, forKey: .warnings) ?? [])
        guard statistics.map(\.metric) == metrics.map(\.id) else {
            throw DecodingError.dataCorruptedError(forKey: .statistics, in: c, debugDescription: "The statistics do not match the metrics.")
        }
    }

    public func statistics(for metric: String) -> CheckStandardMetricStatistics? {
        statistics.first { $0.metric == metric }
    }
}

/// One metric over the reference period.
public struct CheckStandardMetricStatistics: Sendable, Hashable, Codable {
    public var metric: String
    /// Mean, sample SD (n − 1) and range of the runs where the metric was measured.
    /// nil when no run had a value.
    public var summary: SummaryStatistics?
    /// Runs where the metric could not be measured.
    public var missingRuns: Int
    /// Lag-1 autocorrelation of the measured values in acquisition order; nil when
    /// the order is unknown, fewer than three values, or no spread. With n runs its
    /// rough standard error under independence is 1/√n, so small periods give
    /// noisy estimates.
    public var lag1Autocorrelation: Double?
    /// Why a trend cannot judge runs on this metric; nil when it can.
    public var notAssessedReason: String?

    init(metric: String, values: [Double?], ordered: Bool, minimumRuns: Int) {
        self.metric = metric
        let measured = values.compactMap { $0 }
        summary = SummaryStatistics(measured)
        missingRuns = values.count - measured.count
        lag1Autocorrelation = ordered ? Self.lag1(measured) : nil
        if measured.count < minimumRuns {
            notAssessedReason = "Only \(measured.count) reference runs measured \(metric); limits need at least \(minimumRuns)."
        } else if (summary?.standardDeviation ?? 0) <= 0 {
            notAssessedReason = "\(metric) did not vary over the reference period (SD 0), so no limits can be drawn."
        } else {
            notAssessedReason = nil
        }
    }

    public var mean: Double? { summary?.mean }
    public var standardDeviation: Double? { summary?.standardDeviation }

    /// r₁ = Σ(xₜ − x̄)(xₜ₊₁ − x̄) / Σ(xₜ − x̄)².
    static func lag1(_ values: [Double]) -> Double? {
        guard values.count >= 3 else { return nil }
        let mean = values.reduce(0, +) / Double(values.count)
        let denominator = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        guard denominator > 0 else { return nil }
        let numerator = zip(values, values.dropFirst()).reduce(0) { $0 + ($1.0 - mean) * ($1.1 - mean) }
        return numerator / denominator
    }
}
