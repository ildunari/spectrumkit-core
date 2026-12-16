import ArgumentParser
import Foundation
import SpectrumCore

// Raman shift, pixel calibration and reference intensity correction steps.

struct RamanShiftCommand: StepCommand {
    static let kind = ProcessingKind.ramanShift
    static let configuration = CommandConfiguration(
        commandName: "raman-shift",
        abstract: "Convert a wavelength axis (nm or µm) to Raman shift for a laser line, or back with --to-wavelength.",
        discussion: """
        Raman shift = 10^7/laser − 10^7/λ in cm⁻¹, both wavelengths in nm, so Stokes \
        lines are positive. --anti-stokes flips the sign for spectra recorded on the \
        blue side of the laser. --min-shift drops points below a shift, such as the \
        Rayleigh line. --jacobian rescales intensities so band areas are kept (counts \
        per nm × λ²/10^7 = counts per cm⁻¹, and the inverse with --to-wavelength).
        """
    )

    @Option(help: "Laser (excitation) wavelength in nm, such as 532 or 785.")
    var laser: Double

    @Flag(name: .customLong("to-wavelength"), help: "Convert a Raman shift axis back to wavelength in nm.")
    var toWavelength = false

    @Flag(name: .customLong("anti-stokes"), help: "Count anti-Stokes shifts (blue of the laser) as positive.")
    var antiStokes = false

    @Option(name: .customLong("min-shift"), help: "Drop points below this Raman shift in cm⁻¹ (for example 100, to leave out the Rayleigh line). Default: keep the full range.")
    var minimumShift: Double?

    @Flag(help: "Rescale intensities by the Jacobian of the axis change so band areas are kept.")
    var jacobian = false

    @OptionGroup var target: StepTargetOptions

    func validate() throws {
        guard laser.isFinite, laser > 0 else { throw ValidationError("--laser must be a positive wavelength in nm.") }
        if toWavelength, minimumShift != nil { throw ValidationError("--min-shift applies when converting to Raman shift, not with --to-wavelength.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .ramanShift(RamanShiftParameters(
            laserWavelength: laser,
            direction: toWavelength ? .toWavelength : .toShift,
            sign: antiStokes ? .antiStokesPositive : .stokesPositive,
            minimumShift: minimumShift,
            appliesJacobian: jacobian
        ))
    }
}

/// A known (pixel, position) pair for `--pair`, written `pixel:position`.
struct CalibrationPairArgument: ExpressibleByArgument, Hashable, Sendable {
    var pixel: Double
    var position: Double

    init?(argument: String) {
        let parts = argument.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let pixel = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let position = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              pixel.isFinite, position.isFinite else { return nil }
        self.pixel = pixel
        self.position = position
    }
}

struct PixelCalibrationCommand: StepCommand {
    static let kind = ProcessingKind.pixelCalibration
    static let configuration = CommandConfiguration(
        commandName: "pixel-calibration",
        abstract: "Replace x with a calibration polynomial of the pixel number, given or fitted to known (pixel, position) pairs.",
        discussion: """
        x = c0 + c1·p + c2·p² + c3·p³ + c4·p⁴. Give the coefficients with \
        --coefficients c0,c1,… (use = when the first is negative: \
        --coefficients=-3.5,0.25), or give two or more --pair PIXEL:POSITION (lamp lines \
        or standard bands) and --order, and the coefficients are fitted by least \
        squares; the fit and its residuals are printed on standard error. p is each \
        point's index from --first-pixel, or with --from x the spectrum's own x values.
        """
    )

    enum Source: String, ExpressibleByArgument, CaseIterable {
        case index, x
    }

    @Option(help: "Coefficients c0,c1,… in increasing power (2 to 5 numbers).")
    var coefficients: String?

    @Option(name: .customLong("pair"), help: "A known pixel and its position, PIXEL:POSITION (repeatable; fits the coefficients).")
    var pairs: [CalibrationPairArgument] = []

    @Option(help: "Polynomial order to fit to --pair, 1 to 4. Default: 2, or fewer when there are too few pairs.")
    var order: Int?

    @Option(help: "Unit of the calibrated x values: wavenumber, nm, um, ev, kev, thz, raman-shift or pixel.")
    var unit: XUnitArgument

    @Option(name: .customLong("from"), help: "index (each point's number, the default) or x (the spectrum's own x values).")
    var source: Source = .index

    @Option(name: .customLong("first-pixel"), help: "Number of the first point with --from index: 0 or 1.")
    var firstPixel: Int = 0

    @OptionGroup var target: StepTargetOptions

