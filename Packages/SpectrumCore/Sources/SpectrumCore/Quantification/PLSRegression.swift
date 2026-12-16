import Foundation

/// How each x variable is scaled before a multivariate model is fitted.
public enum PLSScaling: String, Sendable, Hashable, Codable, CaseIterable {
    /// Subtract each variable's mean. The usual choice for spectra, because it keeps
    /// strong bands more influential than baseline noise.
    case meanCenter
    /// Subtract the mean and divide by the standard deviation (n − 1), so every
    /// wavenumber counts equally, noisy flat regions included.
    case autoscale
}

/// Partial least squares regression of one y on many x (PLS1), fitted by NIPALS.
///
/// Each component takes the direction in x most covariant with what is left of y,
/// removes it from x and y, and repeats. The result is the usual regression form
/// y = ȳ + Σⱼ (xⱼ − x̄ⱼ)/sⱼ · bⱼ. Matches scikit-learn's `PLSRegression` (predictions
/// and coefficients to 1e-9) in `PLSRegressionTests`.
public struct PLSModel: Sendable, Hashable, Codable {
    public var componentCount: Int
    public var scaling: PLSScaling
    public var xMean: [Double]
    /// Divisor per variable: its standard deviation when autoscaling, else 1.
    public var xScale: [Double]
    public var yMean: Double
    /// bⱼ, acting on scaled x (see the type's formula).
    public var coefficients: [Double]
    /// x weights wₐ (unit length), one row per component.
    public var weights: [[Double]]
    /// x loadings pₐ, one row per component.
    public var loadings: [[Double]]
    /// y loading qₐ per component.
    public var yLoadings: [Double]
    /// Variance of the calibration scores per component, tₐ·tₐ/(n − 1), for Hotelling's T².
    public var scoreVariances: [Double]
    /// Variable importance in projection, one per x variable. Values above about 1
    /// mark the wavenumbers the model leans on most.
    public var vip: [Double]
    /// 99 % limits a new spectrum's T² and Q residual are compared with
    /// (``QuantWarning/unlikeCalibrationSpectra``). nil when the standards are too
    /// few, or fit too perfectly, to estimate one.
    public var hotellingLimit: Double?
    public var residualLimit: Double?

    /// Fits `components` components to rows of `x` (one spectrum per row, all the same length).
    public static func fit(
        x: [[Double]], y: [Double], components: Int, scaling: PLSScaling = .meanCenter
    ) throws(QuantificationError) -> PLSModel {
        let fit = try PLSFit(x: x, y: y, maxComponents: components, scaling: scaling)
        guard components <= fit.availableComponents else {
            throw .tooManyComponents(requested: components, maximum: fit.availableComponents)
        }
        return fit.model(components: components)
    }

    /// Prediction for one spectrum's values on the model's x grid, with its
    /// T² (distance within the model plane) and Q (distance from it). `row` must
    /// hold one value per model variable.
    public func predict(_ row: [Double]) throws(QuantificationError) -> (value: Double, hotellingT2: Double, residualQ: Double) {
        guard row.count == xMean.count else { throw .wrongVariableCount(expected: xMean.count, found: row.count) }
        let scaled = (0..<row.count).map { (row[$0] - xMean[$0]) / xScale[$0] }
        var value = yMean
        for j in scaled.indices { value += scaled[j] * coefficients[j] }
        // Scores by successive deflation, the same way they were found in calibration.
        var residual = scaled
        var t2 = 0.0
        for a in 0..<componentCount {
            var score = 0.0
            for j in residual.indices { score += residual[j] * weights[a][j] }
            for j in residual.indices { residual[j] -= score * loadings[a][j] }
            t2 += score * score / scoreVariances[a]
        }
        let q = residual.reduce(0) { $0 + $1 * $1 }
        return (value, t2, q)
    }
}

/// NIPALS fitted once up to `maxComponents`; models with fewer components reuse the
/// first ones, which is how cross-validation scores every component count in one pass.
struct PLSFit {
    let scaling: PLSScaling
    let xMean: [Double]
    let xScale: [Double]
    let yMean: Double
    let weights: [[Double]]
    let loadings: [[Double]]
    let yLoadings: [Double]
    let scores: [[Double]]
    /// x left after all components were removed, for the Q residual limit.
    let xResidual: [[Double]]
    let n: Int
    let p: Int
    var availableComponents: Int { weights.count }

