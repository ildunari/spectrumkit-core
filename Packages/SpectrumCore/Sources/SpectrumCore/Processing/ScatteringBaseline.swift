import Foundation

/// Scattering baseline: b(x) = a + c·xⁿ, fitted by least squares through the
/// spectrum's own values at anchor positions, then subtracted.
///
/// Light scattered by particles much smaller than the wavelength (Rayleigh
/// scattering) grows as the fourth power of the wavenumber, ν̃⁴ = λ⁻⁴ (Bohren &
/// Huffman, *Absorption and Scattering of Light by Small Particles*, Wiley 1983,
/// chapter 5), so a scattering powder or turbid film lifts the high-wavenumber end of
/// its spectrum along such a curve. Larger particles scatter with a weaker power,
/// which is why Spectragryph's scattering baseline offers powers 2, 3 and 4. On a
/// wavelength axis the same curve has a negative power (−4 for Rayleigh).
///
/// The anchors take the spectrum's y at each x, interpolated between points, as the
/// linear baseline does. With two anchors the curve passes through both; with more
/// it is the least-squares fit of a and c. %T spectra are fitted and corrected in
/// absorbance and converted back, like the other baselines.
extension Spectrum {
    /// The scattering baseline through `anchors` as its own spectrum, for previews.
    public func scatteringBaseline(_ parameters: ScatteringBaselineParameters) throws(ProcessingError) -> Spectrum {
        try inAbsorbance { spectrum throws(ProcessingError) in
            try spectrum.derived(yValues: spectrum.scatteringBaselineValues(parameters))
        }
    }

    /// This spectrum minus the scattering baseline through `anchors`.
    public func subtractingScatteringBaseline(_ parameters: ScatteringBaselineParameters) throws(ProcessingError) -> Spectrum {
        try inAbsorbance { spectrum throws(ProcessingError) in
            let baseline = try spectrum.scatteringBaselineValues(parameters)
            return try spectrum.derived(yValues: zip(spectrum.yValues, baseline).map { $0 - $1 })
        }
    }

    func scatteringBaselineValues(_ parameters: ScatteringBaselineParameters) throws(ProcessingError) -> [Double] {
        let n = parameters.exponent
        guard n.isFinite, n != 0 else {
            throw .invalidParameter("the scattering exponent must be a finite number other than 0")
        }
        guard parameters.anchors.count >= 2 else {
            throw .invalidParameter("a scattering baseline needs at least two anchors")
        }
        let interpolator = try LinearInterpolator(self)
        // xⁿ in units of the largest |x|, so large powers of 4000 cm⁻¹ do not overflow.
        let scale = xValues.map(abs).max() ?? 1
        guard scale > 0 else { throw .invalidParameter("the scattering baseline needs non-zero x values") }
        func power(_ x: Double) throws(ProcessingError) -> Double {
            let u = pow(x / scale, n)
            guard u.isFinite else {
                throw .invalidParameter("x = \(x) has no finite power \(n); use x values above 0")
            }
            return u
        }

        var u = [Double](), y = [Double]()
        for x in parameters.anchors {
            guard x.isFinite else { throw .invalidParameter("anchor x must be finite") }
            guard let value = interpolator.value(at: x) else { throw .outsideRange(x: x) }
            u.append(try power(x))
            y.append(value)
        }
        // Ordinary least squares for y = a + c·u, centred so the sums do not cancel.
        let count = Double(u.count)
        let uMean = u.reduce(0, +) / count, yMean = y.reduce(0, +) / count
        var suu = 0.0, suy = 0.0
        for i in u.indices {
            suu += (u[i] - uMean) * (u[i] - uMean)
            suy += (u[i] - uMean) * (y[i] - yMean)
        }
        let spread = u.map { abs($0 - uMean) }.max() ?? 0
        guard spread > 1e-12 * max(abs(uMean), 1e-300) else {
            throw .invalidParameter("the anchors need at least two different x positions")
        }
        let c = suy / suu
        let a = yMean - c * uMean
        var baseline = [Double]()
        baseline.reserveCapacity(pointCount)
        for x in xValues { baseline.append(a + c * (try power(x))) }
        return baseline
    }
}
