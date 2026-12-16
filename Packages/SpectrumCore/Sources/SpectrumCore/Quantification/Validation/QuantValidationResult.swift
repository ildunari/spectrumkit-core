import Foundation

/// Whether a part of the evaluation produced numbers. Anything not computed says
/// why; it is never reported as a pass.
public enum QuantValidationStatus: String, Sendable, Hashable, Codable {
    case assessed
    /// The inputs needed were not supplied (no band, no calibration spectra, no column).
    case notAssessed
    /// Supplied, but too few or too uniform to compute.
    case insufficientData
}

/// Prediction error of predicted − reference over a set of values.
public struct QuantErrorMetrics: Sendable, Hashable, Codable {
    public var count: Int
    /// √(mean of squared errors): RMSEP on an external set, RMSECV in cross-validation.
    public var rmse: Double
    /// Mean error (predicted − reference). Positive means the method reads high.
    public var bias: Double
    /// Standard deviation of the errors about the bias (n − 1), the bias-corrected
    /// SEP. Nil below two values.
    public var sep: Double?
    /// 1 − SSE/SST about the mean reference. Nil below two values or without
    /// reference spread. Can be negative: worse than predicting the mean of these references.
    public var rSquared: Double?
}

/// Error of one subset: a batch, day, instrument, concentration bin or held-out fold.
public struct QuantGroupError: Sendable, Hashable, Codable {
    public var label: String
    public var observations: Int
    /// Distinct declared sample IDs (rows without one count as their own sample).
    public var samples: Int
    public var metrics: QuantErrorMetrics
    /// Bin limits, for concentration bins only.
    public var lowerBound: Double?
    public var upperBound: Double?
}

/// One locked prediction of the external set.
public struct QuantValidationPrediction: Sendable, Hashable, Codable {
    public var name: String
    public var design: QuantSampleDesign
    public var reference: Double
    public var predicted: Double
    public var error: Double
    public var hotellingT2: Double?
    public var residualQ: Double?
    public var warnings: [QuantWarning]
}

public struct QuantWarningCount: Sendable, Hashable, Codable {
    public var warning: QuantWarning
    public var count: Int
}

/// Sample-balanced error: replicate predictions are averaged per declared sample
/// first, so a sample measured five times counts once.
public struct QuantSampleBalancedMetrics: Sendable, Hashable, Codable {
    public var status: QuantValidationStatus
    public var reason: String?
    public var metrics: QuantErrorMetrics?
    /// Rows without a declared sample ID, each counted as its own sample.
    public var undeclaredObservations: Int
}

/// Whether external observations share a declared identity with the calibration set.
public struct QuantLeakageFinding: Sendable, Hashable, Codable {
    public enum Outcome: String, Sendable, Hashable, Codable {
        /// No external value of this column appears in the calibration set.
        case independent
        /// Some do: the external set is not independent of calibration for this column.
        case shared
        case notAssessed
    }
    public var factor: QuantDesignFactor
    public var outcome: Outcome
    public var shared: [String]
    public var reason: String?
}

/// A naive comparison model on the same external set.
public struct QuantBaselineResult: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable {
        /// Predicts the mean calibration concentration for every spectrum.
        case trainingMean
        /// A straight line on one band or ratio, fitted to the method's own calibration spectra.
        case singleBand
    }
    public var kind: Kind
    public var status: QuantValidationStatus
    public var reason: String?
    public var metrics: QuantErrorMetrics?
    public var sampleBalanced: QuantErrorMetrics?
}

/// Cross-validation on the calibration data.
public struct QuantCrossValidationResult: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable {
        /// The folds and predictions saved in the method (no refit).
        case storedSampleGrouped
        /// Leave one calibration standard (or declared sample) out, for calibration lines.
        case leaveOneSampleOut
        /// Leave one declared batch, day or instrument out.
        case leaveOneGroupOut
    }
    public var kind: Kind
    public var factor: QuantDesignFactor?
    /// True when the model was refitted on calibration data for this result. The saved method is never changed.
    public var refit: Bool
    public var status: QuantValidationStatus
    public var reason: String?
    public var folds: Int?
    public var metrics: QuantErrorMetrics?
    /// Error of each held-out group (leave-one-group-out only).
    public var groups: [QuantGroupError]
}

/// Permuted-target negative control: the model refitted with the same settings
/// on calibration data whose concentrations were shuffled.
public struct QuantPermutationControl: Sendable, Hashable, Codable {
    public var status: QuantValidationStatus
    public var reason: String?
    /// Always true: this control refits on calibration data only.
    public var refit: Bool
    public var seed: UInt64
    public var requested: Int
    /// "sample" when whole samples' concentrations are shuffled, "observation" when
    /// replicates of one sample disagree and rows are shuffled instead.
    public var unit: String
    /// The component count used in every refit (the method's own; not reselected).
    public var components: Int?
    public var realRMSECV: Double?
    public var permutedRMSECV: [Double]
    public var medianPermutedRMSECV: Double?
    public var minimumPermutedRMSECV: Double?
    /// Permutations whose RMSECV was at or below the real one.
    public var atOrBelowReal: Int
    /// Permutations whose refit failed (for example no concentration spread in a fold).
    public var failed: Int
}

/// The whole external evaluation of one locked method.
public struct QuantValidationReport: Sendable, Hashable, Codable {
    public static let currentFormatVersion = 1
    public var formatVersion = Self.currentFormatVersion
    public var methodID: UUID
    public var methodVersion: Int
    public var methodName: String
    /// Always false: external predictions never refit any part of the method.
    public var externalPredictionsRefit = false
    public var predictions: [QuantValidationPrediction]
    public var observationWeighted: QuantErrorMetrics
    public var sampleBalanced: QuantSampleBalancedMetrics
    public var byBatch: [QuantGroupError]
    public var byDay: [QuantGroupError]
    public var byInstrument: [QuantGroupError]
    public var byConcentration: [QuantGroupError]
    public var warningCounts: [QuantWarningCount]
    public var baselines: [QuantBaselineResult]
    public var leakage: [QuantLeakageFinding]
    /// External spectra identical (x and y) to a supplied calibration spectrum; nil when none were supplied.
    public var identicalToCalibration: [String]?
    public var crossValidation: [QuantCrossValidationResult]
    public var permutationControl: QuantPermutationControl?
    public var card: QuantMethodCard
}
