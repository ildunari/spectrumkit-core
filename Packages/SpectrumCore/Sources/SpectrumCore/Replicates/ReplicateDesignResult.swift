import Foundation

/// What one sheet row contributes to an endpoint.
public enum DesignObservation: Sendable, Hashable, Codable {
    case value(Double)
    /// No input spectrum matches the row.
    case missingSpectrum
    /// The spectrum is there but the endpoint could not be measured; the text says why.
    case failed(String)
}

/// How many rows, specimens, batches and units reached a summary.
public struct DesignCounts: Sendable, Hashable, Codable {
    /// Sheet rows in the condition, before exclusions.
    public var listedSpectra = 0
    /// Rows left out because the sheet excludes them (0 when exclusions are not applied).
    public var excludedSpectra = 0
    public var missingSpectra = 0
    public var failedMeasurements = 0
    /// Technical observations with a value, which feed the specimen means.
    public var measuredSpectra = 0
    /// Specimens, batches and independent units with at least one value.
    public var specimens = 0
    public var batches = 0
    /// The sample size of the condition's statistics: units, never scans.
    public var independentUnits = 0
}

/// One specimen: the mean and spread of its technical scans.
public struct DesignSpecimenSummary: Sendable, Hashable, Codable {
    public var specimen: String
    public var batch: String
    /// The scans whose values were used, by sheet spectrum name.
    public var spectra: [String]
    /// Over the technical scans; SD and CI nil for a single scan.
    public var statistics: SummaryStatistics
}

/// One independent unit and the levels below it.
public struct DesignUnitSummary: Sendable, Hashable, Codable {
    public var unit: DesignUnitID
    public var pairID: String?
    /// The unit's value: its specimen mean, or for a batch the unweighted mean of
    /// its specimen means (each specimen counts once whatever its number of scans).
    public var mean: Double
    /// The spread one level down: the technical scans of a specimen unit, or the
    /// specimen means of a batch unit. SD and CI nil with one member.
    public var withinUnit: SummaryStatistics
    public var specimens: [DesignSpecimenSummary]
}

/// Whether the unit-outlier screen could run on a condition.
public enum DesignOutlierScreen: String, Sendable, Hashable, Codable {
    case assessed
    /// Fewer than three units with values.
    case notAssessedTooFewUnits
    /// The median absolute deviation of the unit means is zero, so robust z is undefined.
    case notAssessedNoSpread
}

/// One condition summarized at the independent-unit level.
public struct DesignConditionSummary: Sendable, Hashable, Codable {
    public var condition: String
    public var counts: DesignCounts
    /// Over the unit means: n is ``DesignCounts/independentUnits``. Nil when no
    /// unit has a value; SD, SE and CI nil with one unit.
    public var statistics: SummaryStatistics?
    public var outlierScreen: DesignOutlierScreen
    public var units: [DesignUnitSummary]
}

public enum DesignComparisonMethod: String, Sendable, Hashable, Codable {
    /// Welch's unequal-variance t on the unit means of two conditions.
    case welch
    /// One-sample t on the differences of paired unit means.
    case paired
}

public enum DesignComparisonStatus: String, Sendable, Hashable, Codable {
    case estimated
    /// Too few units or pairs, or no spread to scale the difference by; ``DesignComparison/detail`` says which.
    case insufficientData
}

/// The difference between two conditions, `second − first`, at the unit level.
public struct DesignComparison: Sendable, Hashable, Codable {
    public var first: String
    public var second: String
    public var method: DesignComparisonMethod
    public var status: DesignComparisonStatus
    public var detail: String?
    /// Units (Welch) or pairs (paired) behind the estimate in each condition.
    public var firstCount: Int
    public var secondCount: Int
    public var difference: Double?
    public var standardError: Double?
    public var degreesOfFreedom: Double?
    public var confidenceLevel: Double
    public var confidenceInterval: ClosedRange<Double>?
    public var tStatistic: Double?
    /// Two-sided, under the method's normal model. Not a probability that the
    /// conditions differ, and not corrected for testing several endpoints.
    public var pValue: Double?
}

public enum DesignExceptionKind: String, Sendable, Hashable, Codable, CaseIterable {
    case missingSpectrum
    case failedMeasurement
    /// A specimen with one technical scan: no within-specimen spread.
    case singleTechnicalObservation
    /// A batch unit with one specimen: no within-batch spread.
    case singleSpecimen
    /// A condition with one unit: no SD or confidence interval.
    case singleUnit
    /// A listed unit none of whose spectra gave a value; it is not in the statistics.
    case noMeasuredValues
    /// A unit mean far from its condition's others. A prompt to look, never an exclusion.
    case reviewOutlier
    /// A unit with no partner in a paired comparison; left out of the differences.
    case unpairedUnit
}

/// Something in the design to look at before reading the numbers.
public struct DesignException: Sendable, Hashable, Codable {
    public var kind: DesignExceptionKind
    public var condition: String
    public var unit: String?
    public var specimen: String?
    public var spectrum: String?
    public var detail: String
}

/// One endpoint's analysis over one data set (all rows, or after exclusions).
public struct DesignAnalysis: Sendable, Hashable, Codable {
    public var conditions: [DesignConditionSummary]
    public var comparison: DesignComparison?
    public var exceptions: [DesignException]
}

/// A row the sheet excludes, with its reason.
public struct DesignExclusion: Sendable, Hashable, Codable {
    public var line: Int
    public var spectrum: String
    public var specimen: String
    public var batch: String
    public var condition: String
    public var reason: String
}

/// One declared band endpoint, analyzed with and without the sheet's exclusions.
public struct DesignEndpointReport: Sendable, Hashable, Codable {
    public var name: String
    public var band: QuantBand
    /// Every row, excluded ones included.
    public var allData: DesignAnalysis
    /// Excluded rows removed. The same as ``allData`` when nothing is excluded.
    public var afterExclusions: DesignAnalysis
}

/// The whole sample-design analysis: every endpoint, the exclusions and the rules used.
public struct ReplicateDesignReport: Sendable, Hashable, Codable {
    public static let currentSchemaVersion = 1

    public var schemaVersion = Self.currentSchemaVersion
    public var unitLevel: IndependentUnitLevel
    public var confidenceLevel: Double
    public var outlierRule: String = ReplicateDesign.outlierRule
    public var endpoints: [DesignEndpointReport]
    public var exclusions: [DesignExclusion]

    public init(unitLevel: IndependentUnitLevel, confidenceLevel: Double, endpoints: [DesignEndpointReport], exclusions: [DesignExclusion]) {
        self.unitLevel = unitLevel
        self.confidenceLevel = confidenceLevel
        self.endpoints = endpoints
        self.exclusions = exclusions
    }
}

public enum ReplicateDesignError: Error, Equatable, Sendable, LocalizedError {
    case unknownCondition(String, available: [String])
    case sameCondition(String)
    /// Spectra in different x or y units cannot share one band endpoint.
    case mixedUnits(first: String, other: String)
    case observationCount(expected: Int, found: Int)

    public var errorDescription: String? {
        switch self {
        case let .unknownCondition(name, available):
            "The sample sheet has no condition \"\(name)\" (it has \(available.joined(separator: ", ")))."
        case let .sameCondition(name):
            "Compare two different conditions, not \(name) with itself."
        case let .mixedUnits(first, other):
            "\(first) and \(other) are in different units, so one band range cannot measure both. Convert them first."
        case let .observationCount(expected, found):
            "Expected one observation per sheet row (\(expected)), got \(found)."
        }
    }
}
