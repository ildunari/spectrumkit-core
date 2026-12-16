import Foundation

/// AsLS and arPLS baselines (roadmap addition, decision D20), with settings from
/// `AsLSBaselineParameters` and `ArPLSBaselineParameters`.
///
/// Both fit a smooth curve z to the spectrum y by minimising
/// Σ wᵢ (yᵢ − zᵢ)² + λ Σ (Δ²z)ᵢ², where Δ² is the second difference between neighbouring
/// points. λ sets how stiff the baseline is. The weights w start at 1 and are recomputed
/// from the residual after each solve, so points above the baseline (bands) count less
/// and the curve settles under the bands:
/// - AsLS (Eilers and Boelens 2005): w = p where y > z, else 1 − p.
/// - arPLS (Baek et al., Analyst 2015, 140, 250–257): a logistic weight from the mean
///   and standard deviation of the negative residuals, so noise below the baseline
///   keeps full weight and bands fade out smoothly. It has no p to tune.
///
/// The iteration follows pybaselines 1.2 (`Baseline.asls`, `Baseline.arpls`) step for
/// step, which the validation suite compares against: up to `maxIterations + 1` solves,
/// stopping when ‖w_new − w_old‖ / ‖w_old‖ < tolerance, and returning the baseline from
/// the last solve. The penalty counts points, not x distance, as in pybaselines, so
/// unevenly spaced x values are treated as evenly spaced.
///
/// Each solve is a symmetric pentadiagonal system (W + λ DᵀD), solved by a banded
/// LDLᵀ factorisation in O(n), so long spectra cost a few milliseconds per iteration.
///
/// %T spectra are corrected in absorbance and converted back, as for the other baselines.
/// %R spectra are refused, as for the adaptive baseline (`requireUpwardBands(for:)`).
extension Spectrum {
    /// The AsLS baseline as its own spectrum.
    public func asLSBaseline(_ parameters: AsLSBaselineParameters) throws(ProcessingError) -> Spectrum {
        try inAbsorbance { spectrum throws(ProcessingError) in
            try spectrum.derived(yValues: spectrum.asLSBaselineValues(parameters))
        }
    }

    /// This spectrum minus its AsLS baseline.
    public func subtractingAsLSBaseline(_ parameters: AsLSBaselineParameters) throws(ProcessingError) -> Spectrum {
        try inAbsorbance { spectrum throws(ProcessingError) in
            let baseline = try spectrum.asLSBaselineValues(parameters)
            return try spectrum.derived(yValues: zip(spectrum.yValues, baseline).map { $0 - $1 })
        }
    }

    /// The arPLS baseline as its own spectrum.
    public func arPLSBaseline(_ parameters: ArPLSBaselineParameters) throws(ProcessingError) -> Spectrum {
        try inAbsorbance { spectrum throws(ProcessingError) in
            try spectrum.derived(yValues: spectrum.arPLSBaselineValues(parameters))
        }
    }

    /// This spectrum minus its arPLS baseline.
    public func subtractingArPLSBaseline(_ parameters: ArPLSBaselineParameters) throws(ProcessingError) -> Spectrum {
        try inAbsorbance { spectrum throws(ProcessingError) in
            let baseline = try spectrum.arPLSBaselineValues(parameters)
            return try spectrum.derived(yValues: zip(spectrum.yValues, baseline).map { $0 - $1 })
        }
    }

    // MARK: - Iterations

    func asLSBaselineValues(_ parameters: AsLSBaselineParameters) throws(ProcessingError) -> [Double] {
        try asLSFit(parameters).baseline
    }

    func arPLSBaselineValues(_ parameters: ArPLSBaselineParameters) throws(ProcessingError) -> [Double] {
        try arPLSFit(parameters).baseline
    }

    /// The AsLS baseline and the number of linear solves it took.
    func asLSFit(_ parameters: AsLSBaselineParameters) throws(ProcessingError) -> PenalizedBaselineFit {
        try requireUpwardBands(for: "AsLS")
        guard parameters.p > 0, parameters.p < 1 else {
            throw .invalidParameter("p must be between 0 and 1")
        }
        let p = parameters.p
        return try penalizedBaseline(
            lambda: parameters.lambda, maxIterations: parameters.maxIterations, tolerance: parameters.tolerance
        ) { y, baseline in
            zip(y, baseline).map { $0 > $1 ? p : 1 - p }
        }
    }

    /// The arPLS baseline and the number of linear solves it took.
    func arPLSFit(_ parameters: ArPLSBaselineParameters) throws(ProcessingError) -> PenalizedBaselineFit {
        try requireUpwardBands(for: "arPLS")
        return try penalizedBaseline(
            lambda: parameters.lambda, maxIterations: parameters.maxIterations, tolerance: parameters.tolerance
        ) { y, baseline in
            let residual = zip(y, baseline).map { $0 - $1 }
            let negative = residual.filter { $0 < 0 }
            // Almost everything above the baseline: further weights would be meaningless,
            // so pybaselines stops and keeps the last baseline.
            guard negative.count >= 2 else { return nil }
            let mean = negative.reduce(0, +) / Double(negative.count)
            let variance = negative.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(negative.count - 1)
            let sd = variance > 0 ? variance.squareRoot() : Double.ulpOfOne
            // expit(−(2/σ)(r − (2σ − m))), written as 1 / (1 + exp(…)).
            return residual.map { 1 / (1 + exp((2 / sd) * ($0 - (2 * sd - mean)))) }
        }
    }

