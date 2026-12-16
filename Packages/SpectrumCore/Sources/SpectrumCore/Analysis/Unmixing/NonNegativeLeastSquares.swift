import Foundation

/// Least squares with non-negative coefficients: minimise ‖b − A·x‖² subject to
/// x ≥ 0, by the Lawson–Hanson active-set method (Lawson & Hanson, *Solving Least
/// Squares Problems*, 1974, ch. 23, algorithm NNLS). It is the method behind
/// `scipy.optimize.nnls`.
///
/// Columns listed in `free` are not constrained: they stay in the passive set from
/// the start and may take either sign (a baseline offset or slope next to the
/// reference spectra). Each passive-set subproblem is solved by Householder QR, not
/// the normal equations, so a nearly collinear pair loses about half as many digits.
///
/// The search runs on unit-length copies of the columns and scales the coefficients
/// back, so the rank and optimality tolerances are relative to each column's own
/// length: a much smaller but independent column is fitted, not called dependent.
public enum NonNegativeLeastSquares {
    public struct Solution: Sendable, Hashable {
        /// One coefficient per column; constrained ones are 0 or above.
        public var x: [Double]
        /// ‖b − A·x‖.
        public var residualNorm: Double
        /// Passive-set least-squares solves performed.
        public var iterations: Int
        /// False when the iteration limit stopped the search before the optimality
        /// conditions held; `x` is then the last feasible point, not the optimum.
        public var converged: Bool
        /// Constrained columns that could not join the fit because they are linear
        /// combinations (to rounding) of columns already in it. They stay at 0.
        public var dependentColumns: [Int]
    }

    /// Solves for `columns` (n columns, each `target.count` long). `maxIterations`
    /// defaults to 3·n + 10, scipy's default bound for the same algorithm.
    public static func solve(
        columns: [[Double]], target b: [Double], free: Set<Int> = [], maxIterations: Int? = nil
    ) -> Solution {
        precondition(columns.allSatisfy { $0.count == b.count }, "every column needs one value per target point")
        // A zero column stays zero: its gradient is 0, so it never enters, and the
        // final check reports it dependent.
        let lengths = columns.map(norm)
        let unit = zip(columns, lengths).map { column, length in length > 0 ? column.map { $0 / length } : column }
        var solution = solveUnitColumns(unit, target: b, free: free, maxIterations: maxIterations)
        for j in solution.x.indices where lengths[j] > 0 { solution.x[j] /= lengths[j] }
        return solution
    }

    /// The Lawson–Hanson search on columns already scaled to unit length (or zero).
    private static func solveUnitColumns(
        _ columns: [[Double]], target b: [Double], free: Set<Int>, maxIterations: Int?
    ) -> Solution {
        let n = columns.count, m = b.count
        var x = [Double](repeating: 0, count: n)
        guard n > 0, m > 0 else {
            return Solution(x: x, residualNorm: norm(b), iterations: 0, converged: true, dependentColumns: [])
        }
        let limit = maxIterations ?? (3 * n + 10)
        // Dual feasibility tolerance in the units of Aᵀr: ‖a_j‖·‖r‖ scaled by rounding,
        // with every ‖a_j‖ at most 1 here.
        let tolerance = 10 * Double.ulpOfOne * Double(max(m, n)) * max(norm(b), .leastNormalMagnitude)

        var passive = [Bool](repeating: false, count: n)
        var dependent = [Bool](repeating: false, count: n)
        for j in free where j >= 0 && j < n { passive[j] = true }
        var iterations = 0
        if !free.isEmpty {
            let indices = (0..<n).filter { passive[$0] }
            iterations += 1
            if let z = leastSquares(indices.map { columns[$0] }, b) {
                for (k, j) in indices.enumerated() { x[j] = z[k] }
            }
        }

        var converged = false
        // Columns that entered and left again without moving x (rounding at the
        // tolerance); skipped until x changes, so the loop cannot cycle.
        var skipped = Set<Int>()
        outer: while iterations < limit {
            let r = residual(columns, x, b)
            var best = -1, bestW = tolerance
            for j in 0..<n where !passive[j] && !dependent[j] && !skipped.contains(j) {
                let w = dot(columns[j], r)
                if w > bestW { best = j; bestW = w }
            }
            guard best >= 0 else { converged = true; break }
            passive[best] = true
            var moved = false
            while true {
                iterations += 1
                let indices = (0..<n).filter { passive[$0] }
                guard let z = leastSquares(indices.map { columns[$0] }, b) else {
                    // Only the column just added can make the set rank-deficient: the
                    // set only shrinks after the first inner step.
                    passive[best] = false
                    dependent[best] = true
                    continue outer
                }
                let blocking = indices.enumerated().filter { !free.contains($0.element) && z[$0.offset] <= 0 }
                if blocking.isEmpty {
                    for j in 0..<n { x[j] = 0 }
                    for (k, j) in indices.enumerated() { x[j] = z[k] }
                    moved = true
                    break
                }
                // Step from x towards z as far as feasibility allows.
                var alpha = Double.infinity
                var blocked: [Int] = []
                for (k, j) in blocking {
                    let gap = x[j] - z[k]
                    let step = gap > 0 ? x[j] / gap : 0
                    if step < alpha {
                        alpha = step
                        blocked = [j]
                    } else if step == alpha {
                        blocked.append(j)
                    }
                }
                if alpha > 0 { moved = true }
                for (k, j) in indices.enumerated() { x[j] += alpha * (z[k] - x[j]) }
                // Explicitly zero the blocking index(es) attaining alpha so 0.5-ULP
                // rounding cannot leave x[j] slightly positive and stall the loop.
                for j in blocked {
                    x[j] = 0
                    passive[j] = false
                }
                for j in indices where !free.contains(j) && x[j] <= 0 {
                    x[j] = 0
                    passive[j] = false
                }
                if iterations >= limit { break outer }
            }
            if moved { skipped.removeAll() } else { skipped.insert(best) }
        }
        for j in 0..<n where !free.contains(j) { x[j] = max(x[j], 0) }
        // A zero column inside the span of the fitted ones (a duplicate) never
        // re-enters, since its gradient is 0; report it as dependent too.
        let kept = (0..<n).filter { passive[$0] }
        for j in 0..<n where !passive[j] && !dependent[j]
            && leastSquares((kept + [j]).map { columns[$0] }, b) == nil {
            dependent[j] = true
        }
        return Solution(
            x: x, residualNorm: norm(residual(columns, x, b)), iterations: iterations,
            converged: converged, dependentColumns: (0..<n).filter { dependent[$0] })
    }

