import Foundation

public enum DerivativeMethod: Sendable, Hashable, Codable {
    /// Three-point differences that use the actual x spacing, so uneven grids are fine.
    /// Exact for quadratics in the interior. Ends: the first derivative uses one-sided
    /// three-point formulas (also exact for quadratics); the second derivative repeats the
    /// value of the nearest interior point. Third and fourth derivatives use five-point
    /// stencils (centred, or shifted inward at the ends), exact for quartics on any grid.
    /// No smoothing, so noise is amplified, more so with each order.
    case finiteDifference
    /// Savitzky–Golay derivative over `window` points. Smooths while differentiating.
    /// Needs nearly evenly spaced x (`requireUniformSpacing`: x rounded on export
    /// passes, a gap or a change of step does not). On a grid that is even once
    /// rounding of the printed x values is allowed for (`isEvenUpToRounding`), the
    /// fit runs in point index, as Spectragryph and SciPy do. On any other accepted
    /// grid the local polynomial is fitted against the actual x values, because a
    /// small irregularity in x that the index fit ignores grows with each derivative
    /// order: a 0.9 % wobble puts a false feature of 0.17 into the fourth derivative
    /// of a straight line. `polynomialOrder` must be at least the derivative order.
    case savitzkyGolay(window: Int, polynomialOrder: Int)
    /// Spectragryph's Derivative with "smooth before derivation" checked: the spectrum
    /// is first smoothed as ``Spectrum/spectragryphDerivativeSmoothing()`` describes,
    /// then differentiated as `.finiteDifference`. Spectragryph labels its neighbour
    /// differences at the higher x; these are centred on each point instead, so its
    /// second derivative is this one shifted by one point. First and second
    /// derivatives only: how Spectragryph forms its third and fourth is not known.
    case spectragryphSmoothed
}

extension Spectrum {
    /// The `order`-th derivative (1 to 4) of y with respect to x, in y units per x unit
    /// to the power `order`. The sign follows the true x values, so a spectrum stored
    /// high-to-low wavenumber gives the same derivative as the same data stored low-to-high.
    /// The result's y unit is `.arbitrary`.
    public func derivative(order: Int, method: DerivativeMethod) throws(ProcessingError) -> Spectrum {
        guard (1...4).contains(order) else {
            throw .invalidParameter("derivative order must be 1, 2, 3 or 4")
        }
        let values: [Double]
        switch method {
        case .finiteDifference:
            try requirePoints(order <= 2 ? 3 : 5)
            try requireMonotonicX()
            switch order {
            case 1: values = firstDifference()
            case 2: values = secondDifference()
            default: values = fivePointDifference(order: order)
            }
        case .spectragryphSmoothed:
            guard order <= 2 else {
                throw .invalidParameter(
                    "Spectragryph smoothing gives first and second derivatives only; use finite differences or a Savitzky–Golay window for order \(order)")
            }
            try requireMonotonicX()
            let smoothed = try derived(yValues: spectragryphDerivativeSmoothing())
            values = order == 1 ? smoothed.firstDifference() : smoothed.secondDifference()
        case let .savitzkyGolay(window, polynomialOrder):
            guard polynomialOrder >= order else {
                throw .invalidParameter(
                    "a Savitzky–Golay derivative of order \(order) needs a polynomial order of at least \(order) (got \(polynomialOrder))")
            }
            try requirePoints(window)
            try requireUniformSpacing()
            if isEvenUpToRounding {
                let perIndex = try SavitzkyGolay.apply(
                    yValues, window: window, polynomialOrder: polynomialOrder, derivative: order)
                let scale = pow(meanXStep, Double(order))
                values = perIndex.map { $0 / scale }
            } else {
                values = try SavitzkyGolay.derivative(
                    yValues, x: xValues, window: window, polynomialOrder: polynomialOrder, derivative: order)
            }
        }
        return try derived(yValues: values, yUnit: .arbitrary)
    }