    init(x: [[Double]], y: [Double], maxComponents: Int, scaling: PLSScaling) throws(QuantificationError) {
        let n = x.count
        guard n >= 2, y.count == n else { throw .tooFewStandards(count: min(n, y.count), needed: 2) }
        let p = x[0].count
        guard p > 0, x.allSatisfy({ $0.count == p }) else { throw .noPointsInRanges }
        guard x.allSatisfy({ $0.allSatisfy(\.isFinite) }), y.allSatisfy(\.isFinite) else {
            throw .nonFiniteValue("Every spectrum value and concentration")
        }
        let maximum = min(n - 1, p)
        guard maxComponents >= 1, maxComponents <= maximum else {
            throw .tooManyComponents(requested: maxComponents, maximum: maximum)
        }
        guard y.contains(where: { $0 != y[0] }) else { throw .noConcentrationSpread }

        let count = Double(n)
        var xMean = [Double](repeating: 0, count: p)
        for row in x { for j in 0..<p { xMean[j] += row[j] } }
        for j in 0..<p { xMean[j] /= count }
        var xScale = [Double](repeating: 1, count: p)
        if scaling == .autoscale {
            var squares = [Double](repeating: 0, count: p)
            for row in x { for j in 0..<p { squares[j] += (row[j] - xMean[j]) * (row[j] - xMean[j]) } }
            for j in 0..<p {
                let sd = (squares[j] / (count - 1)).squareRoot()
                // A constant variable carries nothing; leave it unscaled (it is all zeros after centring).
                xScale[j] = sd > 0 ? sd : 1
            }
        }
        let yMean = y.reduce(0, +) / count

        // x is held as one flat row-major buffer and worked on through pointers:
        // cross-validation refits this many times, and nested arrays were about 50×
        // slower in debug builds.
        var e = [Double](repeating: 0, count: n * p)
        for i in 0..<n { for j in 0..<p { e[i * p + j] = (x[i][j] - xMean[j]) / xScale[j] } }
        var f = y.map { $0 - yMean }
        let initialScale = e.reduce(0) { $0 + $1 * $1 }.squareRoot() * f.reduce(0) { $0 + $1 * $1 }.squareRoot()
        var weights: [[Double]] = []
        var loadings: [[Double]] = []
        var yLoadings: [Double] = []
        var scores: [[Double]] = []
        for _ in 0..<maxComponents {
            // Each component is a full pass over x; let a superseded build stop early.
            if Task.isCancelled { throw .cancelled }
            var w = [Double](repeating: 0, count: p)
            var t = [Double](repeating: 0, count: n)
            var load = [Double](repeating: 0, count: p)
            var q = 0.0
            let found: Bool = e.withUnsafeMutableBufferPointer { e in
                w.withUnsafeMutableBufferPointer { w in
                    t.withUnsafeMutableBufferPointer { t in
                        load.withUnsafeMutableBufferPointer { load in
                            f.withUnsafeMutableBufferPointer { f in
                                Self.component(e: e, f: f, n: n, p: p, initialScale: initialScale, w: w, t: t, load: load, q: &q)
                            }
                        }
                    }
                }
            }
            // y is fully explained, or x has nothing left that covaries with it:
            // stop here and offer only the components found so far.
            guard found else { break }
            weights.append(w)
            loadings.append(load)
            yLoadings.append(q)
            scores.append(t)
        }
        guard !weights.isEmpty else { throw .noResponseSpread }
        self.scaling = scaling
        self.xMean = xMean
        self.xScale = xScale
        self.yMean = yMean
        self.weights = weights
        self.loadings = loadings
        self.yLoadings = yLoadings
        self.scores = scores
        self.xResidual = (0..<n).map { Array(e[($0 * p)..<($0 * p + p)]) }
        self.n = n
        self.p = p
    }

