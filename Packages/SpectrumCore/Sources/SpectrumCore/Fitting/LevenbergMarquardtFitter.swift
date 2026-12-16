import Foundation

/// A bounded Levenberg–Marquardt least-squares solver in plain Swift.
///
/// Each iteration solves the damped normal equations (JᵀJ + λ·D)·δ = −Jᵀr, where D
/// holds the largest diagonal of JᵀJ seen so far for each parameter (Moré's
/// scaling, so a center near 1650 cm⁻¹ and a height near 0.1 are damped on the
/// same footing). Bounds are handled with an active set: a parameter sitting on a
/// bound whose gradient pushes it further out is held fixed for that iteration,
/// the rest take the step, and the result is clamped back inside the box. A step
/// is kept only if it lowers the cost; otherwise λ grows tenfold and the step is
/// retried, so the cost never rises.
///
/// A cancelled task stops at the next iteration or retry with
/// ``CurveFitterError/cancelled``, so a fit replaced by a newer edit does not keep
/// computing; an uncancelled fit is unaffected.
///
/// This is the same family of method as MINPACK's `lmder` and SciPy's
/// `least_squares(method="lm")`, without their trust-region refinements. For the
/// problem sizes here (a few thousand points, at most a few dozen parameters) a
/// direct Cholesky solve of the normal equations is fast and accurate enough.
public struct LevenbergMarquardtFitter: CurveFitter {
    public init() {}

    public var solverName: String { "LevenbergMarquardtFitter" }
    public var solverVersion: Int { 2 }

