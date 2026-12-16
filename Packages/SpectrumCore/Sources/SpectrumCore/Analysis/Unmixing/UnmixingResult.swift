import Foundation

/// Whether a diagnostic could be computed. `notAssessed` is never a pass: the
/// accompanying reason says what was missing.
public enum UnmixingAssessment: String, Sendable, Hashable, Codable {
    case assessed
    case notAssessed
}

/// One known-component unmixing of a spectrum (``SpectralUnmixing``): the
/// non-negative coefficients, what is left unexplained, and the checks that say how
/// far to trust the split.
///
/// Coefficients scale the supplied reference spectra on `fitYUnit`. They are not
/// concentrations, mass fractions or mole fractions: that needs references with a
/// calibrated response and validated linearity (`calibration` stays
/// `uncalibrated`). A good fit does not show that the references are the right ones
/// or the only ones.
public struct UnmixingResult: Sendable, Hashable, Codable {
    public static let currentFormatVersion = 1

    public enum Calibration: String, Sendable, Hashable, Codable {
        /// Coefficients are contributions on the references' own scale.
        case uncalibrated
    }

    public enum Weighting: String, Sendable, Hashable, Codable {
        /// Every fit point counts equally.
        case uniform
    }

    public var formatVersion: Int
    public var sampleName: String
    public var options: UnmixingOptions
    public var xUnit: XUnit
    /// The y scale the fit ran on: absorbance when the sample is in %T (mixtures add
    /// in absorbance, not transmittance), otherwise the sample's own unit.
    public var fitYUnit: YUnit
    /// The x range actually fitted: the requested region narrowed to where the
    /// sample and every reference have data.
    public var fittedRange: ClosedRange<Double>
    /// Points on the fit grid.
    public var pointCount: Int
    public var calibration: Calibration
    public var weighting: Weighting
    /// What the coefficients mean, in one sentence, for reports.
    public var coefficientMeaning: String

    public var components: [UnmixingComponent]
    /// Baseline terms in `fitYUnit`; nil without a baseline.
    public var baseline: UnmixingBaseline?

    /// The fit grid (the sample's own x values in `fittedRange`), the sample on it in
    /// `fitYUnit`, the model, and sample − model.
    public var x: [Double]
    public var observed: [Double]
    public var fitted: [Double]
    public var residual: [Double]
    public var residualRMS: Double
    /// 1 − SS(residual) / SS(sample about its mean) on the fit grid; nil when the
    /// sample is flat there. In-sample, so it rises with every reference added.
    public var fractionOfVarianceExplained: Double?
    public var residualStructure: UnmixingResidualStructure
    public var collinearity: UnmixingCollinearity
    public var spread: UnmixingSpread
    public var solverConverged: Bool
    public var solverIterations: Int
    public var warnings: [UnmixingWarning]
}

public struct UnmixingComponent: Sendable, Hashable, Codable {
    public enum Status: String, Sendable, Hashable, Codable {
        /// The coefficient is above zero.
        case contributes
        /// The coefficient sits on the zero bound at this fit. It is not evidence of
        /// absence: a small contribution can be hidden by noise, the baseline or a
        /// similar reference.
        case notDetectedAtThisFit
        /// The reference is a linear combination (to rounding) of others already in
        /// the fit, so it cannot be told apart from them and was left at zero.
        case notSeparable
    }

    public var name: String
    public var coefficient: Double
    /// This reference's share of the summed component signal on the fit grid:
    /// coefficient × Σ|reference| over all references' such sums. Baseline terms are
    /// left out. Nil when every coefficient is zero. A share of signal, not of
    /// material.
    public var shareOfFittedSignal: Double?
    public var status: Status
    /// The divisor applied before fitting when references are normalised (their
    /// largest absolute value on the grid); 1 otherwise. coefficient / divisor scales
    /// the reference as supplied.
    public var scaleDivisor: Double
}

public struct UnmixingBaseline: Sendable, Hashable, Codable {
    /// Constant offset.
    public var offset: Double
    /// Change across half the fitted range, from its centre to its upper end; nil
    /// for an offset-only baseline.
    public var slopePerHalfRange: Double?
}

/// Whether what is left over looks like noise or like a missing band.
public struct UnmixingResidualStructure: Sendable, Hashable, Codable {
    public var state: UnmixingAssessment
    public var notAssessedReason: String?
    /// Correlation of each residual point with the next along x: near 0 for white
    /// noise, near 1 for a smooth unexplained shape.
    public var lag1Autocorrelation: Double?
    /// Where the residual is largest in magnitude, and its value there.
    public var largestResidualX: Double?
    public var largestResidual: Double?
    /// True when `lag1Autocorrelation` is above the option's limit, or when the
    /// residual is a nonzero constant (`structuredReason` then says so).
    public var isStructured: Bool
    /// Why the residual counts as structured when the autocorrelation cannot say:
    /// a constant offset has no variance to correlate. Nil otherwise.
    public var structuredReason: String? = nil
}

public struct UnmixingCollinearity: Sendable, Hashable, Codable {
    public struct Pair: Sendable, Hashable, Codable {
        public var first: String
        public var second: String
        /// Pearson correlation of the two references on the fit grid.
        public var correlation: Double?
    }

    /// Condition number of the design matrix (references and baseline columns,
    /// each scaled to unit length), the square root of the largest over the
    /// smallest eigenvalue of its Gram matrix. Nil when the matrix is singular.
    public var conditionNumber: Double?
    public var isSingular: Bool
    public var pairwiseState: UnmixingAssessment
    public var pairwiseNotAssessedReason: String?
    public var pairs: [Pair]
    public var largestAbsoluteCorrelation: Double?
    /// True when a pair is above the correlation limit, the condition number above
    /// its limit, or the matrix is singular.
    public var tooSimilarToSeparate: Bool
}

/// Coefficient spread from a residual block bootstrap: the fit is repeated on
/// fitted + resampled residual blocks. It describes how much the coefficients move
/// under noise like the residual's, given the model. It is not a confidence
/// interval, and it is too narrow when the references are wrong or incomplete.
public struct UnmixingSpread: Sendable, Hashable, Codable {
    public struct Component: Sendable, Hashable, Codable {
        public var name: String
        public var standardDeviation: Double
        /// 2.5th and 97.5th percentiles of the refitted coefficients.
        public var lowerPercentile: Double
        public var upperPercentile: Double
        /// Fraction of refits in which the coefficient was at zero.
        public var fractionAtZero: Double
    }

    public var state: UnmixingAssessment
    public var notAssessedReason: String?
    public var replicates: Int
    public var blockLength: Int
    public var seed: UInt64
    public var components: [Component]
}

public struct UnmixingWarning: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case collinearComponents
        case structuredResidual
        case componentsNotDetected
        case componentsNotSeparable
        case regionNarrowed
        case convertedToAbsorbance
        case additivityUnverified
        case solverNotConverged
    }

    public var kind: Kind
    public var severity: QualitySeverity
    public var message: String
}
