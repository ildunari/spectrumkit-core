import ArgumentParser
import Foundation
import SpectrumCore

/// Turns SpectrumCore's errors into sentences for the terminal. Errors that already
/// describe themselves (`LocalizedError`, `CustomStringConvertible`) keep their text.
enum ErrorMessages {
    static func describe(_ error: any Error) -> String {
        switch error {
        case let error as CLIError:
            return error.message
        case let error as ProcessingError:
            return processing(error)
        case let error as PeakFitError:
            return fitting(error)
        case let error as AnalysisError:
            switch error {
            case let .rangeOutsideData(requested, available):
                return "The range \(Format.range(requested)) does not overlap the spectrum (\(Format.range(available)))."
            case .incompleteCoverage:
                return "Declared measured windows do not cover the range. Use --measured-only to explicitly integrate only acquired regions."
            case .invalidCoverage:
                return "Coverage windows must have finite endpoints and positive width."
            case .emptyRange:
                return "The range has zero width inside the spectrum."
            }
        case let error as SpectrumError:
            return spectrum(error)
        case let error as PerkinElmerSPError:
            return "The PerkinElmer .sp file could not be read (\(error))."
        case let error as GalacticSPCError:
            return galacticSPC(error)
        case let error as BrukerOPUSError:
            return brukerOPUS(error)
        case let error as ThermoOMNICError:
            return thermoOMNIC(error)
        case let error as JCAMPDXError:
            return jcampDX(error)
        case let error as LocalizedError where error.errorDescription != nil:
            return error.errorDescription!
        case let error as CustomStringConvertible:
            return error.description
        default:
            return String(describing: error)
        }
    }

    static func processing(_ error: ProcessingError) -> String {
        switch error {
        case let .invalidParameter(detail): "Invalid setting: \(detail)."
        case let .tooFewPoints(needed, available): "The step needs at least \(needed) points; the spectrum has \(available)."
        case .xNotMonotonic: "The x values must run strictly up or strictly down."
        case .nonUniformSpacing: "This step needs evenly spaced x values. Add `process resample` before it to put them on an even grid."
        case let .outsideRange(x): "x = \(Format.number(x)) is outside the spectrum."
        case .emptyRange: "No points fall inside the range."
        case .noOverlap: "The spectra have no x range in common."
        case let .incompatibleUnits(detail): "The units do not match: \(detail)."
        case let .divisionByZero(x): "Division by zero at x = \(Format.number(x))."
        case let .nonPositiveTransmittance(x): "%T is zero or negative at x = \(Format.number(x)), so it has no absorbance."
        case let .nonPositiveReference(x): "The reference minus the dark is zero or negative at x = \(Format.number(x)), so the sample cannot be measured against it."
        case let .nonPositiveReflectance(x): "Reflectance is zero or negative at x = \(Format.number(x)), so it has no Kubelka–Munk or log value."
        case let .missingOperand(id): "The arithmetic step refers to spectrum \(id.uuidString), which was not supplied."
        case .gridMismatch: "The spectra do not share the same x values; use --grid interpolate."
        case let .unsupported(name): "SpectrumCore does not implement the \(name) step yet."
        case .cancelled: "The step was cancelled."
        case let .invalidResult(error): "The result is not a valid spectrum: \(spectrum(error))"
        }
    }

    static func fitting(_ error: PeakFitError) -> String {
        switch error {
        case .noComponents: "The fit needs at least one component (--component, --components or --auto)."
        case let .tooFewPoints(available, needed): "The fit range holds \(available) points; this fit needs at least \(needed)."
        case let .missingValue(_, parameter): "A component has no starting \(parameter.rawValue)."
        case let .invalidValue(_, parameter): "A component's \(parameter.rawValue) value or bounds are not valid numbers."
        case let .invalidTie(_, parameter): "A \(parameter.rawValue) tie points at a missing component, at itself or at a tied parameter."
        case let .infeasibleTie(_, parameter): "No source value keeps the tied \(parameter.rawValue) valid (width above zero, Lorentz fraction 0 to 1, within its bounds)."
        case .solver(.baselineRequiredForMinima):
            "Fitting downward bands (such as %T or %R) requires --baseline constant or --baseline linear (or convert %T to absorbance first)."
        case let .solver(error):
            "The least-squares solver failed: \(error)."
        }
    }

    // The three below use the app's wording (ImportReader.swift).

    static func galacticSPC(_ error: GalacticSPCError) -> String {
        switch error {
        case .notSPC: "This is not a Galactic SPC file."
        case let .unsupportedVersion(version):
            "This SPC file uses the big-endian layout (version 0x\(String(version, radix: 16, uppercase: true))), which SpectrumKit does not read."
        case let .truncated(offset): "The .spc file ends early (at byte \(offset)); it may be damaged."
        case .noData: "The .spc file holds no spectrum."
        case .invalidPointCount: "The .spc file's point count is not a whole number of points; it may be damaged."
        case let .unsupportedXUnit(unit): "The .spc file's x axis is in “\(unit)”, which SpectrumKit does not support yet."
        case let .invalidSpectrum(error): "The .spc file's values are not a valid spectrum: \(spectrum(error))"
        }
    }

