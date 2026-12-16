import Foundation

/// The scatter-correction coefficients MSC fitted: y ≈ intercept + slope × reference.
public struct MSCCoefficients: Sendable, Hashable {
    /// a in y ≈ a + b·r.
    public var intercept: Double
    /// b in y ≈ a + b·r.
    public var slope: Double
    /// Points the fit used.
    public var pointCount: Int
}

extension Spectrum {
    // MARK: SNV

    /// Standard normal variate (Barnes, Dhanoa & Lister 1989, Appl. Spectrosc.
    /// 43:772): y' = (y − ȳ) / s, where ȳ and s are the mean and the sample standard
    /// deviation, s² = Σ(y − ȳ)² / (n − 1), of the points inside `range` (every point
    /// when nil). That is `numpy.std(ddof=1)`; note NumPy's default is ddof=0, which
    /// scales the result by √(n / (n − 1)).
    ///
    /// Every point is corrected; the result is unitless (`.arbitrary`).
    public func standardNormalVariate(range: ClosedRange<Double>? = nil) throws(ProcessingError) -> Spectrum {
        let values = range.map { r in zip(xValues, yValues).filter { r.contains($0.0) }.map(\.1) } ?? yValues
        guard !values.isEmpty else { throw .emptyRange }
        guard values.count >= 2 else { throw .tooFewPoints(needed: 2, available: values.count) }
        let n = Double(values.count)
        let mean = values.reduce(0, +) / n
        let sumSquares = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        let sd = (sumSquares / (n - 1)).squareRoot()
        guard sd > 0, sd.isFinite else {
            throw .invalidParameter("the spectrum is flat where SNV measures it, so its standard deviation is 0")
        }
        return try derived(yValues: yValues.map { ($0 - mean) / sd }, yUnit: .arbitrary)
    }

    // MARK: MSC

    /// Multiplicative scatter correction (Geladi, MacDougall & Martens 1985, Appl.
    /// Spectrosc. 39:491): fits y ≈ a + b·r by ordinary least squares over the points
    /// inside `range` (all overlapping points when nil), then returns y' = (y − a) / b
    /// at every point of this spectrum.
    ///
    /// When the x values differ, `reference` is linearly interpolated onto this
    /// spectrum's x values the way Combine does (`combined(with:_:)`); points outside
    /// the reference's x range are left out of the fit but still corrected. x and y
    /// units must match the reference's.
    public func multiplicativeScatterCorrected(
        reference: Spectrum, range: ClosedRange<Double>? = nil
    ) throws(ProcessingError) -> Spectrum {
        let c = try mscCoefficients(reference: reference, range: range)
        return try derived(yValues: yValues.map { ($0 - c.intercept) / c.slope })
    }

    /// The a and b ``multiplicativeScatterCorrected(reference:range:)`` divides by.
    public func mscCoefficients(
        reference: Spectrum, range: ClosedRange<Double>? = nil
    ) throws(ProcessingError) -> MSCCoefficients {
        guard xUnit == reference.xUnit else {
            throw .incompatibleUnits("x units differ: \(xUnit.rawValue) and \(reference.xUnit.rawValue)")
        }
        guard yUnit == reference.yUnit else {
            throw .incompatibleUnits("y units differ: \(yUnit.rawValue) and \(reference.yUnit.rawValue)")
        }
        var r = [Double](), y = [Double]()
        let interpolator: LinearInterpolator?
        if xValues == reference.xValues {
            interpolator = nil
        } else {
            try requireMonotonicX()
            interpolator = try LinearInterpolator(reference)
        }
        for i in xValues.indices where range?.contains(xValues[i]) ?? true {
            let value: Double?
            if let interpolator { value = interpolator.value(at: xValues[i]) } else { value = reference.yValues[i] }
            guard let value else { continue }
            r.append(value)
            y.append(yValues[i])
        }
        guard !r.isEmpty else { throw range == nil ? .noOverlap : .emptyRange }
        guard r.count >= 2 else { throw .tooFewPoints(needed: 2, available: r.count) }

        let n = Double(r.count)
        let rMean = r.reduce(0, +) / n
        let yMean = y.reduce(0, +) / n
        var srr = 0.0, sry = 0.0
        for i in r.indices {
            srr += (r[i] - rMean) * (r[i] - rMean)
            sry += (r[i] - rMean) * (y[i] - yMean)
        }
        guard srr > 0 else { throw .invalidParameter("the MSC reference is flat over the fitted points") }
        let slope = sry / srr
        guard slope > 0, slope.isFinite else {
            throw .invalidParameter("the spectrum does not scale positively with the MSC reference (fitted slope \(slope))")
        }
        return MSCCoefficients(intercept: yMean - slope * rMean, slope: slope, pointCount: r.count)
    }

    // MARK: Detrend