    /// Unconstrained least squares for the given columns by Householder QR, or nil
    /// when they are rank-deficient to rounding (a diagonal of R below 1e-10 of the
    /// largest column norm).
    static func leastSquares(_ columns: [[Double]], _ b: [Double]) -> [Double]? {
        let p = columns.count, m = b.count
        guard p > 0 else { return [] }
        guard p <= m else { return nil }
        var a = columns
        var y = b
        let scale = columns.map(norm).max() ?? 0
        guard scale > 0 else { return nil }
        var diagonal = [Double](repeating: 0, count: p)
        for k in 0..<p {
            var sigma = 0.0
            for i in k..<m { sigma += a[k][i] * a[k][i] }
            let alpha = (a[k][k] > 0 ? -1.0 : 1.0) * sigma.squareRoot()
            guard abs(alpha) > 1e-10 * scale else { return nil }
            diagonal[k] = alpha
            // v = a_k(k…) − alpha·e_k, stored in place; H = I − 2vvᵀ/vᵀv.
            a[k][k] -= alpha
            var vv = 0.0
            for i in k..<m { vv += a[k][i] * a[k][i] }
            guard vv > 0 else { continue }
            for j in (k + 1)..<p {
                var s = 0.0
                for i in k..<m { s += a[k][i] * a[j][i] }
                let f = 2 * s / vv
                for i in k..<m { a[j][i] -= f * a[k][i] }
            }
            var s = 0.0
            for i in k..<m { s += a[k][i] * y[i] }
            let f = 2 * s / vv
            for i in k..<m { y[i] -= f * a[k][i] }
        }
        // Back-substitute R·z = Qᵀb; R's diagonal is `diagonal`, above it a[j][k].
        var z = [Double](repeating: 0, count: p)
        for k in stride(from: p - 1, through: 0, by: -1) {
            var s = y[k]
            for j in (k + 1)..<p { s -= a[j][k] * z[j] }
            z[k] = s / diagonal[k]
        }
        return z.allSatisfy(\.isFinite) ? z : nil
    }

    static func residual(_ columns: [[Double]], _ x: [Double], _ b: [Double]) -> [Double] {
        var r = b
        for (j, column) in columns.enumerated() where x[j] != 0 {
            for i in r.indices { r[i] -= x[j] * column[i] }
        }
        return r
    }

    static func dot(_ a: [Double], _ b: [Double]) -> Double {
        var s = 0.0
        for i in a.indices { s += a[i] * b[i] }
        return s
    }

    static func norm(_ a: [Double]) -> Double {
        dot(a, a).squareRoot()
    }
}
