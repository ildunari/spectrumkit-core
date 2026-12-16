import Foundation

/// Converts x values between the absolute spectral units: wavenumber, wavelength,
/// photon energy and frequency. Every pair goes through wavenumber:
///
/// - ν̃ [cm⁻¹] = 10⁷ / λ [nm] = 10⁴ / λ [µm] (reciprocal)
/// - E [eV] = hc · ν̃ = 1.239841984 × 10⁻⁴ eV·cm · ν̃ [cm⁻¹]; E [keV] = E [eV] / 1000
/// - ν [THz] = c · ν̃ = 0.0299792458 THz·cm · ν̃ [cm⁻¹]
///
/// (CODATA 2018: c is exact, and hc = 1.239841984… × 10⁻⁶ eV·m with h and e exact.)
///
/// Wavenumber and wavelength are reciprocal, so the conversion is not a rescale:
/// evenly spaced wavenumbers become unevenly spaced wavelengths, and the order of
/// the points reverses. Zero and negative values have no reciprocal, so they do not
/// convert between the two. Energy and frequency are proportional to wavenumber, so
/// conversions among wavenumber, eV, keV and THz are rescales that keep the order and
/// convert any value. Nanometres and micrometres differ only by a factor of 1000 and
/// convert for any value too.
///
/// Raman shift and pixel numbers are relative axes: they need a laser line or a
/// calibration to become an absolute position, so they convert to nothing here. The
/// Raman shift and pixel calibration processing steps make that change.
public enum XAxisConversion {
    /// Whether values in `from` have a value in `to` (for positive values at least).
    public static func canConvert(from: XUnit, to: XUnit) -> Bool {
        from == to || (from.isAbsoluteSpectral && to.isAbsoluteSpectral)
    }

    /// eV per cm⁻¹: hc = 1.239841984 × 10⁻⁴ eV·cm.
    public static let electronVoltsPerWavenumber = 1.239841984e-4
    /// THz per cm⁻¹: c = 0.0299792458 THz·cm (exact).
    public static let terahertzPerWavenumber = 0.0299792458

    /// `value` in `to`, or nil when it has no finite value there (zero or a negative
    /// value converted between wavelength and anything else but wavelength, or a unit
    /// pair that does not convert, such as Raman shift to wavelength).
    public static func convert(_ value: Double, from: XUnit, to: XUnit) -> Double? {
        guard value.isFinite else { return nil }
        guard from != to else { return value }
        guard canConvert(from: from, to: to) else { return nil }
        let converted: Double
        switch (from, to) {
        case (.wavelengthNanometers, .wavelengthMicrometers): converted = value / 1000
        case (.wavelengthMicrometers, .wavelengthNanometers): converted = value * 1000
        case (.electronVolts, .kiloElectronVolts): converted = value / 1000
        case (.kiloElectronVolts, .electronVolts): converted = value * 1000
        default:
            guard let wavenumber = wavenumber(value, from: from),
                  let result = fromWavenumber(wavenumber, to: to) else { return nil }
            converted = result
        }
        return converted.isFinite ? converted : nil
    }

    /// `value` in cm⁻¹; nil for a relative unit, or for zero or below on a wavelength axis.
    static func wavenumber(_ value: Double, from unit: XUnit) -> Double? {
        switch unit {
        case .wavenumber: value
        case .wavelengthNanometers: value > 0 ? 1e7 / value : nil
        case .wavelengthMicrometers: value > 0 ? 1e4 / value : nil
        case .electronVolts: value / electronVoltsPerWavenumber
        case .kiloElectronVolts: value * 1000 / electronVoltsPerWavenumber
        case .terahertz: value / terahertzPerWavenumber
        case .ramanShift, .pixel: nil
        }
    }

    /// A wavenumber in cm⁻¹ expressed in `unit`; nil for a relative unit, or for zero
    /// or below converted to a wavelength.
    static func fromWavenumber(_ wavenumber: Double, to unit: XUnit) -> Double? {
        switch unit {
        case .wavenumber: wavenumber
        case .wavelengthNanometers: wavenumber > 0 ? 1e7 / wavenumber : nil
        case .wavelengthMicrometers: wavenumber > 0 ? 1e4 / wavenumber : nil
        case .electronVolts: wavenumber * electronVoltsPerWavenumber
        case .kiloElectronVolts: wavenumber * electronVoltsPerWavenumber / 1000
        case .terahertz: wavenumber * terahertzPerWavenumber
        case .ramanShift, .pixel: nil
        }
    }

    /// Every value in `to`, in the same order, or nil when any one does not convert.
    public static func convert(_ values: [Double], from: XUnit, to: XUnit) -> [Double]? {
        guard from != to else { return values.allSatisfy(\.isFinite) ? values : nil }
        var result: [Double] = []
        result.reserveCapacity(values.count)
        for value in values {
            guard let converted = convert(value, from: from, to: to) else { return nil }
            result.append(converted)
        }
        return result
    }

    /// The same span of the spectrum in `to`, low to high. A reciprocal conversion
    /// swaps the ends; a proportional one (wavenumber, energy, frequency) keeps them. A range reaching zero or below covers every wavelength (or
    /// wavenumber) above its positive end, so that side becomes
    /// `Double.greatestFiniteMagnitude`; nil when the whole range is at or below zero.
    public static func convert(_ range: ClosedRange<Double>, from: XUnit, to: XUnit) -> ClosedRange<Double>? {
        guard range.lowerBound.isFinite, range.upperBound.isFinite else { return nil }
        guard from != to else { return range }
        guard canConvert(from: from, to: to) else { return nil }
        let low = convert(range.lowerBound, from: from, to: to)
        let high = convert(range.upperBound, from: from, to: to)
        switch (low, high) {
        case let (low?, high?):
            return min(low, high)...max(low, high)
        case let (nil, high?):
            let isReciprocal = from.isWavelength != to.isWavelength
            guard isReciprocal, range.lowerBound <= 0, range.upperBound > 0 else { return nil }
            return high...Double.greatestFiniteMagnitude
        default:
            return nil
        }
    }
}

extension XUnit {
    /// Wavenumber, wavelength, photon energy or frequency: a position of the light
    /// itself, convertible between these units without anything else to know.
    var isAbsoluteSpectral: Bool {
        switch self {
        case .wavenumber, .wavelengthNanometers, .wavelengthMicrometers,
             .electronVolts, .kiloElectronVolts, .terahertz: true
        case .ramanShift, .pixel: false
        }
    }

    var isWavelength: Bool {
        self == .wavelengthNanometers || self == .wavelengthMicrometers
    }
}

extension Spectrum {
    /// This spectrum with its x values in `unit` (same id, name, y values and point
    /// order), or nil when an x value does not convert. Returns `self` when the unit
    /// already matches.
    public func convertingX(to unit: XUnit) -> Spectrum? {
        guard unit != xUnit else { return self }
        guard let x = XAxisConversion.convert(xValues, from: xUnit, to: unit) else { return nil }
        return try? Spectrum(id: id, name: name, xValues: x, yValues: yValues, xUnit: unit, yUnit: yUnit)
    }
}
