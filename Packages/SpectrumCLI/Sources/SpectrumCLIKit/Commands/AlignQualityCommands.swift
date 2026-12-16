import ArgumentParser
import Foundation
import SpectrumCore

/// Settings shared by `process align` and `align`.
struct AlignmentOptions: ParsableArguments {
    enum Method: String, ExpressibleByArgument, CaseIterable {
        case peak, correlate
    }

    @Option(help: "peak (move one band onto --target) or correlate (best cross-correlation with --reference). Default: peak with --peak, correlate otherwise.")
    var method: Method?

    @Option(help: "peak: where the band is expected, in x units.")
    var peak: Double?

    @Option(help: "peak: where the band should end up. Default: --peak.")
    var target: Double?

    @Option(help: "correlate: the x range compared, as low:high. Default: wherever the spectra overlap.")
    var range: RangeArgument?

    @Option(name: .customLong("max-shift"), help: "Largest shift tried either way, in x units (for peak, also how far the band may be from --peak). Default: 10 cm⁻¹, 2 nm, 0.04 µm, 0.02 eV, 0.02 keV or 0.3 THz, by the spectrum's x unit.")
    var maxShift: Double?

    var resolvedMethod: Method { method ?? (peak != nil ? .peak : .correlate) }

    func validate(hasReference: Bool) throws {
        switch resolvedMethod {
        case .peak:
            guard peak != nil else { throw ValidationError("--method peak needs --peak <x>.") }
        case .correlate:
            guard hasReference else { throw ValidationError("--method correlate needs --reference <file or project spectrum>.") }
        }
        if let maxShift { guard maxShift.isFinite, maxShift > 0 else { throw ValidationError("--max-shift must be above 0.") } }
    }

    func parameters(referenceID: UUID?, xUnit: XUnit) -> AlignParameters {
        let maxShift = maxShift ?? AlignParameters.defaultMaxShift(for: xUnit)
        return switch resolvedMethod {
        case .peak: .referencePeak(at: peak ?? 0, target: target, maxShift: maxShift)
        case .correlate: .crossCorrelation(with: referenceID ?? UUID(), range: range?.range, maxShift: maxShift)
        }
    }
}

/// `spectrumkit process align`: the alignment step.
struct AlignStepCommand: StepCommand {
    static let kind = ProcessingKind.align
    static let configuration = CommandConfiguration(
        commandName: "align",
        abstract: "Shift each spectrum along x so its bands line up with a reference band or spectrum.",
        discussion: """
        Every point moves by the same measured amount; y values are not touched and \
        nothing is resampled. --method peak finds the band within --max-shift of \
        --peak and moves it to --target (no reference spectrum needed, so it suits \
        recipes). Bands are tops for absorbance and dips for %T; for intensity (a.u.) \
        data shaped like %T (dips from a high background) they are dips. --method correlate slides each spectrum against --reference (a file, \
        or a spectrum in the input project) and keeps the shift with the best \
        cross-correlation. The step stores how to measure, so it re-measures on replay. \
        `spectrumkit align` reports the shifts without changing anything.
        """
    )

    @OptionGroup var alignment: AlignmentOptions

    @Option(help: "correlate: the reference spectrum, a file or a spectrum in the input project (which then keeps its own history).")
    var reference: String?

    @OptionGroup var target: StepTargetOptions

    var operandReferences: [String] {
        alignment.resolvedMethod == .correlate ? reference.map { [$0] } ?? [] : []
    }

    /// The reference stays where it is; every other selected spectrum moves onto it.
    var skipsOperandTargets: Bool { true }

    func validate() throws {
        try alignment.validate(hasReference: reference != nil)
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        try parameters(operandIDs: operandIDs, xUnit: .wavenumber)
    }

    /// The default largest shift depends on the spectrum's x unit.
    func parameters(operandIDs: [UUID], for spectrum: Spectrum) throws -> ProcessingParameters {
        try parameters(operandIDs: operandIDs, xUnit: spectrum.xUnit)
    }

    private func parameters(operandIDs: [UUID], xUnit: XUnit) throws -> ProcessingParameters {
        if alignment.resolvedMethod == .correlate, operandIDs.count != 1 {
            throw CLIError("--reference must name exactly one spectrum; it named \(operandIDs.count).")
        }
        return .align(alignment.parameters(referenceID: operandIDs.first, xUnit: xUnit))
    }
}

/// `spectrumkit align`: measure shifts without applying them.
struct AlignCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "align",
        abstract: "Measure how far each spectrum is shifted from a reference band or spectrum.",
        discussion: """
        Prints the shift `process align` would apply, per spectrum. With --method \
        correlate the reference is --reference, or else the first input spectrum.
        """
    )

    @OptionGroup var input: InputOptions

    @OptionGroup var alignment: AlignmentOptions

    @Option(help: "correlate: reference spectrum file. Default: the first input spectrum.")
    var reference: String?

    @OptionGroup var output: OutputOptions

    struct Row: Encodable {
        var spectrum: String
        /// nil when it could not be measured; `error` says why.
        var shift: Double?
        var correlation: Double?
        var foundPosition: Double?
        var error: String?
    }

    func validate() throws {
        // correlate falls back to the first input as the reference.
        try alignment.validate(hasReference: true)
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        var items = set.items
        var referenceSpectrum: Spectrum?
        if alignment.resolvedMethod == .correlate {
            if let reference {
                let loaded = try InputSet.load([reference], entries: [], options: input.importOptions, context: context)
                referenceSpectrum = try loaded.single("--reference").spectrum
            } else {
                guard items.count >= 2 else { throw CLIError("Give at least two spectra, or one with --reference.") }
                referenceSpectrum = items.removeFirst().spectrum
            }
        }
        let rows = items.map { item -> Row in
            let parameters = alignment.parameters(referenceID: nil, xUnit: item.spectrum.xUnit)
            do {
                let estimate = try item.spectrum.alignmentShift(parameters, reference: referenceSpectrum)
                return Row(spectrum: item.name, shift: estimate.shift, correlation: estimate.correlation, foundPosition: estimate.foundPosition)
            } catch {
                return Row(spectrum: item.name, error: ErrorMessages.describe(error))
            }
        }
        let table = TextTable(
            header: ["Spectrum", "Shift", "Correlation", "Found at", "Problem"],
            numericColumns: [1, 2, 3], rows: rows.map { [$0.spectrum, Format.optional($0.shift), Format.optional($0.correlation), Format.optional($0.foundPosition), $0.error ?? ""] }
        )
        try output.emit(rows, tables: [table], in: context)
    }
}

