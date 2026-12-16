import Foundation

extension ReplicateDesign {
    /// One band endpoint measured on every sheet row's spectrum, with the same
    /// area and height rules as quantification (``Spectrum/measure(_:)``).
    ///
    /// `spectra` maps row indices to their spectra; rows without one are
    /// ``DesignObservation/missingSpectrum``. A band that reaches past a spectrum's
    /// data is a failed measurement rather than a partial area, so a shorter scan
    /// cannot pull its unit's mean down. All spectra must share x and y units.
    public static func observations(
        of band: QuantBand, sheet: SampleSheet, spectra: [Int: Spectrum]
    ) throws(ReplicateDesignError) -> [DesignObservation] {
        let measured = spectra.sorted { $0.key < $1.key }.map(\.value)
        if let first = measured.first, let other = measured.first(where: { $0.xUnit != first.xUnit || $0.yUnit != first.yUnit }) {
            throw .mixedUnits(first: first.name, other: other.name)
        }
        return sheet.rows.indices.map { index in
            guard let spectrum = spectra[index] else { return .missingSpectrum }
            return observe(spectrum, band: band)
        }
    }

    /// The band's value on one spectrum, or why it has none.
    public static func observe(_ spectrum: Spectrum, band: QuantBand) -> DesignObservation {
        do {
            let measured = try spectrum.measure(band)
            if measured.clipped {
                return .failed("The band \(band.range.lowerBound)–\(band.range.upperBound) reaches past the spectrum's data (\(spectrum.xRange.lowerBound)–\(spectrum.xRange.upperBound)).")
            }
            guard measured.value.isFinite else { return .failed("The band's \(band.kind.rawValue) is not a finite number.") }
            return .value(measured.value)
        } catch {
            return .failed("The band \(band.range.lowerBound)–\(band.range.upperBound) is outside the spectrum's data (\(spectrum.xRange.lowerBound)–\(spectrum.xRange.upperBound)).")
        }
    }
}