    public func solve(_ problem: LeastSquaresProblem, tolerances: CurveFitterTolerances) throws(CurveFitterError) -> LeastSquaresSolution {
        try problem.validate()
        let n = problem.parameterCount
        let m = problem.residualCount

        var p = problem.clamped(problem.initial)
        var r = problem.residuals(p)
        guard r.count == m else { throw .dimensionMismatch }
        guard r.allSatisfy(\.isFinite) else { throw .nonFiniteResidual }
        var cost = 0.5 * sumOfSquares(r)

        var lambda = 1e-3
        var scale = [Double](repeating: 0, count: n)
        var iterations = 0
        var termination = LeastSquaresTermination.iterationLimit

        iterate: while iterations < tolerances.maximumIterations {
            if Task.isCancelled { throw .cancelled }
            iterations += 1
            let j = problem.evaluateJacobian(at: p, residualsAtP: r)
            guard j.count == m * n else { throw .dimensionMismatch }
            let (a, g) = normalEquations(j, r, m: m, n: n)

            for k in 0..<n {
                scale[k] = max(scale[k], a[k * n + k])
            }

            // Hold parameters whose bound blocks the downhill direction (−g).
            let free = (0..<n).filter { k in
                !((p[k] <= problem.lower[k] && g[k] > 0) || (p[k] >= problem.upper[k] && g[k] < 0))
                    && problem.lower[k] < problem.upper[k]
            }
            if free.isEmpty {
                termination = .gradientConverged
                break
            }

            // MINPACK's gradient test: the largest cosine between r and a column of J.
            let residualNorm = (2 * cost).squareRoot()
            if residualNorm == 0 {
                termination = .gradientConverged
                break
            }
            var largestCosine = 0.0
            for k in free where a[k * n + k] > 0 {
                largestCosine = max(largestCosine, abs(g[k]) / (a[k * n + k].squareRoot() * residualNorm))
            }
            if largestCosine <= tolerances.gradient {
                termination = .gradientConverged
                break
            }

            let f = free.count
            var baseA = [Double](repeating: 0, count: f * f)
            var rhs = [Double](repeating: 0, count: f)
            var dScale = [Double](repeating: 0, count: f)
            for (row, k) in free.enumerated() {
                rhs[row] = -g[k]
                // A parameter with no effect on the residuals gets unit damping.
                dScale[row] = scale[k] > 0 ? scale[k] : 1
                for (col, l) in free.enumerated() {
                    baseA[row * f + col] = a[k * n + l]
                }
            }

            // Undamped / trust-region reference metrics (independent of lambda) so heavy
            // damping cannot shrink the accepted step and mimic cost/step convergence.
            let reference = undampedReference(
                p: p, free: free, baseA: baseA, rhs: rhs, dScale: dScale,
                problem: problem, tolerances: tolerances
            )
            let referencePrered = cost > 0 ? reference.reduction / cost : 0

            var accepted = false
            while lambda < 1e16 {
                if Task.isCancelled { throw .cancelled }
                var reduced = baseA
                for row in 0..<f {
                    reduced[row * f + row] += lambda * dScale[row]
                }
                guard let delta = SmallMatrix.choleskySolve(reduced, rhs, n: f) else {
                    lambda *= 10
                    continue
                }

                var trial = p
                for (row, k) in free.enumerated() {
                    trial[k] += delta[row]
                }
                trial = problem.clamped(trial)
                let trialResiduals = problem.residuals(trial)
                guard trialResiduals.count == m, trialResiduals.allSatisfy(\.isFinite) else {
                    lambda *= 10
                    continue
                }
                let trialCost = 0.5 * sumOfSquares(trialResiduals)
                guard trialCost < cost else {
                    lambda *= 10
                    continue
                }

                var actualStep = [Double](repeating: 0, count: f)
                for (row, k) in free.enumerated() {
                    actualStep[row] = trial[k] - p[k]
                }
                let actred = cost > 0 ? (cost - trialCost) / cost : 0
                let stepReduction = quadraticModelReduction(step: actualStep, baseA: baseA, rhs: rhs)
                let stepPrered = cost > 0 ? stepReduction / cost : 0
                let prered = max(stepPrered, referencePrered)

                // MINPACK ftol gate: require actual reduction, the step's quadratic predicted
                // reduction, and the undamped/Cauchy predicted reduction all within tolerance,
                // with ratio actred / stepPrered <= 2.
                let costSettled = actred <= tolerances.cost
                    && stepPrered >= 0
                    && prered <= tolerances.cost
                    && 0.5 * actred <= stepPrered

                // Gate step convergence on the undamped step (or weakly-damped step when
                // JᵀJ is singular) so large lambda never stops early with a large gradient.
                let takenStepSettled = (0..<n).allSatisfy { k in
                    abs(trial[k] - p[k]) <= tolerances.step * (abs(p[k]) + tolerances.step)
                }
                let stepSettled: Bool
                if reference.hasUndampedStep {
                    stepSettled = takenStepSettled && reference.undampedStepSettled
                } else {
                    let dampingTerm = (0..<f).reduce(0.0) { $0 + lambda * dScale[$1] * delta[$1] * delta[$1] }
                    let curvatureTerm = quadraticForm(delta, baseA: baseA)
                    stepSettled = takenStepSettled && reference.coordinateStepsSmall && dampingTerm <= curvatureTerm
                }

                p = trial
                r = trialResiduals
                cost = trialCost
                lambda = max(lambda / 10, 1e-15)
                accepted = true
                if costSettled {
                    termination = .costConverged
                    break iterate
                }
                if stepSettled {
                    termination = .stepConverged
                    break iterate
                }
                break
            }
            if !accepted {
                // Only report converged `.noImprovement` when we are already near a minimum
                // to within rounding; stalling at huge lambda with a large gradient is `.stalled`.
                let nearMinimum = largestCosine <= max(tolerances.gradient, 1e-6)
                    || referencePrered <= max(tolerances.cost, 1e-12)
                termination = nearMinimum ? .noImprovement : .stalled
                break
            }
        }

        return LeastSquaresSolution(parameters: p, residuals: r, cost: cost, iterations: iterations, termination: termination)
    }

