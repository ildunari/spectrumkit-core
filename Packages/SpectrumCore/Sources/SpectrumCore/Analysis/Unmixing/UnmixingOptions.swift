import Foundation

/// Settings for ``SpectralUnmixing/unmix(_:components:options:)``. The defaults fit
/// the whole shared range with no baseline term, the references as supplied, and
/// no coefficient spread. The thresholds are judgement calls, which is why they are
/// settings; the result echoes them.
public struct UnmixingOptions: Sendable, Hashable, Codable {
    /// Extra columns fitted next to the references, with either sign and outside the
    /// non-negativity constraint. Add one only when a background is physically
    /// expected; it can absorb part of a broad component.
    public enum Baseline: String, Sendable, Hashable, Codable, CaseIterable {
        case none
        /// A constant offset.
        case offset
        /// An offset and a straight-line slope in x.
        case linear
    }

    /// The x range fitted, in the sample's x unit; nil uses everywhere the sample and
    /// every reference overlap.
    public var region: ClosedRange<Double>?
    public var baseline: Baseline
    /// Divide each reference by its largest absolute value on the fit grid before
    /// fitting, so coefficients compare band heights rather than the scale each
    /// reference was recorded on. Off: coefficients scale the references as supplied.
    public var normalizesComponents: Bool
    /// How references are read at the sample's x values.
    public var interpolation: ResampleParameters.Method
    /// Pairwise Pearson correlation (on the fit grid) above which two references
    /// are flagged as too similar to separate reliably.
    public var maximumCorrelation: Double
    /// Condition number of the column-normalised design matrix (references plus
    /// baseline columns) above which the fit is flagged as poorly determined.
    public var maximumConditionNumber: Double
    /// Lag-1 autocorrelation of the residual above which it is flagged as structured:
    /// a band or shape the references do not explain. Smoothed or interpolated data
    /// raise it too.
    public var maximumResidualAutocorrelation: Double
    /// Residual block-bootstrap refits for the coefficient spread; 0 leaves the
    /// spread not assessed. At most ``maximumBootstrapReplicates``.
    public var bootstrapReplicates: Int
    /// Consecutive residual points resampled together, to keep some of the
    /// residual's correlation along x. Must be 1 or more.
    public var bootstrapBlockLength: Int
    /// Seed for the bootstrap's generator, so a run repeats exactly.
    public var bootstrapSeed: UInt64

    public static let maximumBootstrapReplicates = 2_000
    /// More references than this are refused: a mixture model with many similar
    /// references is rarely determined by one spectrum.
    public static let maximumComponents = 20

    public init(
        region: ClosedRange<Double>? = nil,
        baseline: Baseline = .none,
        normalizesComponents: Bool = false,
        interpolation: ResampleParameters.Method = .linear,
        maximumCorrelation: Double = 0.95,
        maximumConditionNumber: Double = 100,
        maximumResidualAutocorrelation: Double = 0.5,
        bootstrapReplicates: Int = 0,
        bootstrapBlockLength: Int = 10,
        bootstrapSeed: UInt64 = 1
    ) {
        self.region = region
        self.baseline = baseline
        self.normalizesComponents = normalizesComponents
        self.interpolation = interpolation
        self.maximumCorrelation = maximumCorrelation
        self.maximumConditionNumber = maximumConditionNumber
        self.maximumResidualAutocorrelation = maximumResidualAutocorrelation
        self.bootstrapReplicates = bootstrapReplicates
        self.bootstrapBlockLength = bootstrapBlockLength
        self.bootstrapSeed = bootstrapSeed
    }

    /// Why these options cannot run, or nil when they can.
    func problem() -> String? {
        if let region, !(region.lowerBound.isFinite && region.upperBound.isFinite && region.lowerBound < region.upperBound) {
            return "the region must be two different finite x values"
        }
        if !(maximumCorrelation > 0 && maximumCorrelation <= 1) {
            return "the correlation limit must be above 0 and at most 1"
        }
        if !(maximumConditionNumber >= 1 && maximumConditionNumber.isFinite) {
            return "the condition-number limit must be a finite number of 1 or more"
        }
        if !(maximumResidualAutocorrelation > -1 && maximumResidualAutocorrelation < 1) {
            return "the residual autocorrelation limit must be between -1 and 1"
        }
        if bootstrapReplicates < 0 || bootstrapReplicates > Self.maximumBootstrapReplicates {
            return "bootstrap replicates must be 0 to \(Self.maximumBootstrapReplicates)"
        }
        if bootstrapBlockLength < 1 { return "the bootstrap block length must be 1 or more" }
        return nil
    }

    var baselineColumnCount: Int {
        switch baseline {
        case .none: 0
        case .offset: 1
        case .linear: 2
        }
    }
}