/// `spectrumkit quality check` (the default of `quality`): the quality panel's indicators.
struct QualityCheckCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "check",
        abstract: "Flag possible saturation, low signal-to-noise, CO₂ and water-vapour interference, and unreliable fits.",
        discussion: """
        Indicators, not diagnoses: each line says what was measured and the threshold \
        it crossed. Regions are x ranges in the spectrum's unit. With a project input, \
        each spectrum is checked as imported (before its processing history), and its \
        stored, up-to-date fits are checked on the processed spectrum. Exit status is 0 \
        either way; use JSON output to act on the results in scripts.
        """
    )

    @OptionGroup var input: InputOptions

    @Option(name: .customLong("saturation-absorbance"), help: "Absorbance counted as saturated. Default: 2 (1 %T).")
    var saturationAbsorbance: Double = 2

    @Option(name: .customLong("min-snr"), help: "Smallest acceptable signal-to-noise ratio. Default: 100.")
    var minimumSignalToNoise: Double = 100

    @Option(name: .customLong("water-ratio"), help: "Roughness ratio in the water-vapour regions that is flagged. Default: 3.")
    var waterRatio: Double = 3

    @Option(name: .customLong("min-r2"), help: "Fits below this R² are flagged. Default: 0.98.")
    var minimumRSquared: Double = 0.98

    @OptionGroup var output: OutputOptions

    func validate() throws {
        // A NaN threshold would make every comparison false and report a clean spectrum.
        guard saturationAbsorbance.isFinite, saturationAbsorbance > 0 else { throw ValidationError("--saturation-absorbance must be above 0.") }
        guard minimumSignalToNoise.isFinite, minimumSignalToNoise >= 0 else { throw ValidationError("--min-snr must be 0 or more.") }
        guard waterRatio.isFinite, waterRatio > 0 else { throw ValidationError("--water-ratio must be above 0.") }
        guard minimumRSquared.isFinite, minimumRSquared <= 1 else { throw ValidationError("--min-r2 must be a number up to 1.") }
    }

    struct Indicator: Encodable {
        var kind: QualityKind
        var severity: QualitySeverity
        var title: String
        var explanation: String
        var regions: [[Double]]
        var value: Double?
        /// Set for fit indicators: the fit's id.
        var fit: UUID?
    }

    struct SpectrumQualityRow: Encodable {
        var spectrum: String
        var noise: Double?
        var signalToNoise: Double?
        /// Why the noise-based checks could not run; absent when they did.
        var notAssessed: String?
        var indicators: [Indicator]
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        var options = QualityOptions()
        options.saturationAbsorbance = saturationAbsorbance
        options.minimumSignalToNoise = minimumSignalToNoise
        options.waterRoughnessRatio = waterRatio
        options.minimumFitRSquared = minimumRSquared

        func row(_ indicator: QualityIndicator, fit: UUID? = nil) -> Indicator {
            Indicator(kind: indicator.kind, severity: indicator.severity, title: indicator.title,
                      explanation: indicator.explanation,
                      regions: indicator.regions.map { [$0.lowerBound, $0.upperBound] },
                      value: indicator.value, fit: fit)
        }
        var results: [SpectrumQualityRow] = []
        for item in set.items {
            // The spectrum checks look at the measurement, so a project spectrum is
            // checked as imported, before its history; its fits are checked on the
            // processed spectrum they were made on. Regions are in the imported x values.
            let measured = set.measured(item)
            let report = measured.qualityReport(options)
            var indicators = report.indicators.map { row($0) }
            if let projectIndex = item.projectIndex, let entryID = item.entryID {
                let project = set.projects[projectIndex].project
                for fit in project.fitResults where fit.entryID == entryID && !fit.isStale(in: project) {
                    indicators += FitQuality.check(fit, spectrum: item.spectrum, options: options).map { row($0, fit: fit.id) }
                }
            }
            results.append(SpectrumQualityRow(
                spectrum: item.name, noise: report.noise, signalToNoise: report.signalToNoise,
                notAssessed: report.notAssessedReason, indicators: indicators))
        }
        let table = TextTable(
            header: ["Spectrum", "S/N", "Severity", "Indicator", "Regions", "Explanation"],
            numericColumns: [1], rows: results.flatMap { result -> [[String]] in
                let snr = Format.optional(result.signalToNoise.map { $0.rounded() })
                var rows = result.indicators.map { indicator in
                    [result.spectrum, snr, indicator.severity.rawValue, indicator.title,
                     indicator.regions.map { "\(Format.number($0[0], digits: 5))–\(Format.number($0[1], digits: 5))" }.joined(separator: ", "),
                     indicator.explanation]
                }
                if let reason = result.notAssessed { rows.append([result.spectrum, snr, "", "Not assessed", "", reason]) }
                return rows.isEmpty ? [[result.spectrum, snr, "", "No indicators", "", ""]] : rows
            }
        )
        try output.emit(results, tables: [table], in: context)
    }
}