    /// JᵀJ (n×n, row-major) and Jᵀr.
    private func normalEquations(_ j: [Double], _ r: [Double], m: Int, n: Int) -> (a: [Double], g: [Double]) {
        var a = [Double](repeating: 0, count: n * n)
        var g = [Double](repeating: 0, count: n)
        for i in 0..<m {
            let row = i * n
            let ri = r[i]
            for k in 0..<n {
                let jk = j[row + k]
                if jk == 0 { continue }
                g[k] += jk * ri
                for l in k..<n {
                    a[k * n + l] += jk * j[row + l]
                }
            }
        }
        for k in 0..<n {
            for l in 0..<k {
                a[k * n + l] = a[l * n + k]
            }
        }
        return (a, g)
    }

    private struct UndampedReference {
        var reduction: Double
        var hasUndampedStep: Bool
        var undampedStepSettled: Bool
        var coordinateStepsSmall: Bool
    }

    /// Computes λ-independent predicted reductions (coordinate-wise feasible 1D steps,
    /// projected Cauchy step, and undamped Gauss–Newton step when JᵀJ is SPD) and
    /// checks whether the undamped step is already within `tolerances.step`.
    private func undampedReference(
        p: [Double], free: [Int], baseA: [Double], rhs: [Double], dScale: [Double],
        problem: LeastSquaresProblem, tolerances: CurveFitterTolerances
    ) -> UndampedReference {
        let f = free.count
        var reduction = 0.0
        var coordinateStepsSmall = true

        for (row, k) in free.enumerated() {
            let akk = baseA[row * f + row]
            guard akk > 0 else {
                if rhs[row] != 0 { coordinateStepsSmall = false }
                continue
            }
            let sk = min(max(p[k] + rhs[row] / akk, problem.lower[k]), problem.upper[k]) - p[k]
            let r1d = rhs[row] * sk - 0.5 * akk * sk * sk
            if r1d.isFinite, r1d > reduction { reduction = r1d }
            if abs(sk) > tolerances.step * (abs(p[k]) + tolerances.step) { coordinateStepsSmall = false }
        }

        // Projected Cauchy step along D⁻¹(-g).
        let d = (0..<f).map { rhs[$0] / dScale[$0] }
        let rhsDotD = zip(rhs, d).reduce(0.0) { $0 + $1.0 * $1.1 }
        if rhsDotD > 0 {
            let dTAd = quadraticForm(d, baseA: baseA)
            if dTAd > 0 {
                let alpha = rhsDotD / dTAd
                let sC = free.enumerated().map { row, k in
                    min(max(p[k] + alpha * d[row], problem.lower[k]), problem.upper[k]) - p[k]
                }
                let rCauchy = quadraticModelReduction(step: sC, baseA: baseA, rhs: rhs)
                if rCauchy.isFinite, rCauchy > reduction { reduction = rCauchy }
            }
        }

        // Undamped Gauss–Newton step when JᵀJ on the free set is positive definite.
        if let undampedDelta = SmallMatrix.choleskySolve(baseA, rhs, n: f) {
            let sGN = free.enumerated().map { row, k in
                min(max(p[k] + undampedDelta[row], problem.lower[k]), problem.upper[k]) - p[k]
            }
            let rGN = quadraticModelReduction(step: sGN, baseA: baseA, rhs: rhs)
            if rGN.isFinite, rGN > reduction { reduction = rGN }
            let settled = free.enumerated().allSatisfy { row, k in
                abs(sGN[row]) <= tolerances.step * (abs(p[k]) + tolerances.step)
            }
            return UndampedReference(
                reduction: reduction, hasUndampedStep: true,
                undampedStepSettled: settled, coordinateStepsSmall: coordinateStepsSmall
            )
        }
        return UndampedReference(
            reduction: reduction, hasUndampedStep: false,
            undampedStepSettled: false, coordinateStepsSmall: coordinateStepsSmall
        )
    }

