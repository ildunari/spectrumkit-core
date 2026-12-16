import Foundation

/// Why a check-standard baseline could not be frozen or a trend evaluated.
public enum CheckStandardError: Error, Equatable, Sendable, CustomStringConvertible {
    case noRuns
    case noMetrics
    case duplicateMetric
    case invalidMinimumRuns(Int)
    /// A reset (a baseline replacing another) must say why.
    case resetNeedsReason
    /// The named run's x or y unit differs from the first reference run's.
    case mixedUnits(String)
    /// The named run was measured for other metrics than the baseline declares.
    case metricsDoNotMatch(String)
    case invalidLambda(Double)
    case invalidLimit(Double)

    public var description: String {
        switch self {
        case .noRuns: "No reference runs were given."
        case .noMetrics: "Declare at least one metric (a band position, centroid or area, or a noise region)."
        case .duplicateMetric: "The same metric is declared twice."
        case .invalidMinimumRuns(let n): "The minimum number of reference runs must be 2 or more, not \(n)."
        case .resetNeedsReason: "A baseline that replaces another needs a reason for the reset."
        case .mixedUnits(let name): "\(name) is in different x or y units from the first reference run."
        case .metricsDoNotMatch(let name): "\(name) was measured for other metrics than the baseline declares."
        case .invalidLambda(let value): "The EWMA weight λ must be above 0 and at most 1, not \(value)."
        case .invalidLimit(let value): "Limit multiples must be above 0, not \(value)."
        }
    }
}