    static func brukerOPUS(_ error: BrukerOPUSError) -> String {
        switch error {
        case .notOPUS: "This is not a Bruker OPUS file."
        case let .truncated(offset): "The OPUS file ends early (at byte \(offset)); it may be damaged."
        case .noSpectrum: "The OPUS file holds no spectrum SpectrumKit can read (only interferograms or phase data)."
        case let .unsupportedXUnit(unit): "The OPUS file's x axis is in “\(unit)”, which SpectrumKit does not support yet."
        case let .invalidSpectrum(error): "The OPUS file's values are not a valid spectrum: \(spectrum(error))"
        }
    }

    static func thermoOMNIC(_ error: ThermoOMNICError) -> String {
        switch error {
        case .notOMNIC: "This is not a Thermo OMNIC file."
        case let .truncated(offset): "The OMNIC file ends early (at byte \(offset)); it may be damaged."
        case .noSpectrum: "The OMNIC file holds no spectrum."
        case let .pointCountMismatch(declared, blockBytes):
            "The OMNIC file says it has \(declared) points but its intensity block holds \(blockBytes) bytes; it may be damaged."
        case let .unsupportedXUnit(unit): "The OMNIC file's x axis is in “\(unit)”, which SpectrumKit does not support yet."
        case let .invalidSpectrum(error): "The OMNIC file's values are not a valid spectrum: \(spectrum(error))"
        }
    }

    /// Same wording as the app's import messages.
    static func jcampDX(_ error: JCAMPDXError) -> String {
        switch error {
        case .notJCAMPDX: "This is not a JCAMP-DX file."
        case .missingData: "The JCAMP-DX file holds no spectrum table (##XYDATA, ##XYPOINTS, ##PEAK TABLE or infrared ##NTUPLES)."
        case let .unsupportedDataForm(form): "The JCAMP-DX table form “\(form)” is not one SpectrumKit reads."
        case let .unsupportedFeature(feature):
            "The JCAMP-DX file uses \(feature), which SpectrumKit does not read (non-infrared NTUPLES holds NMR or mass-spectrum data, RADATA an interferogram)."
        case let .unsupportedXUnit(unit): "The JCAMP-DX file's x axis is in “\(unit)”, which SpectrumKit does not support yet."
        case .missingHeader("END"): "The JCAMP-DX file ends before its closing ##END=, so it may be cut short."
        case let .missingHeader(label): "The JCAMP-DX file is missing its ##\(label) value, so the x axis cannot be built."
        case let .invalidData(line): "Line \(line) of the JCAMP-DX file is not valid data; the file may be damaged."
        case let .checkValueMismatch(line):
            "Line \(line) of the JCAMP-DX file does not continue from the line before; the file may be damaged."
        case let .missingValue(line): "Line \(line) of the JCAMP-DX file has a missing value (?)."
        case let .pointCountMismatch(declared, decoded):
            "The JCAMP-DX file says it has \(declared) points but its table holds \(decoded)."
        case let .tooManyPoints(limit):
            "The JCAMP-DX table expands to more than \(limit) points, more than the file declares; it may be damaged."
        case let .invalidHeader(label): "The JCAMP-DX file's ##\(label) value is not a number SpectrumKit can read."
        case let .xCheckMismatch(line):
            "Line \(line) of the JCAMP-DX file starts at the wrong x value, so a line may be missing; the file may be damaged."
        case let .blockCountMismatch(declared, found):
            "The JCAMP-DX file says it holds \(declared) blocks but only \(found) follow; it may be cut short."
        case let .invalidSpectrum(error): "The JCAMP-DX file's values are not a valid spectrum: \(spectrum(error))"
        }
    }

    static func spectrum(_ error: SpectrumError) -> String {
        switch error {
        case .empty: "The spectrum has no points."
        case let .mismatchedLengths(x, y): "The spectrum has \(x) x values but \(y) y values."
        case let .nonFiniteValues(axis): "The spectrum's \(axis) values include NaN or infinity."
        }
    }
}

extension ContextCommand {
    /// Runs `body` and rewrites any SpectrumCore error as a `CLIError` with a readable
    /// message. Argument-parser errors (validation, exit codes) pass through.
    func reportingErrors<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as ValidationError {
            throw error
        } catch let error as ExitCode {
            throw error
        } catch let error as CleanExit {
            throw error
        } catch {
            throw CLIError(ErrorMessages.describe(error))
        }
    }
}
