import Foundation

/// Savitzky–Golay filter coefficients.
///
/// A Savitzky–Golay filter fits a polynomial of `polynomialOrder` by least squares to the
/// `window` points around each point, then takes the fitted value (or its derivative) at
/// the evaluation position. Because the fit is linear in y, that whole calculation
/// collapses to fixed weights, which this type computes.
public enum SavitzkyGolay {
    /// Weights for the `window` points, in order from the leftmost point.
    ///
    /// - Parameters:
    ///   - window: odd number of points, at least 3.
    ///   - polynomialOrder: 0 up to `window - 1`.
    ///   - derivative: 0 for smoothing, 1 up to `polynomialOrder` for derivatives. The weights give the
    ///     derivative per point index; divide by `step^derivative` for x units.
    ///   - position: where in the window to evaluate, as an offset from the centre
    ///     (`-window/2 ... window/2`). Non-zero positions are used at the spectrum ends.
    public static func coefficients(
        window: Int,
        polynomialOrder: Int,
        derivative: Int = 0,
        position: Int = 0
    ) throws(ProcessingError) -> [Double] {
        try validate(window: window, polynomialOrder: polynomialOrder, derivative: derivative)
        let half = window / 2
        guard abs(position) <= half else {
            throw .invalidParameter("position must lie inside the window")
        }

        // Abscissae scaled to [-1, 1]. Scaling alone does not make high orders safe:
        // the monomial normal equations t^(row+column) lose every digit near order 20.
        // Instead build an orthonormal basis of the fitted polynomials on the window's
        // own points (Vandermonde with Arnoldi; Brubeck, Nakatsukasa & Trefethen,
        // SIAM Review 2021). Checked against exact rational weights, its relative error
        // stays near 1e-14 through window 61 at every order.
        let scale = Double(max(half, 1))
        let t = (-half...half).map { Double($0) / scale }
        let basis = OrthonormalBasis(points: t, order: polynomialOrder)

        // The fit is Σₖ qₖ(s)·⟨qₖ, y⟩, so point j's weight is Σₖ qₖ⁽ᵈ⁾(s)·qₖ[j].
        // For smoothing the evaluation point is a window point, so read the
        // orthonormal vectors directly; they hold the polynomials' values there.
        let atEvaluation: [Double]
        if derivative == 0 {
            atEvaluation = basis.vectors.map { $0[position + half] }
        } else {
            atEvaluation = try basis.derivatives(at: Double(position) / scale, order: derivative)
        }
        let indexScale = pow(scale, Double(derivative))
        return (0..<window).map { j in
            var weight = 0.0
            for k in 0...polynomialOrder { weight += atEvaluation[k] * basis.vectors[k][j] }
            return weight / indexScale
        }
    }

    static func validate(window: Int, polynomialOrder: Int, derivative: Int) throws(ProcessingError) {
        guard window >= 3, window % 2 == 1 else {
            throw .invalidParameter("window must be an odd number of points, at least 3")
        }
        guard polynomialOrder >= 0, polynomialOrder < window else {
            throw .invalidParameter("polynomial order must be between 0 and window - 1")
        }
        guard derivative >= 0, derivative <= polynomialOrder else {
            throw .invalidParameter("derivative order cannot exceed the polynomial order")
        }
    }

    /// How ``apply(_:window:polynomialOrder:derivative:ends:)`` treats the first and
    /// last `window/2` points.
    enum Ends {
        /// Use the polynomial fitted to the first or last full window, evaluated at each
        /// end point's own position (SciPy's `mode="interp"`). A polynomial of degree
        /// ≤ `polynomialOrder` passes through unchanged everywhere.
        case interpolate
        /// Mirror the values past the ends (index −1 reads index 1) and use the centre
        /// weights everywhere (SciPy's `mode="mirror"`, Spectragryph's smoothing).
        case mirror
    }

    /// Applies the filter along the whole array, in point-index units.
    static func apply(
        _ values: [Double],
        window: Int,
        polynomialOrder: Int,
        derivative: Int,
        ends: Ends = .interpolate
    ) throws(ProcessingError) -> [Double] {
        let n = values.count
        guard n >= window else { throw .tooFewPoints(needed: window, available: n) }
        let half = window / 2
        let centre = try coefficients(window: window, polynomialOrder: polynomialOrder, derivative: derivative)
        if ends == .mirror {
            return (0..<n).map { i in
                var sum = 0.0
                for j in 0..<window {
                    sum += centre[j] * values[Spectrum.mirroredIndex(i - half + j, count: n)]
                }
                return sum
            }
        }

        var result = [Double](repeating: 0, count: n)
        for i in half..<(n - half) {
            var sum = 0.0
            for j in 0..<window { sum += centre[j] * values[i - half + j] }
            result[i] = sum
        }
        for offset in 0..<half {
            let position = offset - half
            let leftWeights = try coefficients(
                window: window, polynomialOrder: polynomialOrder, derivative: derivative, position: position)
            let rightWeights = try coefficients(
                window: window, polynomialOrder: polynomialOrder, derivative: derivative, position: -position)
            var left = 0.0
            var right = 0.0
            for j in 0..<window {
                left += leftWeights[j] * values[j]
                right += rightWeights[j] * values[n - window + j]
            }
            result[offset] = left
            result[n - 1 - offset] = right
        }
        return result
    }

