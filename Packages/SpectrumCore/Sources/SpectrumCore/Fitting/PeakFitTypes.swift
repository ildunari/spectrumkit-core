import Foundation

// The options, report and errors of PeakFitter (PeakFitter.swift).

/// A background term fitted together with the components.
public enum FitBaseline: String, Sendable, Hashable, Codable, CaseIterable {
    /// No background: use on baseline-corrected data. The default.
    case none
    /// One fitted offset.
    case constant
    /// A fitted offset and slope.
    case linear
}

/// The fitted background. `value(at:)` is `offset + slope · (x − referenceX)`;
/// measuring x from the middle of the range keeps offset and slope uncorrelated.
public struct FitBaselineResult: Sendable, Hashable, Codable {
    public var kind: FitBaseline
    public var offset: Double
    public var slope: Double
    public var referenceX: Double

    public init(kind: FitBaseline, offset: Double, slope: Double, referenceX: Double) {
        self.kind = kind
        self.offset = offset
        self.slope = slope
        self.referenceX = referenceX
    }

    public func value(at x: Double) -> Double {
        offset + slope * (x - referenceX)
    }
}

public struct PeakFitOptions: Sendable {
    public var baseline: FitBaseline
    /// Which way the bands point. Sets the default height bound: heights ≥ 0 for
    /// maxima, ≤ 0 for minima. `nil` uses ``PeakDirection/natural(for:)``.
    ///
    /// Fitting `%T` or `%R` spectra directly requires a `.constant` or `.linear`
    /// baseline (`.none` is rejected because non-positive components cannot fit a
    /// positive background). Converting `%T` to absorbance first is recommended, as
    /// bands are not additive in transmittance.
    public var direction: PeakDirection?
    public var tolerances: CurveFitterTolerances
    public var fitter: any CurveFitter

    public init(
        baseline: FitBaseline = .none,
        direction: PeakDirection? = nil,
        tolerances: CurveFitterTolerances = CurveFitterTolerances(),
        fitter: any CurveFitter = LevenbergMarquardtFitter()
    ) {
        self.baseline = baseline
        self.direction = direction
        self.tolerances = tolerances
        self.fitter = fitter
    }
}

/// Something the user should know about a finished fit.
public enum PeakFitWarning: Sendable, Hashable {
    /// The fit stopped at the iteration limit; the result may not be a minimum.
    case notConverged
    /// A parameter ended on one of its bounds. Its uncertainty is not reported,
    /// because the usual formula assumes the minimum is inside the bounds. A
    /// height stuck at 0 usually means the data do not support that component.
    case parameterAtBound(componentID: UUID, parameter: FitParameter)
    /// The free parameters are (nearly) redundant: two components on top of each
    /// other, or a width the data cannot pin down. No uncertainties are reported.
    case parametersNotDetermined
    /// Fewer points than free parameters plus one, so no uncertainty can be estimated.
    case noDegreesOfFreedom
}

/// A finished fit with its diagnostics.
public struct PeakFitReport: Sendable, Hashable {
    /// What the app stores. `residual` and `xValues` line up point by point.
    public var result: FitResult
    /// x of each point used, in the spectrum's order.
    public var xValues: [Double]
    public var baseline: FitBaselineResult?
    /// One standard error per fitted parameter, by component id. Missing for
    /// locked parameters, parameters on a bound, and fits with
    /// ``PeakFitWarning/parametersNotDetermined``.
    ///
    /// These are the usual linearized estimates, s·√((JᵀJ)⁻¹)ₖₖ with
    /// s² = Σ residual² / (points − free parameters). They assume independent noise
    /// of equal size at every point. FTIR noise is correlated after smoothing or
    /// interpolation, which makes these values too small; treat them as a guide to
    /// which parameters are well determined, not as confidence intervals.
    public var uncertainties: [UUID: [FitParameter: Double]]
    /// s², the residual variance per degree of freedom.
    public var residualVariance: Double?
    public var termination: LeastSquaresTermination
    public var iterations: Int
    public var warnings: [PeakFitWarning]

    /// Area of each component over the whole band, by component id.
    public var areas: [UUID: Double] {
        Dictionary(uniqueKeysWithValues: result.components.compactMap { c in c.area.map { (c.id, $0) } })
    }

    /// Total fitted curve (components plus baseline) at `x`.
    public func totalValue(at x: Double) -> Double {
        result.totalValue(at: x)
    }
}

public enum PeakFitError: Error, Equatable, Sendable {
    case noComponents
    /// The range has fewer points than the fit has free parameters plus one.
    case tooFewPoints(available: Int, needed: Int)
    /// A component lacks center, height or fwhm.
    case missingValue(componentID: UUID, parameter: FitParameter)
    /// A value or bound is not finite where it must be, or a bound is empty.
    case invalidValue(componentID: UUID, parameter: FitParameter)
    /// A tie points at a missing component, at itself, at a parameter the source's
    /// model lacks, at a parameter that is itself tied, or has a non-finite scale or offset.
    case invalidTie(componentID: UUID, parameter: FitParameter)
    /// No value of the tie's source keeps the tied value valid: a width above zero,
    /// a Lorentz fraction from 0 to 1, and the tied component's own bound. Also
    /// thrown when a locked source puts the tied value outside them.
    case infeasibleTie(componentID: UUID, parameter: FitParameter)
    case solver(CurveFitterError)
}
