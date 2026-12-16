import Foundation

/// Polynomial pixel-to-position calibration: x = c₀ + c₁·p + c₂·p² + …
/// (`PixelCalibrationParameters`).
public enum PixelCalibration {
    /// Coefficients fitted to known (pixel, position) pairs, and how well they fit.
    public struct Fit: Sendable, Hashable {
        /// c₀, c₁, … in increasing power of the pixel number.
        public let coefficients: [Double]
        /// Known position minus calibrated position, per pair, in the order given.
        public let residuals: [Double]
        /// Root-mean-square of `residuals`.
        public var rmsResidual: Double {
            residuals.isEmpty ? 0 : (residuals.reduce(0) { $0 + $1 * $1 } / Double(residuals.count)).squareRoot()
        }
    }

    /// The polynomial at `p`, by Horner's rule.
    public static func evaluate(_ coefficients: [Double], at p: Double) -> Double {
        coefficients.reversed().reduce(0) { $0 * p + $1 }
    }

    /// Least-squares coefficients of an `order` polynomial through `pairs` of
    /// (pixel, known position), such as emission lines of a neon lamp or the bands of
    /// a polystyrene or cyclohexane standard.
    ///
    /// The fit runs on pixels centred on their mean and scaled to ±1, solved by
    /// Householder QR, then expanded back into powers of the pixel number. Centring
    /// keeps a 4th-order fit over 2 000 pixels well conditioned, where the raw
    /// Vandermonde matrix spans 16 orders of magnitude.
    public static func fit(pairs: [(pixel: Double, position: Double)], order: Int) throws(ProcessingError) -> Fit {
        guard (1...PixelCalibrationParameters.maximumOrder).contains(order) else {
            throw .invalidParameter("the calibration order must be 1 to \(PixelCalibrationParameters.maximumOrder)")
        }
        guard pairs.allSatisfy({ $0.pixel.isFinite && $0.position.isFinite }) else {
            throw .invalidParameter("calibration pairs must be finite numbers")
        }
        let distinct = Set(pairs.map(\.pixel)).count
        guard distinct > order else {
            throw .invalidParameter("an order-\(order) calibration needs at least \(order + 1) pairs at different pixels; \(distinct) given")
        }

        let pixels = pairs.map(\.pixel)
        let mean = pixels.reduce(0, +) / Double(pixels.count)
        let scale = pixels.map { abs($0 - mean) }.max()!
        let columns = order + 1
        // Row-major design matrix in t = (p − mean) / scale.
        var a = pixels.map { p -> [Double] in
            let t = (p - mean) / scale
            return (0..<columns).map { pow(t, Double($0)) }
        }
        var b = pairs.map(\.position)
        let inScaled = try solveLeastSquares(&a, &b, columns: columns)

        // Σ bⱼ tʲ with t = u·p + v, expanded by the binomial theorem.
        let u = 1 / scale, v = -mean / scale
        var coefficients = [Double](repeating: 0, count: columns)
        for j in 0..<columns {
            for i in 0...j {
                coefficients[i] += inScaled[j] * binomial(j, i) * pow(u, Double(i)) * pow(v, Double(j - i))
            }
        }
        let residuals = pairs.map { $0.position - evaluate(coefficients, at: $0.pixel) }
        return Fit(coefficients: coefficients, residuals: residuals)
    }

    /// Solves min ‖A·x − b‖ for a full-rank `a` (rows × columns) by Householder QR.
    private static func solveLeastSquares(_ a: inout [[Double]], _ b: inout [Double], columns: Int) throws(ProcessingError) -> [Double] {
        let rows = a.count
        for k in 0..<columns {
            var norm = 0.0
            for i in k..<rows { norm += a[i][k] * a[i][k] }
            norm = norm.squareRoot()
            guard norm > 1e-12 else {
                throw .invalidParameter("the calibration pairs do not determine an order-\(columns - 1) polynomial")
            }
            let alpha = a[k][k] > 0 ? -norm : norm
            var v = [Double](repeating: 0, count: rows)
            v[k] = a[k][k] - alpha
            for i in (k + 1)..<rows { v[i] = a[i][k] }
            let vv = v[k...].reduce(0) { $0 + $1 * $1 }
            guard vv > 0 else { continue }
            for j in k..<columns {
                var dot = 0.0
                for i in k..<rows { dot += v[i] * a[i][j] }
                let f = 2 * dot / vv
                for i in k..<rows { a[i][j] -= f * v[i] }
            }
            var dot = 0.0
            for i in k..<rows { dot += v[i] * b[i] }
            let f = 2 * dot / vv
            for i in k..<rows { b[i] -= f * v[i] }
        }
        var x = [Double](repeating: 0, count: columns)
        for k in stride(from: columns - 1, through: 0, by: -1) {
            var sum = b[k]
            for j in (k + 1)..<columns { sum -= a[k][j] * x[j] }
            x[k] = sum / a[k][k]
        }
        return x
    }

    private static func binomial(_ n: Int, _ k: Int) -> Double {
        var result = 1.0
        for i in 0..<k { result = result * Double(n - i) / Double(i + 1) }
        return result
    }
}

extension Spectrum {
    /// Replaces x with the calibration polynomial of each point's pixel number
    /// (`PixelCalibrationParameters`). y values and point order are kept.
    ///
    /// The calibrated axis must still run one way: a polynomial that turns back
    /// inside the data would give two points the same position, so it throws.
    public func pixelCalibrated(_ parameters: PixelCalibrationParameters) throws(ProcessingError) -> Spectrum {
        let coefficients = parameters.coefficients
        guard (1...(PixelCalibrationParameters.maximumOrder + 1)).contains(coefficients.count) else {
            throw .invalidParameter("give 1 to \(PixelCalibrationParameters.maximumOrder + 1) calibration coefficients")
        }
        guard coefficients.allSatisfy(\.isFinite) else {
            throw .invalidParameter("calibration coefficients must be finite numbers")
        }
        let pixels: [Double] = switch parameters.source {
        case .pointIndex: xValues.indices.map { Double($0 + parameters.firstPixel) }
        case .xValues: xValues
        }
        let x = pixels.map { PixelCalibration.evaluate(coefficients, at: $0) }
        guard XGrid.direction(of: x) != nil else {
            throw .invalidParameter("the calibration polynomial turns back within the data, so two points would share a position")
        }
        return try derived(xValues: x, yValues: yValues, xUnit: parameters.outputUnit)
    }
}
