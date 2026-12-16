/// Units for the horizontal axis.
public enum XUnit: String, Sendable, Hashable, CaseIterable, Codable {
    /// Wavenumber in cm⁻¹, the usual FTIR axis.
    case wavenumber
    /// Wavelength in nanometres.
    case wavelengthNanometers
    /// Wavelength in micrometres.
    case wavelengthMicrometers
    /// Raman shift in cm⁻¹: the laser line's wavenumber minus the scattered light's,
    /// so it is relative to the laser and does not convert to an absolute wavelength
    /// without one (`RamanShiftParameters`).
    case ramanShift
    /// Detector pixel or channel number, before calibration (`PixelCalibrationParameters`).
    case pixel
    /// Photon energy in electronvolts: E = hc·ν̃ (`XAxisConversion`), drawn low to high.
    case electronVolts
    /// Photon energy in kiloelectronvolts (X-ray fluorescence, EDS).
    case kiloElectronVolts
    /// Frequency in terahertz: ν = c·ν̃ (`XAxisConversion`), drawn low to high.
    case terahertz

    public var symbol: String {
        switch self {
        case .wavenumber: "cm⁻¹"
        case .wavelengthNanometers: "nm"
        case .wavelengthMicrometers: "µm"
        case .ramanShift: "cm⁻¹"
        case .pixel: "px"
        case .electronVolts: "eV"
        case .kiloElectronVolts: "keV"
        case .terahertz: "THz"
        }
    }

    /// What the axis measures: "Wavenumber", "Wavelength", "Raman shift", "Pixel",
    /// "Energy" or "Frequency".
    public var quantity: String {
        switch self {
        case .wavenumber: "Wavenumber"
        case .wavelengthNanometers, .wavelengthMicrometers: "Wavelength"
        case .ramanShift: "Raman shift"
        case .pixel: "Pixel"
        case .electronVolts, .kiloElectronVolts: "Energy"
        case .terahertz: "Frequency"
        }
    }

    /// Decimal places that show a band position on this axis to about the precision
    /// spectra are recorded at: whole cm⁻¹, nm and pixels, hundredths of a µm or THz,
    /// thousandths of an eV or keV. Readouts that follow the pointer add one more.
    public var positionFractionDigits: Int {
        switch self {
        case .wavenumber, .ramanShift, .wavelengthNanometers, .pixel: 0
        case .wavelengthMicrometers, .terahertz: 2
        case .electronVolts, .kiloElectronVolts: 3
        }
    }

    /// Photon energy or frequency (eV, keV, THz): proportional to wavenumber, so a
    /// spacing in cm⁻¹ converts to a fixed spacing here.
    public var isEnergyOrFrequency: Bool {
        switch self {
        case .electronVolts, .kiloElectronVolts, .terahertz: true
        case .wavenumber, .wavelengthNanometers, .wavelengthMicrometers, .ramanShift, .pixel: false
        }
    }

    /// The unit a peak-picking minimum distance setting is read in on this axis: the
    /// axis's own unit, except cm⁻¹ on eV and THz axes (band spacings there are
    /// thousandths of an eV) and eV on keV axes (X-ray lines sit tens of eV apart).
    public var peakDistanceSettingUnit: XUnit {
        switch self {
        case .electronVolts, .terahertz: .wavenumber
        case .kiloElectronVolts: .electronVolts
        case .wavenumber, .wavelengthNanometers, .wavelengthMicrometers, .ramanShift, .pixel: self
        }
    }

    /// A peak-picking minimum distance `setting`, read in ``peakDistanceSettingUnit``,
    /// in this unit: 8 → 0.00099 eV, 0.24 THz or 0.008 keV; unchanged elsewhere. The
    /// Analyze tab and batch recipes both use it, so they thin peaks alike.
    public func peakDistance(fromSetting setting: Double) -> Double {
        let from = peakDistanceSettingUnit
        guard from != self else { return setting }
        return XAxisConversion.convert(setting, from: from, to: self) ?? setting
    }

    /// Spectra on a wavenumber axis are conventionally drawn high to low, left to right.
    /// Raman shift, energy and frequency are drawn low to high, like wavelength.
    public var isConventionallyReversed: Bool { self == .wavenumber }
}

/// Units for the vertical axis.
public enum YUnit: String, Sendable, Hashable, CaseIterable, Codable {
    case absorbance
    /// Percent transmittance, 0 to 100.
    case transmittancePercent
    /// Unitless reflectance or arbitrary intensity.
    case arbitrary
    /// Percent reflectance, 0 to 100, from a sample measured against a reflectance
    /// standard (`ReferenceCorrectionParameters`).
    case reflectancePercent
    /// Kubelka–Munk function F(R) = (1 − R)² / 2R of diffuse reflectance R as a fraction.
    case kubelkaMunk

    public var label: String {
        switch self {
        case .absorbance: "Absorbance"
        case .transmittancePercent: "Transmittance (%)"
        case .arbitrary: "Intensity (a.u.)"
        case .reflectancePercent: "Reflectance (%)"
        case .kubelkaMunk: "Kubelka–Munk F(R)"
        }
    }
}
