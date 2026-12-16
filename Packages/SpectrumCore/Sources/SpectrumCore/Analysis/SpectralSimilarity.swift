import Foundation

/// Compares whole spectra, the way a library search ranks reference spectra
/// against a sample (docs/design/plot.md, Structures step 3).
public enum SpectralSimilarity {
    /// Hit quality index from 0 to 1: the squared Pearson correlation of the two
    /// spectra in absorbance over the wavenumber range both cover, sampled on a
    /// common grid. 1 means the same shape up to scale and offset. Negative
    /// correlation counts as 0.
    ///
    /// Returns nil when the spectra do not overlap by at least `minimumOverlap` cm⁻¹,
    /// or either one is flat there.
    public static func hitQuality(
        _ a: Spectrum,
        _ b: Spectrum,
        points: Int = 1_024,
        minimumOverlap: Double = 200
    ) -> Double? {
        guard let pair = pairedAbsorbance(a, b, points: points, minimumOverlap: minimumOverlap) else { return nil }
        return squaredCorrelation(pair.a, pair.b)
    }

    /// Both spectra in absorbance at `points` evenly spaced wavenumbers across the
    /// range they share (narrowed to `within` when given). Grid points either
    /// spectrum cannot read (including masked non-positive `%T <= 0` samples) are
    /// skipped. Nil when the y units are incompatible, the shared range is narrower
    /// than `minimumOverlap` cm⁻¹, or fewer than two points remain.
    static func pairedAbsorbance(
        _ a: Spectrum,
        _ b: Spectrum,
        points: Int,
        minimumOverlap: Double,
        within limit: ClosedRange<Double>? = nil
    ) -> (wavenumbers: [Double], a: [Double], b: [Double], gridIndices: [Int], overlap: ClosedRange<Double>)? {
        pairedAbsorbance(Sampled(a), Sampled(b), points: points, minimumOverlap: minimumOverlap, within: limit)
    }

    static func pairedAbsorbance(
        _ sa: Sampled,
        _ sb: Sampled,
        points: Int,
        minimumOverlap: Double,
        within limit: ClosedRange<Double>? = nil
    ) -> (wavenumbers: [Double], a: [Double], b: [Double], gridIndices: [Int], overlap: ClosedRange<Double>)? {
        // Y units must be compatible (absorbance ↔ %T, or identical non-convertible units).
        guard sa.isYUnitCompatible(with: sb) else { return nil }
        // A Raman shift is only comparable with another Raman shift.
        guard sa.isRamanShift == sb.isRamanShift, let ra = sa.wavenumberRange, let rb = sb.wavenumberRange else { return nil }
        var low = max(ra.lowerBound, rb.lowerBound)
        var high = min(ra.upperBound, rb.upperBound)
        if let limit {
            low = max(low, limit.lowerBound)
            high = min(high, limit.upperBound)
        }
        guard high > low, high - low >= minimumOverlap, points >= 2 else { return nil }

        var ws: [Double] = [], xs: [Double] = [], ys: [Double] = [], indices: [Int] = []
        ws.reserveCapacity(points)
        xs.reserveCapacity(points)
        ys.reserveCapacity(points)
        indices.reserveCapacity(points)
        for i in 0..<points {
            let wavenumber = low + (high - low) * Double(i) / Double(points - 1)
            guard let va = sa.value(atWavenumber: wavenumber), let vb = sb.value(atWavenumber: wavenumber) else { continue }
            ws.append(wavenumber)
            xs.append(va)
            ys.append(vb)
            indices.append(i)
        }
        guard xs.count >= 2 else { return nil }
        return (ws, xs, ys, indices, low...high)
    }

    /// Squared Pearson correlation, with negative correlation counted as 0. Nil
    /// when either series is flat.
    static func squaredCorrelation(_ xs: [Double], _ ys: [Double]) -> Double? {
        guard xs.count == ys.count, xs.count >= 2 else { return nil }
        let n = Double(xs.count)
        let meanA = xs.reduce(0, +) / n, meanB = ys.reduce(0, +) / n
        var sab = 0.0, saa = 0.0, sbb = 0.0
        for (va, vb) in zip(xs, ys) {
            sab += (va - meanA) * (vb - meanB)
            saa += (va - meanA) * (va - meanA)
            sbb += (vb - meanB) * (vb - meanB)
        }
        guard saa > 0, sbb > 0 else { return nil }
        let r = sab / (saa * sbb).squareRoot()
        return r > 0 ? min(r * r, 1) : 0
    }

    /// A spectrum ready to read in absorbance (or its own non-convertible y unit) at any wavenumber.
    struct Sampled {
        let x: [Double]
        let y: [Double]
        let unit: XUnit
        let yUnit: YUnit
        let order: SampleOrder

        init(_ spectrum: Spectrum) {
            x = spectrum.xValues
            // Mask non-positive %T samples as NaN instead of clamping to an artificial A = 6.0 cliff.
            if spectrum.yUnit == .transmittancePercent {
                y = spectrum.yValues.map { $0 > 0 ? 2 - log10($0) : .nan }
            } else {
                y = spectrum.yValues
            }
            unit = spectrum.xUnit
            yUnit = spectrum.yUnit
            order = SampleOrder.detect(spectrum.xValues)
            isRamanShift = spectrum.xUnit == .ramanShift
            // A Raman shift is in cm⁻¹ too, so two Raman spectra share one axis.
            wavenumberRange = isRamanShift ? spectrum.xRange : spectrum.wavenumberRange
        }

        /// The x range in cm⁻¹: wavenumbers, or the Raman shift itself for a Raman axis.
        let wavenumberRange: ClosedRange<Double>?
        /// Raman-shift axis; paired only with another Raman shift.
        let isRamanShift: Bool

        /// Whether this spectrum's `yUnit` cannot be converted to absorbance
        /// (arbitrary intensity, `%R` or Kubelka–Munk).
        var isArbitrary: Bool {
            !YAxisConversion.canConvert(from: yUnit, to: .absorbance)
        }

        /// Absorbance and `%T` are comparable (both convert to absorbance); every other
        /// y unit (`%R`, Kubelka–Munk, arbitrary) is comparable only with itself.
        func isYUnitCompatible(with other: Sampled) -> Bool {
            YAxisConversion.canConvert(from: yUnit, to: other.yUnit)
        }

        func value(atWavenumber wavenumber: Double) -> Double? {
            let target: Double = switch unit {
            case .wavenumber: wavenumber
            case .wavelengthNanometers: 1e7 / wavenumber
            case .wavelengthMicrometers: 1e4 / wavenumber
            case .electronVolts, .kiloElectronVolts, .terahertz:
                XAxisConversion.fromWavenumber(wavenumber, to: unit) ?? .nan
            // Raman shift is read as is (paired only with Raman); pixel has no range, so is never compared.
            case .ramanShift, .pixel: wavenumber
            }
            guard let sampled = SpectrumSampling.value(atX: target, x: x, y: y, order: order), sampled.isFinite else {
                return nil
            }
            return sampled
        }
    }
}