    /// Quadratic model decrease −gᵀs − ½ sᵀAs = rhsᵀs − ½ sᵀAs.
    private func quadraticModelReduction(step s: [Double], baseA: [Double], rhs: [Double]) -> Double {
        var linear = 0.0
        for row in s.indices { linear += rhs[row] * s[row] }
        return linear - 0.5 * quadraticForm(s, baseA: baseA)
    }

    /// sᵀAs for symmetric row-major `baseA`.
    private func quadraticForm(_ s: [Double], baseA: [Double]) -> Double {
        let f = s.count
        var sum = 0.0
        for row in 0..<f {
            let sr = s[row]
            if sr == 0 { continue }
            var ad = 0.0
            for col in 0..<f { ad += baseA[row * f + col] * s[col] }
            sum += sr * ad
        }
        return sum
    }
}

/// Dense helpers for the small symmetric systems fitting produces (n up to a few dozen).
enum SmallMatrix {
    /// Lower-triangular L with A = L·Lᵀ, or nil if A is not positive definite.
    static func cholesky(_ a: [Double], n: Int) -> [Double]? {
        var l = [Double](repeating: 0, count: n * n)
        for i in 0..<n {
            for k in 0...i {
                var sum = a[i * n + k]
                for s in 0..<k {
                    sum -= l[i * n + s] * l[k * n + s]
                }
                if i == k {
                    guard sum > 0, sum.isFinite else { return nil }
                    l[i * n + i] = sum.squareRoot()
                } else {
                    l[i * n + k] = sum / l[k * n + k]
                }
            }
        }
        return l
    }

    static func choleskySolve(_ a: [Double], _ b: [Double], n: Int) -> [Double]? {
        guard let l = cholesky(a, n: n) else { return nil }
        return solve(factor: l, b, n: n)
    }

    /// Solves L·Lᵀ·x = b given L.
    static func solve(factor l: [Double], _ b: [Double], n: Int) -> [Double] {
        var y = b
        for i in 0..<n {
            var sum = y[i]
            for k in 0..<i { sum -= l[i * n + k] * y[k] }
            y[i] = sum / l[i * n + i]
        }
        var x = y
        for i in stride(from: n - 1, through: 0, by: -1) {
            var sum = x[i]
            for k in (i + 1)..<n { sum -= l[k * n + i] * x[k] }
            x[i] = sum / l[i * n + i]
        }
        return x
    }

    /// Inverse of a symmetric positive-definite matrix, or nil when it is singular
    /// or so badly conditioned that the inverse would be meaningless.
    ///
    /// The matrix is first scaled to unit diagonal (a correlation-style matrix), so
    /// the condition test measures how close the parameters are to being redundant
    /// rather than how different their units are.
    static func inverseSPD(_ a: [Double], n: Int, maximumCondition: Double = 1e12) -> [Double]? {
        var d = [Double](repeating: 0, count: n)
        for i in 0..<n {
            guard a[i * n + i] > 0 else { return nil }
            d[i] = 1 / a[i * n + i].squareRoot()
        }
        var scaled = a
        for i in 0..<n {
            for k in 0..<n {
                scaled[i * n + k] *= d[i] * d[k]
            }
        }
        guard let l = cholesky(scaled, n: n) else { return nil }
        // The ratio of the largest to smallest diagonal of L, squared, is a cheap
        // lower estimate of the condition number.
        let diagonal = (0..<n).map { l[$0 * n + $0] }
        guard let largest = diagonal.max(), let smallest = diagonal.min(), smallest > 0,
              (largest / smallest) * (largest / smallest) < maximumCondition
        else { return nil }

        var inverse = [Double](repeating: 0, count: n * n)
        for column in 0..<n {
            var e = [Double](repeating: 0, count: n)
            e[column] = 1
            let x = solve(factor: l, e, n: n)
            for row in 0..<n {
                inverse[row * n + column] = x[row] * d[row] * d[column]
            }
        }
        return inverse
    }
}