    /// The shared reweighting loop. `reweight` returns the next weights from the data and
    /// the current baseline, or nil to stop early and keep the current baseline.
    private func penalizedBaseline(
        lambda: Double,
        maxIterations: Int,
        tolerance: Double,
        reweight: ([Double], [Double]) -> [Double]?
    ) throws(ProcessingError) -> PenalizedBaselineFit {
        guard lambda.isFinite, lambda > 0 else {
            throw .invalidParameter("lambda must be a positive number")
        }
        guard maxIterations >= 0 else {
            throw .invalidParameter("iterations must be zero or more")
        }
        guard tolerance.isFinite, tolerance >= 0 else {
            throw .invalidParameter("tolerance must be zero or more")
        }
        try requirePoints(3)
        // The penalty links neighbouring samples, so they must be neighbours in x.
        try requireMonotonicX()

        let y = yValues
        let system = PentadiagonalPenalty(count: y.count, lambda: lambda)
        var weights = [Double](repeating: 1, count: y.count)
        var baseline = y
        var solves = 0
        for _ in 0...maxIterations {
            // Up to 51 solves on a long spectrum: let a superseded preview stop early.
            if Task.isCancelled { throw .cancelled }
            baseline = system.solve(weights: weights, data: y)
            solves += 1
            guard let next = reweight(y, baseline) else { break }
            let change = zip(next, weights).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }.squareRoot()
            let size = max(weights.reduce(0) { $0 + $1 * $1 }.squareRoot(), Double.ulpOfOne)
            if change / size < tolerance { break }
            weights = next
        }
        guard baseline.allSatisfy(\.isFinite) else {
            throw .invalidParameter("the baseline did not converge; try a smaller lambda")
        }
        return PenalizedBaselineFit(baseline: baseline, solves: solves)
    }
}

/// A fitted AsLS or arPLS baseline, with the number of linear solves for tests and
/// diagnostics.
struct PenalizedBaselineFit {
    var baseline: [Double]
    var solves: Int
}

/// λ DᵀD for the second-difference matrix D, stored as its three upper diagonals, and a
/// solver for (diag(w) + λ DᵀD) z = w ∘ y.
///
/// The matrix is symmetric, pentadiagonal and positive definite whenever at least three
/// weights are positive, so a banded LDLᵀ factorisation without pivoting is stable.
struct PentadiagonalPenalty {
    let count: Int
    /// Main diagonal and the first and second off-diagonals of λ DᵀD.
    private var d0: [Double]
    private var d1: [Double]
    private var d2: [Double]

    init(count n: Int, lambda: Double) {
        count = n
        d0 = [Double](repeating: 0, count: n)
        d1 = [Double](repeating: 0, count: max(n - 1, 0))
        d2 = [Double](repeating: 0, count: max(n - 2, 0))
        // Each row k of D is [1, −2, 1] at columns k, k+1, k+2; DᵀD sums their outer products.
        let row: [Double] = [1, -2, 1]
        for k in 0..<max(n - 2, 0) {
            for a in 0..<3 {
                d0[k + a] += lambda * row[a] * row[a]
                if a < 2 { d1[k + a] += lambda * row[a] * row[a + 1] }
            }
            d2[k] += lambda * row[0] * row[2]
        }
    }

    /// Solves (diag(w) + λ DᵀD) z = w ∘ y by banded LDLᵀ.
    func solve(weights w: [Double], data y: [Double]) -> [Double] {
        let n = count
        // Factor: A = L diag(d) Lᵀ with unit lower-triangular L of bandwidth 2.
        var d = [Double](repeating: 0, count: n)
        var l1 = [Double](repeating: 0, count: n)  // L[i+1][i]
        var l2 = [Double](repeating: 0, count: n)  // L[i+2][i]
        for i in 0..<n {
            var di = d0[i] + w[i]
            if i >= 1 { di -= l1[i - 1] * l1[i - 1] * d[i - 1] }
            if i >= 2 { di -= l2[i - 2] * l2[i - 2] * d[i - 2] }
            d[i] = di
            if i + 1 < n {
                var a1 = d1[i]
                if i >= 1 { a1 -= l2[i - 1] * d[i - 1] * l1[i - 1] }
                l1[i] = a1 / di
            }
            if i + 2 < n { l2[i] = d2[i] / di }
        }
        // Forward: L z = w ∘ y, then divide by d.
        var z = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var value = w[i] * y[i]
            if i >= 1 { value -= l1[i - 1] * z[i - 1] }
            if i >= 2 { value -= l2[i - 2] * z[i - 2] }
            z[i] = value
        }
        for i in 0..<n { z[i] /= d[i] }
        // Back: Lᵀ x = z.
        var x = z
        for i in stride(from: n - 1, through: 0, by: -1) {
            if i + 1 < n { x[i] -= l1[i] * x[i + 1] }
            if i + 2 < n { x[i] -= l2[i] * x[i + 2] }
        }
        return x
    }
}
