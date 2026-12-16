import Foundation

// The saved and printed result of FitStability (FitStability.swift). Every number
// here describes how repeat fits of one model to one spectrum behave. None of it
// is a confidence interval or a probability: the spreads are the range of
// solutions that fit equally well, which says whether a value is determined by
// the data and model, not how far it is from the truth.

/// Whether repeat fits pin a component (or the total envelope) down.
public enum FitStabilityVerdict: String, Sendable, Hashable, Codable {
    /// Every equally good run agrees within the tolerance.
    case stable
    /// Equally good runs disagree beyond the tolerance: the data and model do not
    /// choose between them.
    case unstable
    /// No verdict can be given: a parameter ended on a bound, the best run's
    /// parameters are (nearly) redundant, or too few runs converged. No spread is
    /// reported.
    case notDetermined
}

/// Why a component is ``FitStabilityVerdict/notDetermined``.
public enum FitStabilityReason: String, Sendable, Hashable, Codable {
    /// A parameter of this component ended on a bound in an equally good run.
    case parameterAtBound
    /// The best run's free parameters are (nearly) redundant (singular covariance).
    case singular
    /// Fewer than two runs converged.
    case tooFewConvergedRuns
    /// Every parameter of the component is locked or tied, so nothing was fitted.
    case nothingFitted
}

/// Minimum, maximum, mean and standard deviation of one quantity over the
/// equally good runs. Not an interval for the true value.
public struct FitStabilitySpread: Sendable, Hashable, Codable {
    public var count: Int
    public var minimum: Double
    public var maximum: Double
    public var mean: Double
    /// Sample standard deviation over the runs; nil for one run.
    public var standardDeviation: Double?

    public init?(_ values: [Double]) {
        guard let statistics = SummaryStatistics(values) else { return nil }
        count = statistics.count
        minimum = statistics.minimum
        maximum = statistics.maximum
        mean = statistics.mean
        standardDeviation = statistics.standardDeviation
    }

    public var width: Double { maximum - minimum }
}

/// A parameter that ended on a bound in one run.
public struct FitStabilityBoundHit: Sendable, Hashable, Codable {
    /// 1-based component number, in the order given.
    public var component: Int
    public var parameter: FitParameter
}

/// One fitted component in one run.
public struct FitStabilityRunComponent: Sendable, Hashable, Codable {
    public var values: [FitParameter: Double]
    /// Area of the whole band (``FitComponent/area``).
    public var area: Double?
}

/// One fit from one start.
public struct FitStabilityRun: Sendable, Hashable, Codable {
    /// 1-based start number; start 1 is the caller's own seeds.
    public var start: Int
    /// The starting values of each component, after the perturbation.
    public var startValues: [[FitParameter: Double]]
    /// Why the solver stopped; nil when the run failed before solving.
    public var termination: LeastSquaresTermination?
    public var converged: Bool
    public var iterations: Int
    /// Residual sum of squares; nil when the run failed.
    public var ssr: Double?
    public var rSquared: Double?
    public var boundHits: [FitStabilityBoundHit]
    /// The fitter could not estimate uncertainties because the parameters are
    /// (nearly) redundant at this solution.
    public var parametersNotDetermined: Bool
    /// What went wrong when the run could not be fitted at all.
    public var failure: String?
    /// Which distinct solution this run belongs to (index into
    /// ``FitStabilityReport/solutions``); nil when it did not converge.
    public var solution: Int?
    /// SSR within ``FitStabilityOptions/ssrTolerance`` of the best run.
    public var nearBest: Bool
    public var components: [FitStabilityRunComponent]
    /// Area under the sum of components (no baseline) over the primary range.
    public var envelopeArea: Double?
}

/// A group of converged runs with the same SSR and parameters within tolerance.
public struct FitStabilitySolution: Sendable, Hashable, Codable {
    /// Start numbers of the runs in this group.
    public var starts: [Int]
    /// The lowest SSR in the group.
    public var ssr: Double
    /// SSR relative to the best run (1 for the best group). When the best SSR is
    /// exactly zero the ratio is 1 for groups that also have zero SSR and nil
    /// (left out of the JSON) for the rest, which are worse by an unbounded factor.
    public var relativeSSR: Double?
    public var nearBest: Bool
    /// Fitted values of the group's lowest-SSR run.
    public var components: [FitStabilityRunComponent]
}

