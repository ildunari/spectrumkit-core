import Foundation

extension Spectrum {
    /// This spectrum's raw intensity S measured against `reference` R, with an
    /// optional `dark` D subtracted from both (`ReferenceCorrectionParameters`).
    ///
    /// With ratio = (S − D)/(R − D):
    /// - transmittance: %T = 100 · ratio
    /// - absorbance: A = −log₁₀(ratio) (log(1/R) against a reflectance standard)
    /// - reflectance: %R = 100 · ratio
    /// - Kubelka–Munk: F(R) = (1 − R)²/(2R) with R = ratio as a fraction (Kubelka and
    ///   Munk, Z. Tech. Phys. 12, 593 (1931); Kortüm, *Reflectance Spectroscopy*,
    ///   Springer 1969, ch. 4).
    ///
    /// Grid: as in ``combined(with:_:)``, the reference and dark are interpolated onto
    /// this spectrum's x values and points outside their range are dropped, or with
    /// `.requireShared` their x values must match exactly. All three spectra need the
    /// same x and y units. R − D at or below zero throws
    /// ``ProcessingError/nonPositiveReference(x:)``; a ratio at or below zero has no
    /// absorbance or Kubelka–Munk value and throws too.
    public func referenceCorrected(
        _ parameters: ReferenceCorrectionParameters,
        reference: Spectrum,
        dark: Spectrum? = nil
    ) throws(ProcessingError) -> Spectrum {
        if !parameters.replaysVersion1, yUnit == .absorbance || yUnit == .kubelkaMunk {
            throw .incompatibleUnits(
                "reference correction needs linear intensity or percent spectra, not \(yUnit.label.lowercased()); re-import the raw intensity files with --y-unit arbitrary (or change the y unit in Import options)")
        }
        let inputs = [(reference, "reference")] + (dark.map { [($0, "dark")] } ?? [])
        for (other, role) in inputs {
            guard other.xUnit == xUnit else {
                throw .incompatibleUnits("the \(role)'s x unit is \(other.xUnit.rawValue), the sample's \(xUnit.rawValue)")
            }
            guard other.yUnit == yUnit else {
                throw .incompatibleUnits("the \(role)'s y unit is \(other.yUnit.rawValue), the sample's \(yUnit.rawValue)")
            }
            if parameters.grid == .requireShared, other.xValues != xValues { throw .gridMismatch }
        }

        let (x, s, r, d) = try alignedReferenceSamples(reference: reference, dark: dark)

        var y = [Double]()
        y.reserveCapacity(x.count)
        for i in x.indices {
            let denominator = r[i] - d[i]
            guard denominator > 0 else { throw .nonPositiveReference(x: x[i]) }
            let ratio = (s[i] - d[i]) / denominator
            switch parameters.output {
            case .transmittance, .reflectance:
                y.append(100 * ratio)
            case .absorbance:
                guard ratio > 0 else { throw .nonPositiveTransmittance(x: x[i]) }
                y.append(-log10(ratio))
            case .kubelkaMunk:
                guard ratio > 0 else { throw .nonPositiveReflectance(x: x[i]) }
                // Clamp R > 1 to 1 so reflectance above the reference standard yields F(1) = 0
                // instead of rising back up as a false positive peak.
                let clamped = min(ratio, 1.0)
                y.append((1 - clamped) * (1 - clamped) / (2 * clamped))
            }
        }
        return try derived(xValues: x, yValues: y, yUnit: parameters.output.yUnit)
    }

    /// Advice when Kubelka–Munk reference correction sees reflectance ratios above 1
    /// (clamped to 1 so F(R) stays 0 instead of emitting false positive peaks).
    func kubelkaMunkReflectanceWarning(
        _ parameters: ReferenceCorrectionParameters,
        reference: Spectrum,
        dark: Spectrum? = nil
    ) -> String? {
        guard parameters.output == .kubelkaMunk,
              parameters.replaysVersion1 || (yUnit != .absorbance && yUnit != .kubelkaMunk),
              reference.xUnit == xUnit, reference.yUnit == yUnit else { return nil }
        if let dark, dark.xUnit != xUnit || dark.yUnit != yUnit { return nil }
        guard let (x, s, r, d) = try? alignedReferenceSamples(reference: reference, dark: dark) else { return nil }
        var count = 0
        var maxRatio = 1.0
        for i in x.indices {
            let denominator = r[i] - d[i]
            guard denominator > 0 else { continue }
            let ratio = (s[i] - d[i]) / denominator
            if ratio > 1 {
                count += 1
                maxRatio = max(maxRatio, ratio)
            }
        }
        guard count > 0 else { return nil }
        return String(
            format: "Reflectance exceeded 100%% at %d point(s) (up to %.4g%%); Kubelka–Munk clamped R > 1 to 1 (F(R) = 0) to avoid false peaks.",
            count, maxRatio * 100
        )
    }

    private func alignedReferenceSamples(
        reference: Spectrum,
        dark: Spectrum?
    ) throws(ProcessingError) -> (x: [Double], s: [Double], r: [Double], d: [Double]) {
        var (x, s, r) = try pairedValues(with: reference)
        var d = [Double](repeating: 0, count: x.count)
        if let dark {
            if dark.xValues == x {
                d = dark.yValues
            } else {
                let interpolator = try LinearInterpolator(dark)
                var keptX = [Double](), keptS = [Double](), keptR = [Double](), keptD = [Double]()
                for i in x.indices {
                    guard let value = interpolator.value(at: x[i]) else { continue }
                    keptX.append(x[i])
                    keptS.append(s[i])
                    keptR.append(r[i])
                    keptD.append(value)
                }
                guard !keptX.isEmpty else { throw .noOverlap }
                (x, s, r, d) = (keptX, keptS, keptR, keptD)
            }
        }
        return (x, s, r, d)
    }
}