    /// The `derivative`-th derivative along the actual `x` values, in y units per x unit
    /// to that power: at each point the polynomial is fitted by least squares to the
    /// `window` points around it at their real x positions and differentiated at the
    /// point's own x. The first and last `window/2` points use the first or last full
    /// window, as `Ends.interpolate` does. Any polynomial of degree ≤ `polynomialOrder`
    /// in x is differentiated exactly, however the x values are spaced. On an exactly
    /// even grid it equals ``apply(_:window:polynomialOrder:derivative:ends:)`` divided
    /// by the step to the power `derivative`, up to rounding.
    static func derivative(
        _ values: [Double],
        x: [Double],
        window: Int,
        polynomialOrder: Int,
        derivative: Int
    ) throws(ProcessingError) -> [Double] {
        try validate(window: window, polynomialOrder: polynomialOrder, derivative: derivative)
        let n = values.count
        guard n >= window else { throw .tooFewPoints(needed: window, available: n) }
        let half = window / 2
        return try (0..<n).map { (i: Int) throws(ProcessingError) -> Double in
            let start = min(max(i - half, 0), n - window)
            let centre = x[start + half]
            // Window x values scaled to about [-1, 1], as in `coefficients`.
            let scale = max(abs(x[start] - centre), abs(x[start + window - 1] - centre))
            guard scale > 0 else { throw .xNotMonotonic }
            let t = (start..<(start + window)).map { (x[$0] - centre) / scale }
            let basis = OrthonormalBasis(points: t, order: polynomialOrder)
            let atEvaluation = try basis.derivatives(at: (x[i] - centre) / scale, order: derivative)
            var sum = 0.0
            for j in 0..<window {
                var weight = 0.0
                for k in 0...polynomialOrder { weight += atEvaluation[k] * basis.vectors[k][j] }
                sum += weight * values[start + j]
            }
            return sum / pow(scale, Double(derivative))
        }
    }

    /// Polynomials q₀ … q_order orthonormal over a set of points, held as their values
    /// at those points plus the Arnoldi recurrence that produced them, so they can
    /// also be differentiated anywhere.
    struct OrthonormalBasis {
        /// `vectors[k][j]` is qₖ at point j.
        private(set) var vectors: [[Double]]
        /// `recurrence[k]` holds the coefficients used to form q_(k+1) from t·qₖ:
        /// t·qₖ = Σᵢ recurrence[k][i]·qᵢ for i ≤ k + 1.
        private(set) var recurrence: [[Double]] = []

        init(points t: [Double], order: Int) {
            let n = t.count
            vectors = [[Double](repeating: 1 / Double(n).squareRoot(), count: n)]
            for k in stride(from: 1, through: order, by: 1) {
                var v = (0..<n).map { t[$0] * vectors[k - 1][$0] }
                var h = [Double](repeating: 0, count: k + 1)
                // Orthogonalize twice against every earlier vector; one pass leaves
                // rounding that grows with order.
                for _ in 0..<2 {
                    for i in 0..<k {
                        let q = vectors[i]
                        var dot = 0.0
                        for j in 0..<n { dot += q[j] * v[j] }
                        h[i] += dot
                        for j in 0..<n { v[j] -= dot * q[j] }
                    }
                }
                let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
                h[k] = norm
                recurrence.append(h)
                vectors.append(v.map { $0 / norm })
            }
        }

        /// d-th derivatives of q₀ … q_order at `s`, from the differentiated recurrence
        /// q⁽ᵈ⁾ₖ = (s·q⁽ᵈ⁾ₖ₋₁ + d·q⁽ᵈ⁻¹⁾ₖ₋₁ − Σᵢ hᵢ·q⁽ᵈ⁾ᵢ) / hₖ.
        func derivatives(at s: Double, order derivative: Int) throws(ProcessingError) -> [Double] {
            let terms = vectors.count
            var table = [[Double]](repeating: [Double](repeating: 0, count: terms), count: derivative + 1)
            table[0][0] = vectors[0][0]
            for k in 1..<terms {
                let h = recurrence[k - 1]
                guard h[k] > 0 else { throw .invalidParameter("Savitzky–Golay system is singular") }
                for d in 0...derivative {
                    var value = s * table[d][k - 1]
                    if d > 0 { value += Double(d) * table[d - 1][k - 1] }
                    for i in 0..<k { value -= h[i] * table[d][i] }
                    table[d][k] = value / h[k]
                }
            }
            return table[derivative]
        }
    }
}
