#if canImport(NumericSwift)
import NumericSwift

/// A ``CurveFitter`` backed by NumericSwift's bounded `leastSquares`.
///
/// NumericSwift handles bounds by clamping each trial point into the box and
/// estimates the Jacobian by finite differences (it does not take an analytic one).
/// It does not report which tolerance stopped it, so a successful run is reported
/// as ``LeastSquaresTermination/costConverged``.
///
/// Available only where NumericSwift builds: it imports Accelerate without a
/// fallback, so it is a macOS-only dependency of SpectrumCore. The Linux build and
/// the default fitter use ``LevenbergMarquardtFitter`` instead.
public struct NumericSwiftCurveFitter: CurveFitter {
    public init() {}

    public var solverName: String { "NumericSwiftCurveFitter" }
    public var solverVersion: Int { 1 }

    public func solve(_ problem: LeastSquaresProblem, tolerances: CurveFitterTolerances) throws(CurveFitterError) -> LeastSquaresSolution {
        try problem.validate()
        let start = problem.clamped(problem.initial)
        let r0 = problem.residuals(start)
        guard r0.count == problem.residualCount else { throw .dimensionMismatch }
        guard r0.allSatisfy(\.isFinite) else { throw .nonFiniteResidual }

        let result = leastSquares(
            problem.residuals,
            x0: start,
            bounds: (lower: problem.lower, upper: problem.upper),
            ftol: tolerances.cost,
            xtol: tolerances.step,
            gtol: tolerances.gradient,
            maxiter: tolerances.maximumIterations
        )
        let parameters = problem.clamped(result.x)
        let residuals = problem.residuals(parameters)
        return LeastSquaresSolution(
            parameters: parameters,
            residuals: residuals,
            cost: 0.5 * sumOfSquares(residuals),
            iterations: result.njev,
            termination: result.success ? .costConverged : .iterationLimit
        )
    }
}
#endif