    private func firstDifference() -> [Double] {
        let x = xValues, y = yValues, n = pointCount
        var d = [Double](repeating: 0, count: n)
        for i in 1..<(n - 1) {
            let h1 = x[i] - x[i - 1], h2 = x[i + 1] - x[i]
            d[i] = -h2 / (h1 * (h1 + h2)) * y[i - 1]
                + (h2 - h1) / (h1 * h2) * y[i]
                + h1 / (h2 * (h1 + h2)) * y[i + 1]
        }
        do {
            let h1 = x[1] - x[0], h2 = x[2] - x[1]
            d[0] = -(2 * h1 + h2) / (h1 * (h1 + h2)) * y[0]
                + (h1 + h2) / (h1 * h2) * y[1]
                - h1 / (h2 * (h1 + h2)) * y[2]
        }
        do {
            let h1 = x[n - 2] - x[n - 3], h2 = x[n - 1] - x[n - 2]
            d[n - 1] = h2 / (h1 * (h1 + h2)) * y[n - 3]
                - (h1 + h2) / (h1 * h2) * y[n - 2]
                + (2 * h2 + h1) / (h2 * (h1 + h2)) * y[n - 1]
        }
        return d
    }

    private func secondDifference() -> [Double] {
        let x = xValues, y = yValues, n = pointCount
        var d = [Double](repeating: 0, count: n)
        for i in 1..<(n - 1) {
            let h1 = x[i] - x[i - 1], h2 = x[i + 1] - x[i]
            d[i] = 2 * (y[i - 1] / (h1 * (h1 + h2)) - y[i] / (h1 * h2) + y[i + 1] / (h2 * (h1 + h2)))
        }
        d[0] = d[1]
        d[n - 1] = d[n - 2]
        return d
    }

    /// Third or fourth derivative from five-point stencils: each point uses itself and
    /// two neighbours either side, or at the ends the five points nearest the end.
    /// The weights come from Fornberg's recurrence, "Generation of finite difference
    /// formulas on arbitrarily spaced grids", Math. Comp. 51 (1988) 699–706, so uneven
    /// spacing is handled exactly. On an even grid the centred stencils are the usual
    /// (−1, 2, 0, −2, 1)/2h³ and (1, −4, 6, −4, 1)/h⁴.
    private func fivePointDifference(order: Int) -> [Double] {
        let x = xValues, y = yValues, n = pointCount
        return (0..<n).map { i in
            let start = min(max(i - 2, 0), n - 5)
            let stencil = Array(x[start..<(start + 5)])
            let weights = Self.fornbergWeights(at: x[i], points: stencil, derivative: order)
            var sum = 0.0
            for j in 0..<5 { sum += weights[j] * y[start + j] }
            return sum
        }
    }

    /// Weights wⱼ with f⁽ᵐ⁾(z) ≈ Σⱼ wⱼ f(xⱼ), exact for polynomials of degree below
    /// `points.count` (Fornberg 1988, the algorithm on p. 700).
    static func fornbergWeights(at z: Double, points x: [Double], derivative m: Int) -> [Double] {
        let count = x.count
        // c[j][k]: weight of point j for the k-th derivative, built up one point at a time.
        var c = [[Double]](repeating: [Double](repeating: 0, count: m + 1), count: count)
        var c1 = 1.0
        var c4 = x[0] - z
        c[0][0] = 1
        for i in 1..<count {
            let mn = min(i, m)
            var c2 = 1.0
            let c5 = c4
            c4 = x[i] - z
            for j in 0..<i {
                let c3 = x[i] - x[j]
                c2 *= c3
                if j == i - 1 {
                    for k in stride(from: mn, through: 1, by: -1) {
                        c[i][k] = c1 * (Double(k) * c[i - 1][k - 1] - c5 * c[i - 1][k]) / c2
                    }
                    c[i][0] = -c1 * c5 * c[i - 1][0] / c2
                }
                for k in stride(from: mn, through: 1, by: -1) {
                    c[j][k] = (c4 * c[j][k] - Double(k) * c[j][k - 1]) / c3
                }
                c[j][0] = c4 * c[j][0] / c3
            }
            c1 = c2
        }
        return c.map { $0[m] }
    }
}