    /// Subtracts the least-squares polynomial of `order` (0 to 3) in x, fitted to the
    /// points inside `range` (every point when nil), from every point. Matches
    /// `y − numpy.polyval(numpy.polyfit(x, y, order), x)`; order 1 matches
    /// `scipy.signal.detrend(type="linear")` on the whole spectrum.
    ///
    /// On `%T` and `%R` spectra, zero-centered residuals are no longer valid percent
    /// transmittance or reflectance, so the result carries `.arbitrary` (like SNV).
    public func detrended(order: Int, range: ClosedRange<Double>? = nil) throws(ProcessingError) -> Spectrum {
        let outputUnit: YUnit = (yUnit == .transmittancePercent || yUnit == .reflectancePercent) ? .arbitrary : yUnit
        return try derived(yValues: zip(yValues, try trend(order: order, range: range)).map { $0 - $1 }, yUnit: outputUnit)
    }

    /// Replays a stored ``DetrendParameters`` step, preserving the legacy v1 y unit
    /// when `parameters.replaysVersion1` is true.
    func detrended(_ parameters: DetrendParameters) throws(ProcessingError) -> Spectrum {
        if parameters.replaysVersion1 {
            return try derived(yValues: zip(yValues, try trend(order: parameters.order, range: parameters.range)).map { $0 - $1 })
        }
        return try detrended(order: parameters.order, range: parameters.range)
    }

    /// The polynomial ``detrended(order:range:)`` subtracts, at every x.
    public func trend(order: Int, range: ClosedRange<Double>? = nil) throws(ProcessingError) -> [Double] {
        guard DetrendParameters.orders.contains(order) else {
            throw .invalidParameter("detrend order must be 0 to 3")
        }
        var fx = [Double](), fy = [Double]()
        for i in xValues.indices where range?.contains(xValues[i]) ?? true {
            fx.append(xValues[i])
            fy.append(yValues[i])
        }
        guard !fx.isEmpty else { throw .emptyRange }
        guard fx.count > order else { throw .tooFewPoints(needed: order + 1, available: fx.count) }
        if order > 0 { try requireMonotonicX() }
        let polynomial = try ScaledPolynomial.fit(x: fx, y: fy, order: order)
        return xValues.map(polynomial.value(at:))
    }
}

/// A least-squares polynomial in u = (x − center) / scale, which keeps the
/// Vandermonde columns near [−1, 1] so cubic fits at x ≈ 4000 stay well conditioned.
/// Solved by Householder QR, not normal equations.
struct ScaledPolynomial: Sendable {
    let center: Double
    let scale: Double
    /// Coefficients of u⁰, u¹, … .
    let coefficients: [Double]

    func value(at x: Double) -> Double {
        let u = (x - center) / scale
        return coefficients.reversed().reduce(0) { $0 * u + $1 }
    }

    static func fit(x: [Double], y: [Double], order: Int) throws(ProcessingError) -> ScaledPolynomial {
        let low = x.min()!, high = x.max()!
        let center = (low + high) / 2
        let scale = high > low ? (high - low) / 2 : 1
        let m = x.count, k = order + 1
        // Column-major Vandermonde in u.
        var a = [[Double]](repeating: [Double](repeating: 0, count: m), count: k)
        for i in 0..<m {
            let u = (x[i] - center) / scale
            var power = 1.0
            for j in 0..<k {
                a[j][i] = power
                power *= u
            }
        }
        var b = y
        // Householder QR: reduce column j below the diagonal, applying each reflector to b.
        for j in 0..<k {
            var norm = 0.0
            for i in j..<m { norm += a[j][i] * a[j][i] }
            norm = norm.squareRoot()
            guard norm > 0 else { throw .invalidParameter("too few distinct x values for a polynomial of order \(order)") }
            let alpha = a[j][j] > 0 ? -norm : norm
            var v = [Double](repeating: 0, count: m)
            v[j] = a[j][j] - alpha
            for i in (j + 1)..<m { v[i] = a[j][i] }
            let vv = (j..<m).reduce(0) { $0 + v[$1] * v[$1] }
            guard vv > 0 else { continue }
            for col in j..<k {
                let dot = (j..<m).reduce(0) { $0 + v[$1] * a[col][$1] }
                let f = 2 * dot / vv
                for i in j..<m { a[col][i] -= f * v[i] }
            }
            let dot = (j..<m).reduce(0) { $0 + v[$1] * b[$1] }
            let f = 2 * dot / vv
            for i in j..<m { b[i] -= f * v[i] }
        }
        // Back-substitute R c = Qᵀb.
        var c = [Double](repeating: 0, count: k)
        for j in stride(from: k - 1, through: 0, by: -1) {
            var sum = b[j]
            for col in (j + 1)..<k { sum -= a[col][j] * c[col] }
            guard abs(a[j][j]) > 1e-12 * Double(m).squareRoot() else {
                throw .invalidParameter("too few distinct x values for a polynomial of order \(order)")
            }
            c[j] = sum / a[j][j]
        }
        return ScaledPolynomial(center: center, scale: scale, coefficients: c)
    }
}
