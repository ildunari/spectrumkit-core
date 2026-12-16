import Foundation

// Sentences for the Renishaw, Princeton and Andor readers' errors. They live here,
// next to the readers, so the app's import alert and the command line say the same
// thing without each keeping a copy (as `CSVImportError` does).

extension RenishawWDFError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notWDF: "This is not a Renishaw WiRE .wdf file."
        case let .truncated(offset): "The .wdf file ends early (at byte \(offset)); it may be damaged."
        case .noSpectrum: "The .wdf file holds no complete spectrum."
        case let .pointCountMismatch(points, xValues):
            "The .wdf file says each spectrum has \(points) points but its x list has \(xValues); it may be damaged."
        case let .unsupportedXUnit(unit): "The .wdf file's x axis is in “\(unit)”, which SpectrumKit does not support yet."
        case let .invalidSpectrum(error): "The .wdf file's values are not a valid spectrum (\(spectrumErrorText(error)))."
        }
    }
}

extension PrincetonSPEError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notSPE: "This is not a Princeton Instruments .spe file."
        case let .truncated(offset): "The .spe file ends early (at byte \(offset)); it may be damaged."
        case let .unsupportedDataType(code): "The .spe file stores its pixels as type \(code), which SpectrumKit does not read."
        case .noData: "The .spe file holds no frame."
        case .uncalibrated:
            "The .spe file has no wavelength calibration, so its x axis is only pixel numbers; this reader requires a calibrated axis. Calibrate it in LightField or WinSpec and save it again."
        case .invalidFooter: "The .spe file's XML footer does not describe its data; it may be damaged."
        case let .invalidWavelengths(entry):
            "The .spe file's wavelength list has \(entry.isEmpty ? "an empty entry" : "a non-numeric entry, \(DelimitedNumbers.quoted(entry)),"), so its wavelengths cannot be matched to pixels; it may be damaged."
        case let .unsupportedCalibrationUnit(code):
            "The .spe file's calibration is in unit code \(code), which SpectrumKit does not read yet (it reads nm and relative cm⁻¹)."
        case let .unsupportedOrientation(orientations):
            "The .spe file's wavelength calibration is rotated relative to its sensor (\(orientations)), which SpectrumKit does not read yet."
        case .unsupportedRegions:
            "The .spe file has regions of interest over different sensor columns, which SpectrumKit does not read yet."
        case let .invalidSpectrum(error): "The .spe file's values are not a valid spectrum (\(spectrumErrorText(error)))."
        }
    }
}

extension AndorSIFError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notSIF: "This is not an Andor .sif file."
        case let .truncated(offset): "The .sif file ends early (at byte \(offset)); it may be damaged."
        case .unrecognizedLayout:
            "The .sif file's image description could not be found; it may be from a Solis version SpectrumKit has not seen."
        case .uncalibrated:
            "The .sif file has no wavelength calibration, so its x axis is only pixel numbers; this reader requires a calibrated axis. Calibrate it in Solis and save it again."
        case let .invalidCalibration(line):
            "The .sif file's calibration \(DelimitedNumbers.quoted(line)) has an empty or non-numeric coefficient; it may be damaged."
        case let .unsupportedXUnit(unit): "The .sif file's x axis is in “\(unit)”, which SpectrumKit does not support yet."
        case let .invalidSpectrum(error): "The .sif file's values are not a valid spectrum (\(spectrumErrorText(error)))."
        }
    }
}

private func spectrumErrorText(_ error: SpectrumError) -> String {
    switch error {
    case .empty: "no points"
    case let .mismatchedLengths(x, y): "\(x) x values but \(y) y values"
    case let .nonFiniteValues(axis): "a \(axis == .x ? "x" : "y") value is not a finite number"
    }
}