    /// One NIPALS component: w = Eᵀf/‖Eᵀf‖, t = Ew, p = Eᵀt/tᵀt, q = fᵀt/tᵀt, then
    /// E −= tpᵀ and f −= qt. Returns false when Eᵀf is negligible, either against
    /// what is left of E and f or against `initialScale` (‖E₀‖·‖f₀‖ before any
    /// component). The second test stops a rank-deficient set at its rank instead
    /// of fitting further components to rounding noise.
    private static func component(
        e: UnsafeMutableBufferPointer<Double>, f: UnsafeMutableBufferPointer<Double>, n: Int, p: Int,
        initialScale: Double,
        w: UnsafeMutableBufferPointer<Double>, t: UnsafeMutableBufferPointer<Double>,
        load: UnsafeMutableBufferPointer<Double>, q: inout Double
    ) -> Bool {
        var eSquares = 0.0
        var fSquares = 0.0
        for i in 0..<n {
            let fi = f[i]
            fSquares += fi * fi
            let row = i * p
            for j in 0..<p {
                let v = e[row + j]
                w[j] += v * fi
                eSquares += v * v
            }
        }
        var norm = 0.0
        for j in 0..<p { norm += w[j] * w[j] }
        norm = norm.squareRoot()
        let scale = eSquares.squareRoot() * fSquares.squareRoot()
        guard scale > 0, norm > 1e-10 * scale, norm > 1e-10 * initialScale else { return false }
        for j in 0..<p { w[j] /= norm }
        var tt = 0.0
        for i in 0..<n {
            let row = i * p
            var sum = 0.0
            for j in 0..<p { sum += e[row + j] * w[j] }
            t[i] = sum
            tt += sum * sum
        }
        var ft = 0.0
        for i in 0..<n {
            let row = i * p
            let ti = t[i]
            ft += f[i] * ti
            for j in 0..<p { load[j] += e[row + j] * ti }
        }
        for j in 0..<p { load[j] /= tt }
        q = ft / tt
        for i in 0..<n {
            let row = i * p
            let ti = t[i]
            for j in 0..<p { e[row + j] -= ti * load[j] }
            f[i] -= q * ti
        }
        return true
    }

    /// b = W (PᵀW)⁻¹ q using the first `a` components.
    func coefficients(components a: Int) -> [Double] {
        // PᵀW is upper triangular with a unit diagonal for NIPALS, but solving it in
        // general keeps this correct without relying on that.
        var matrix = (0..<a).map { r in (0..<a).map { c in Self.dot(loadings[r], weights[c]) } }
        var rhs = Array(yLoadings[0..<a])
        let solved = Self.solve(&matrix, &rhs)
        var b = [Double](repeating: 0, count: p)
        b.withUnsafeMutableBufferPointer { b in
            for k in 0..<a {
                weights[k].withUnsafeBufferPointer { w in
                    let factor = solved[k]
                    for j in 0..<w.count { b[j] += w[j] * factor }
                }
            }
        }
        return b
    }

    func predict(_ row: [Double], components a: Int, coefficients b: [Double]) -> Double {
        var value = yMean
        row.withUnsafeBufferPointer { row in
            xMean.withUnsafeBufferPointer { mean in
                xScale.withUnsafeBufferPointer { scale in
                    b.withUnsafeBufferPointer { b in
                        for j in 0..<row.count { value += (row[j] - mean[j]) / scale[j] * b[j] }
                    }
                }
            }
        }
        return value
    }

