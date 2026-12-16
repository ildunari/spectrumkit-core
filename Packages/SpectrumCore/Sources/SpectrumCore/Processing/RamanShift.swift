import Foundation

extension Spectrum {
    /// Converts a wavelength axis to Raman shift for a laser line, or a Raman shift
    /// axis back to wavelength in nm (`RamanShiftParameters`).
    ///
    /// Δν̃ [cm⁻¹] = 10⁷/λ_laser − 10⁷/λ, with λ in nm; the inverse is
    /// λ = 10⁷ / (10⁷/λ_laser − Δν̃). Micrometre input is read as nm × 1000 first.
    ///
    /// The Jacobian option keeps band areas: a spectrum recorded as counts per nm
    /// has I(Δν̃) = I(λ) · |dλ/dΔν̃| = I(λ) · λ²/10⁷ counts per cm⁻¹, and the inverse
    /// multiplies by 10⁷/λ². Mooney and Kambhampati, "Get the Basics Right: Jacobian
    /// Conversion of Wavelength and Energy Scales for Quantitative Analysis of
    /// Emission Spectra", J. Phys. Chem. Lett. 4, 3316–3318 (2013),
    /// doi:10.1021/jz401508t. The same relation is in standard spectroscopy texts
    /// on changing between wavelength and wavenumber. Micrometre input is taken as
    /// counts per µm, so its factor is λ[µm]²/10⁴ (a thousandth of the nm factor).
    /// Only intensity (`YUnit.arbitrary`) takes the Jacobian; other y units throw.
    ///
    /// Points keep their storage order, as `convertingX(to:)` does: a wavelength
    /// axis stored low to high gives Stokes shifts low to high. Points below
    /// `minimumShift` are dropped. A wavelength of zero or below, or a shift beyond
    /// the laser's own wavenumber, has no counterpart and throws.
    public func ramanShifted(_ parameters: RamanShiftParameters) throws(ProcessingError) -> Spectrum {
        let laser = parameters.laserWavelength
        guard laser.isFinite, laser > 0 else {
            throw .invalidParameter("the laser wavelength must be a positive number of nm")
        }
        // The Jacobian rescales an intensity density; absorbance, %T, %R and
        // Kubelka–Munk are not densities and would keep a unit their values no longer have.
        if parameters.appliesJacobian, yUnit != .arbitrary {
            throw .incompatibleUnits("the Jacobian applies to intensity (counts), not \(yUnit.label.lowercased())")
        }
        if let cutoff = parameters.minimumShift, !cutoff.isFinite {
            throw .invalidParameter("the low-shift cutoff must be a finite number")
        }
        let laserWavenumber = 1e7 / laser
        let signFactor = parameters.sign == .stokesPositive ? 1.0 : -1.0

        switch parameters.direction {
        case .toShift:
            let unitScale: Double
            // Counts per µm need a thousandth of the per-nm Jacobian.
            let densityScale = xUnit == .wavelengthMicrometers ? 1e-3 : 1
            switch xUnit {
            case .wavelengthNanometers: unitScale = 1
            case .wavelengthMicrometers: unitScale = 1000
            default:
                throw .incompatibleUnits("Raman shift needs a wavelength axis (nm or µm), not \(xUnit.quantity.lowercased())")
            }
            var x = [Double](), y = [Double]()
            x.reserveCapacity(pointCount)
            y.reserveCapacity(pointCount)
            for (inputX, intensity) in zip(xValues, yValues) {
                let lambda = inputX * unitScale
                guard lambda > 0 else { throw .outsideRange(x: inputX) }
                let shift = signFactor * (laserWavenumber - 1e7 / lambda)
                if let cutoff = parameters.minimumShift, shift < cutoff { continue }
                x.append(shift)
                y.append(parameters.appliesJacobian ? intensity * lambda * lambda / 1e7 * densityScale : intensity)
            }
            guard !x.isEmpty else { throw .emptyRange }
            return try derived(xValues: x, yValues: y, xUnit: .ramanShift)

        case .toWavelength:
            guard xUnit == .ramanShift else {
                throw .incompatibleUnits("converting to wavelength needs a Raman shift axis, not \(xUnit.quantity.lowercased())")
            }
            var x = [Double](), y = [Double]()
            x.reserveCapacity(pointCount)
            y.reserveCapacity(pointCount)
            for (shift, intensity) in zip(xValues, yValues) {
                let absolute = laserWavenumber - signFactor * shift
                guard absolute > 0 else { throw .outsideRange(x: shift) }
                let lambda = 1e7 / absolute
                x.append(lambda)
                y.append(parameters.appliesJacobian ? intensity * 1e7 / (lambda * lambda) : intensity)
            }
            return try derived(xValues: x, yValues: y, xUnit: .wavelengthNanometers)
        }
    }
}