/// The stability of one component of the primary fit.
public struct FitStabilityComponent: Sendable, Hashable, Codable {
    /// 1-based number, in the order given.
    public var number: Int
    public var id: UUID
    public var model: PeakModel
    public var verdict: FitStabilityVerdict
    /// Set when the verdict is ``FitStabilityVerdict/notDetermined``.
    public var reason: FitStabilityReason?
    /// The parameters that disagree beyond the tolerance (``FitStabilityVerdict/unstable``).
    public var disagreeing: [FitParameter]
    /// The area disagrees beyond the tolerance.
    public var areaDisagrees: Bool
    /// Spread of each fitted parameter over the equally good runs. Empty when not
    /// determined: no spread is given for a parameter the data cannot identify.
    public var parameters: [FitParameter: FitStabilitySpread]
    public var area: FitStabilitySpread?
    /// The best run's linearized standard errors (``PeakFitReport/uncertainties``),
    /// only for a stable component. They assume independent, equal noise.
    public var bestRunStandardErrors: [FitParameter: Double]
}

/// The sum of all components over the primary range, usually far better
/// determined than the components it is split into.
public struct FitStabilityEnvelope: Sendable, Hashable, Codable {
    public var verdict: FitStabilityVerdict
    public var reason: FitStabilityReason?
    public var area: FitStabilitySpread?
}

/// Correlations of the free parameters at the best run, from the same linearized
/// covariance (JᵀJ)⁻¹ the fitter's standard errors use. Parameters on a bound are
/// left out, as they are there.
public struct FitStabilityConditioning: Sendable, Hashable, Codable {
    /// One label per row and column, such as "2.center" or "baseline.offset".
    public var parameters: [String]
    /// Row-major correlation matrix; nil when JᵀJ is singular or too badly
    /// conditioned to invert (condition ≥ 1e12).
    public var correlations: [[Double]]?
    /// Ratio of the largest to smallest eigenvalue of JᵀJ scaled to unit diagonal.
    /// Units do not enter; large values mean nearly redundant parameters. nil when
    /// the smallest eigenvalue is zero.
    public var conditionNumber: Double?
    /// The largest |correlation| between two different parameters, and which.
    public var largestCorrelation: Double?
    public var largestCorrelationPair: [String]?
}

/// One declared alternative, fitted once from its own seeds.
public struct FitStabilityAlternativeResult: Sendable, Hashable, Codable {
    public var label: String
    public var range: ClosedRange<Double>
    public var baseline: FitBaseline
    public var componentCount: Int
    public var termination: LeastSquaresTermination?
    public var converged: Bool
    /// SSR over the alternative's own points; comparable with the primary fit only
    /// when the range is the same.
    public var ssr: Double?
    public var rSquared: Double?
    public var boundHits: [FitStabilityBoundHit]
    public var failure: String?
    /// Area of each component that keeps a primary component's id, by primary
    /// component number (as a string key, "1", "2", …).
    public var matchedAreas: [String: Double]
    /// Envelope area over the primary range, comparable across alternatives.
    public var envelopeArea: Double?
}

public struct FitStabilityReport: Sendable, Hashable, Codable {
    /// Raised when a field's meaning changes.
    public static let currentVersion = 1

    public var version: Int
    public var range: ClosedRange<Double>
    public var baseline: FitBaseline
    public var pointCount: Int
    public var starts: Int
    public var seed: UInt64
    public var perturbation: Double
    public var ssrTolerance: Double
    public var parameterTolerance: Double

    public var runs: [FitStabilityRun]
    public var convergedRuns: Int
    public var nearBestRuns: Int
    /// Start number of the lowest-SSR converged run.
    public var bestStart: Int?
    public var bestSSR: Double?
    public var solutions: [FitStabilitySolution]
    public var components: [FitStabilityComponent]
    public var envelope: FitStabilityEnvelope
    public var conditioning: FitStabilityConditioning?
    /// Lag-1 autocorrelation of the best run's residuals. Near 0 for white noise;
    /// near 1 when the residual has structure the model missed (or the data were
    /// smoothed), which also makes standard errors too small.
    public var residualLag1Autocorrelation: Double?
    public var alternatives: [FitStabilityAlternativeResult]
    /// Envelope area over the primary best run and every converged alternative.
    public var alternativeEnvelopeArea: FitStabilitySpread?
}