    static func dot(_ a: [Double], _ b: [Double]) -> Double {
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                var sum = 0.0
                for j in 0..<a.count { sum += a[j] * b[j] }
                return sum
            }
        }
    }

    /// - Parameter heldOutResiduals: Q residuals of standards predicted while left out
    ///   in cross-validation. They show how far a genuinely new spectrum of the same
    ///   kind sits from the model, so the Q limit is set from them when given; the
    ///   standards' own residuals are smaller (the model was fitted to them) and give
    ///   a limit that flags ordinary new spectra.
    func model(components a: Int, heldOutResiduals: [Double]? = nil) -> PLSModel {
        let b = coefficients(components: a)
        let count = Double(n)
        var variances: [Double] = []
        var explained: [Double] = []
        for k in 0..<a {
            let tt = scores[k].reduce(0.0) { $0 + $1 * $1 }
            variances.append(tt / (count - 1))
            // SSₐ = qₐ² tₐ·tₐ, the y variance component a explains.
            explained.append(yLoadings[k] * yLoadings[k] * tt)
        }
        // VIP_j = √(p · Σₐ SSₐ wₐⱼ² / Σₐ SSₐ).
        let total = explained.reduce(0, +)
        var vip = [Double](repeating: 0, count: p)
        if total > 0 {
            for j in 0..<p {
                var sum = 0.0
                for k in 0..<a { sum += explained[k] * weights[k][j] * weights[k][j] }
                vip[j] = (Double(p) * sum / total).squareRoot()
            }
        }
        // Residuals left after `a` components: the final residual plus the parts of
        // components a+1… that this smaller model does not remove.
        var residualQ = [Double](repeating: 0, count: n)
        for i in 0..<n {
            for j in 0..<p {
                var r = xResidual[i][j]
                for k in a..<loadings.count { r += scores[k][i] * loadings[k][j] }
                residualQ[i] += r * r
            }
        }
        return PLSModel(
            componentCount: a, scaling: scaling, xMean: xMean, xScale: xScale, yMean: yMean, coefficients: b,
            weights: Array(weights[0..<a]), loadings: Array(loadings[0..<a]), yLoadings: Array(yLoadings[0..<a]),
            scoreVariances: variances, vip: vip,
            hotellingLimit: Self.hotellingLimit(components: a, samples: n, confidence: 0.99),
            residualLimit: Self.residualLimit(heldOutResiduals ?? residualQ, confidence: 0.99)
        )
    }

    /// Q residual of one raw row after each of the first `count` components:
    /// element a − 1 is the residual left by an a-component model.
    func residuals(_ row: [Double], upTo count: Int) -> [Double] {
        var e = (0..<p).map { (row[$0] - xMean[$0]) / xScale[$0] }
        var out: [Double] = []
        for k in 0..<count {
            let score = Self.dot(e, weights[k])
            loadings[k].withUnsafeBufferPointer { load in
                for j in 0..<p { e[j] -= score * load[j] }
            }
            out.append(Self.dot(e, e))
        }
        return out
    }

    /// T² limit for a new observation: A(n² − 1)/(n(n − A)) · F(α; A, n − A).
    /// With n − A < 1 there is no F distribution, so there is no limit.
    static func hotellingLimit(components a: Int, samples n: Int, confidence: Double) -> Double? {
        guard n - a >= 1 else { return nil }
        let (d1, d2) = (Double(a), Double(n - a))
        let f = fQuantile(confidence, d1: d1, d2: d2)
        return d1 * (Double(n * n) - 1) / (Double(n) * d2) * f
    }

    /// Q limit by Box's approximation g·χ²(h) fitted to the calibration residuals'
    /// mean and variance (Nomikos & MacGregor 1995), with Wilson–Hilferty for the χ²
    /// quantile.
    static func residualLimit(_ q: [Double], confidence: Double) -> Double? {
        let count = Double(q.count)
        let mean = q.reduce(0, +) / count
        let variance = q.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / max(count - 1, 1)
        guard mean > 0 else { return nil }
        guard variance > 0 else { return mean * 2 }
        let g = variance / (2 * mean)
        let h = 2 * mean * mean / variance
        let z = normalQuantile(confidence)
        let c = 2 / (9 * h)
        return g * h * pow(max(1 - c + z * c.squareRoot(), 0), 3)
    }

    static func fQuantile(_ p: Double, d1: Double, d2: Double) -> Double {
        var low = 0.0
        var high = 1.0
        while QuantStatistics.fCDF(high, d1: d1, d2: d2) < p && high < 1e12 { high *= 2 }
        for _ in 0..<200 {
            let mid = (low + high) / 2
            if QuantStatistics.fCDF(mid, d1: d1, d2: d2) < p { low = mid } else { high = mid }
            if high - low <= 1e-13 * max(1, mid) { break }
        }
        return (low + high) / 2
    }

    /// Standard normal quantile, as the t quantile's limit at very large df.
    static func normalQuantile(_ p: Double) -> Double {
        QuantStatistics.studentTQuantile(p, df: 1e9)
    }

    /// Gaussian elimination with partial pivoting for the small A×A system.
    static func solve(_ a: inout [[Double]], _ b: inout [Double]) -> [Double] {
        let n = b.count
        for col in 0..<n {
            let pivot = (col..<n).max { abs(a[$0][col]) < abs(a[$1][col]) }!
            a.swapAt(col, pivot)
            b.swapAt(col, pivot)
            for row in (col + 1)..<n {
                let factor = a[row][col] / a[col][col]
                for k in col..<n { a[row][k] -= factor * a[col][k] }
                b[row] -= factor * b[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[row]
            for k in (row + 1)..<n { sum -= a[row][k] * x[k] }
            x[row] = sum / a[row][row]
        }
        return x
    }
}
