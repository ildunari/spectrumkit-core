import Foundation

// The solver boundary. Peak fitting builds a bounded nonlinear least-squares
// problem (free parameters only; locked ones are already folded in) and hands it to
// a `CurveFitter`. Two fitters exist:
//
// - `LevenbergMarquardtFitter`: plain Swift, runs everywhere including the Linux
//   test container. The default.
// - `NumericSwiftCurveFitter`: wraps NumericSwift's bounded `leastSquares`. macOS
//   only, because NumericSwift imports Accelerate unconditionally. Kept as a
//   cross-check (research task R01) and a drop-in alternative.
//
// Uncertainties are not the fitter's job: `PeakFitter` computes them from the
// analytic Jacobian at the solution, so they are the same whichever fitter ran.

/// A bounded nonlinear least-squares problem: find p within [lower, upper] that
/// minimizes ½·Σ rᵢ(p)².
public struct LeastSquaresProblem {
    public var initial: [Double]
    public var lower: [Double]
    public var upper: [Double]
    /// Number of residuals each call returns.
    public var residualCount: Int
    /// r(p). Must return `residualCount` values.
    public var residuals: ([Double]) -> [Double]
    /// ∂r/∂p, row-major (`residualCount` rows of `initial.count` columns), or nil
    /// to let the fitter use finite differences.
    public var jacobian: (([Double]) -> [Double])?

    public init(
        initial: [Double],
        lower: [Double],
        upper: [Double],
        residualCount: Int,
        residuals: @escaping ([Double]) -> [Double],
        jacobian: (([Double]) -> [Double])? = nil
    ) {
        self.initial = initial
        self.lower = lower
        self.upper = upper
        self.residualCount = residualCount
        self.residuals = residuals
        self.jacobian = jacobian
    }

    public var parameterCount: Int { initial.count }
}

/// Why a fitter stopped.
public enum LeastSquaresTermination: Sendable, Hashable, Codable {
    /// The cost stopped falling by more than the relative cost tolerance.
    case costConverged
    /// The step became smaller than the relative step tolerance.
    case stepConverged
    /// The gradient, ignoring directions blocked by a bound, fell below the gradient tolerance.
    case gradientConverged
    /// The iteration limit was reached before any tolerance was met.
    case iterationLimit
    /// No step in any damping could lower the cost while the gradient was still large.
    case stalled
    /// No step in any damping could lower the cost, already near a minimum to within rounding.
    case noImprovement

    /// True for the three tolerance-based stops and ``noImprovement``.
    public var isConverged: Bool { self != .iterationLimit && self != .stalled }
}

public struct LeastSquaresSolution: Sendable, Hashable {
    public var parameters: [Double]
    public var residuals: [Double]
    /// ½·Σ rᵢ².
    public var cost: Double
    public var iterations: Int
    public var termination: LeastSquaresTermination

    public init(parameters: [Double], residuals: [Double], cost: Double, iterations: Int, termination: LeastSquaresTermination) {
        self.parameters = parameters
        self.residuals = residuals
        self.cost = cost
        self.iterations = iterations
        self.termination = termination
    }
}

public enum CurveFitterError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Parameter, bound or residual counts do not match.
    case dimensionMismatch
    /// A lower bound is above its upper bound, or a value is not finite.
    case invalidBounds(index: Int)
    /// The model returned a NaN or infinite residual at the starting point.
    case nonFiniteResidual
    /// The task running the fit was cancelled, so it stopped before finishing. The
    /// caller asked for this; it is not a fault in the problem.
    case cancelled
    /// Downward-pointing bands (%T, %R, or non-negative minima data) cannot be
    /// fitted with `baseline: .none`, because non-positive components cannot
    /// represent a positive background; choose a constant or linear baseline, or
    /// convert %T to absorbance first.
    case baselineRequiredForMinima

    public var description: String {
        switch self {
        case .dimensionMismatch:
            "dimensionMismatch"
        case let .invalidBounds(index):
            "invalidBounds(index: \(index))"
        case .nonFiniteResidual:
            "nonFiniteResidual"
        case .cancelled:
            "cancelled"
        case .baselineRequiredForMinima:
            "fitting downward bands (such as %T or %R) requires a constant or linear baseline; choose a baseline or convert %T to absorbance first"
        }
    }
}

/// Tolerances shared by every fitter.
public struct CurveFitterTolerances: Sendable, Hashable, Codable {
    /// Stop when one accepted step lowers the cost by less than this fraction.
    public var cost: Double
    /// Stop when every parameter moves by less than this fraction of its size.
    public var step: Double
    /// Stop when the scaled projected gradient falls below this.
    public var gradient: Double
    public var maximumIterations: Int

    public init(cost: Double = 1e-10, step: Double = 1e-10, gradient: Double = 1e-10, maximumIterations: Int = 200) {
        self.cost = cost
        self.step = step
        self.gradient = gradient
        self.maximumIterations = maximumIterations
    }
}

/// Solves a ``LeastSquaresProblem``. Implementations must keep every returned
/// parameter inside its bounds.
public protocol CurveFitter: Sendable {
    func solve(_ problem: LeastSquaresProblem, tolerances: CurveFitterTolerances) throws(CurveFitterError) -> LeastSquaresSolution
    /// A stable name for the solver, saved with each fit (``FitDiagnostics/solver``).
    var solverName: String { get }
    /// Raise when a change to the solver can change its results, so a saved fit
    /// names the implementation that produced it.
    var solverVersion: Int { get }
}

extension CurveFitter {
    public var solverName: String { String(describing: Self.self) }
    public var solverVersion: Int { 1 }
}

extension LeastSquaresProblem {
    /// Checks counts, finiteness and bound order. Shared by the fitters.
    func validate() throws(CurveFitterError) {
        let n = initial.count
        guard n > 0, lower.count == n, upper.count == n, residualCount > 0 else {
            throw .dimensionMismatch
        }
        for i in 0..<n where !(lower[i] <= upper[i]) || initial[i].isNaN || lower[i].isNaN || upper[i].isNaN {
            throw .invalidBounds(index: i)
        }
    }

    func clamped(_ p: [Double]) -> [Double] {
        var p = p
        for i in p.indices {
            p[i] = min(max(p[i], lower[i]), upper[i])
        }
        return p
    }

    /// Row-major Jacobian: the analytic one when given, else forward differences.
    func evaluateJacobian(at p: [Double], residualsAtP r: [Double]) -> [Double] {
        if let jacobian {
            return jacobian(p)
        }
        let n = p.count
        let m = residualCount
        var j = [Double](repeating: 0, count: m * n)
        for k in 0..<n {
            var h = 1.5e-8 * max(abs(p[k]), 1)
            // Step inward when the parameter sits on its upper bound.
            if p[k] + h > upper[k] { h = -h }
            var shifted = p
            shifted[k] += h
            let rk = residuals(shifted)
            for i in 0..<m {
                j[i * n + k] = (rk[i] - r[i]) / h
            }
        }
        return j
    }
}

func sumOfSquares(_ r: [Double]) -> Double {
    r.reduce(0) { $0 + $1 * $1 }
}