    func validate() throws {
        switch (coefficients, pairs.isEmpty) {
        case (nil, true): throw ValidationError("Give --coefficients, or --pair PIXEL:POSITION at least twice.")
        case (.some, false): throw ValidationError("Give --coefficients or --pair, not both.")
        default: break
        }
        if coefficients != nil, order != nil { throw ValidationError("--order applies to --pair fits.") }
        if let order, !(1...PixelCalibrationParameters.maximumOrder).contains(order) {
            throw ValidationError("--order must be 1 to \(PixelCalibrationParameters.maximumOrder).")
        }
        if !pairs.isEmpty, pairs.count < 2 { throw ValidationError("A fit needs at least two --pair values.") }
        guard firstPixel == 0 || firstPixel == 1 else { throw ValidationError("--first-pixel must be 0 or 1.") }
        if coefficients != nil { _ = try parsedCoefficients() }
    }

    private func parsedCoefficients() throws -> [Double] {
        let parts = (coefficients ?? "").split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let values = parts.compactMap(Double.init)
        // One coefficient would map every pixel to the same x.
        guard values.count == parts.count,
              (2...(PixelCalibrationParameters.maximumOrder + 1)).contains(values.count),
              values.allSatisfy(\.isFinite) else {
            throw ValidationError("--coefficients takes 2 to \(PixelCalibrationParameters.maximumOrder + 1) numbers separated by commas.")
        }
        return values
    }

    /// The coefficients given, or fitted to the pairs.
    func fit() throws -> (coefficients: [Double], fit: PixelCalibration.Fit?) {
        if coefficients != nil { return (try parsedCoefficients(), nil) }
        let order = order ?? min(2, pairs.count - 1)
        do {
            let fit = try PixelCalibration.fit(pairs: pairs.map { ($0.pixel, $0.position) }, order: order)
            return (fit.coefficients, fit)
        } catch {
            throw CLIError(ErrorMessages.describe(error))
        }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        parameters(coefficients: try fit().coefficients)
    }

    private func parameters(coefficients: [Double]) -> ProcessingParameters {
        .pixelCalibration(PixelCalibrationParameters(
            coefficients: coefficients, outputUnit: unit.unit,
            source: source == .index ? .pointIndex : .xValues, firstPixel: firstPixel
        ))
    }

    /// Fits once and reports the fit before running the step.
    func execute(in context: CLIContext) throws {
        let (coefficients, fit) = try fit()
        if let fit {
            let terms = coefficients.enumerated().map { "c\($0.offset) = \(Format.number($0.element, digits: 10))" }
            let residuals = fit.residuals.map { Format.number($0) }.joined(separator: ", ")
            context.note("Calibration fit, order \(coefficients.count - 1): \(terms.joined(separator: ", ")). RMS residual \(Format.number(fit.rmsResidual)) \(unit.unit.symbol); residuals \(residuals).")
        }
        let step = parameters(coefficients: coefficients)
        try StepRunner.run(target: target, operandReferences: [], context: context) { _, _ in
            [ProcessingStep(parameters: step)]
        }
    }
}

struct ReferenceCorrectionCommand: StepCommand {
    static let kind = ProcessingKind.referenceCorrection
    static let configuration = CommandConfiguration(
        commandName: "reference-correction",
        abstract: "Turn raw intensity into %T, absorbance, %R or Kubelka–Munk against a reference and an optional dark spectrum.",
        discussion: """
        With S the sample, R the reference and D the dark (0 without --dark), the ratio \
        is (S − D)/(R − D): transmittance is 100 · ratio, absorbance −log10(ratio) \
        (log(1/R) against a reflectance standard), reflectance 100 · ratio, and \
        kubelka-munk (1 − R)²/2R with R the ratio as a fraction. --reference and --dark \
        take a file, or with a project input, the name or id of another spectrum in it; \
        those spectra do not get the step themselves.
        """
    )

    enum Output: String, ExpressibleByArgument, CaseIterable {
        case transmittance, absorbance, reflectance
        case kubelkaMunk = "kubelka-munk"

        var value: ReferenceCorrectionParameters.Output {
            switch self {
            case .transmittance: .transmittance
            case .absorbance: .absorbance
            case .reflectance: .reflectance
            case .kubelkaMunk: .kubelkaMunk
            }
        }
    }

    @Option(name: .customLong("to"), help: "transmittance, absorbance, reflectance or kubelka-munk.")
    var output: Output

    @Option(help: "The reference (blank, background or white standard) spectrum.")
    var reference: String

    @Option(help: "The dark spectrum, subtracted from sample and reference.")
    var dark: String?

    @Option(help: "interpolate (reference and dark onto this spectrum's x values) or shared (x values must match).")
    var grid: ArithmeticCommand.Grid = .interpolate

    @OptionGroup var target: StepTargetOptions

    var operandReferences: [String] { [reference] + (dark.map { [$0] } ?? []) }

    var skipsOperandTargets: Bool { true }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        guard operandIDs.count == operandReferences.count else {
            throw CLIError("--reference and --dark must each name exactly one spectrum.")
        }
        return .referenceCorrection(ReferenceCorrectionParameters(
            output: output.value, referenceEntryID: operandIDs[0],
            darkEntryID: dark == nil ? nil : operandIDs[1],
            grid: grid == .interpolate ? .interpolateToFirst : .requireShared
        ))
    }
}
