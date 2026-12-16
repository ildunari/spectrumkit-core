import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit fit stability`: repeat a fit from many starts and declared
/// alternatives, and say which components the data actually determine.
struct FitStabilityCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "stability",
        abstract: "Repeat a fit from bounded alternative starts and show which components are not uniquely determined.",
        discussion: """
        Takes the same components as `spectrumkit fit` (--component, --components or \
        --auto). Start 1 is your own seeds; the other starts move each fitted \
        parameter inside its bound, or by ±--perturbation (center: of the FWHM; \
        height and FWHM: of the value). Runs within --ssr-tolerance of the best \
        residual sum of squares count as equally good. A component is stable when \
        those runs agree within --tolerance, unstable when they do not, and \
        not determined when a parameter ends on a bound, the parameters are \
        redundant, or fewer than two runs converge. The total envelope area (the sum \
        of the components over the range) is reported separately.

        --alt-range, --alt-baseline and --alt-components add declared alternatives, \
        each fitted once and compared on the envelope area. The spreads are ranges of \
        equally good fits, not confidence intervals or probabilities.
        """
    )

    @OptionGroup var input: InputOptions

    @Option(help: "x range to fit, as low:high.")
    var range: RangeArgument

    @OptionGroup var componentOptions: FitComponentOptions

    @Option(help: "Number of starts, your own seeds included.")
    var starts: Int = 20

    @Option(help: "Seed for the alternative starts; the same seed gives the same report.")
    var seed: UInt64 = 1

    @Option(help: "How far a start moves a parameter without a finite bound, as a fraction.")
    var perturbation: Double = 0.3

    @Option(name: .customLong("ssr-tolerance"), help: "Runs within this fraction of the best SSR are equally good.")
    var ssrTolerance: Double = 0.01

    @Option(help: "Equally good runs disagree when a value differs by more than this fraction of its scale.")
    var tolerance: Double = 0.02

    @Option(name: .customLong("alt-range"), help: "An alternative x range to compare, as low:high (repeatable).")
    var altRanges: [RangeArgument] = []

    @Option(name: .customLong("alt-baseline"), help: "An alternative baseline to compare: none, constant or linear (repeatable).")
    var altBaselines: [FitCommand.BaselineArgument] = []

    @Option(name: .customLong("alt-components"), help: "JSON file with an alternative component set, such as one more band (repeatable).")
    var altComponentFiles: [String] = []

    @OptionGroup var output: OutputOptions

    func validate() throws {
        guard (1...FitStability.maximumStarts).contains(starts) else {
            throw ValidationError("--starts must be 1 to \(FitStability.maximumStarts).")
        }
        for (name, value) in [("--perturbation", perturbation), ("--ssr-tolerance", ssrTolerance), ("--tolerance", tolerance)] {
            guard value.isFinite, value >= 0 else { throw ValidationError("\(name) must be a number 0 or above.") }
        }
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        let specs = try componentOptions.specs(in: context)
        let altSpecs = try altComponentFiles.map { (file: $0, specs: try FitComponentOptions.specs(fromFile: $0, in: context)) }

        var outputs: [FitStabilityOutput] = []
        for item in set.items {
            let components = try componentOptions.components(for: item, specs: specs, range: range.range)
            var alternatives = altRanges.map {
                FitStabilityAlternative(label: "range \(Format.range($0.range))", range: $0.range)
            }
            alternatives += altBaselines.map { FitStabilityAlternative(label: "baseline \($0.rawValue)", baseline: $0.value) }
            for alt in altSpecs {
                let altComponents = try ComponentSpec.components(alt.specs, spectrum: item.spectrum, range: range.range)
                alternatives.append(FitStabilityAlternative(
                    label: "\(altComponents.count) components (\(alt.file))", components: altComponents
                ))
            }
            let options = FitStabilityOptions(
                fit: componentOptions.fitOptions, starts: starts, seed: seed, perturbation: perturbation,
                ssrTolerance: ssrTolerance, parameterTolerance: tolerance, alternatives: alternatives
            )
            do {
                let report = try FitStability.assess(item.spectrum, range: range.range, components: components, options: options)
                outputs.append(FitStabilityOutput(item: item, report: report))
            } catch {
                throw CLIError("\(item.name): \(Self.describe(error))")
            }
        }
        try output.emit(outputs, tables: outputs.flatMap(\.tables), in: context)
    }

    static func describe(_ error: FitStabilityError) -> String {
        switch error {
        case .invalidOptions: "the stability options are out of range."
        case let .fit(error): ErrorMessages.describe(error)
        case let .cancelled(runs): "cancelled after \(runs) runs."
        }
    }
}

/// One spectrum's stability report, as printed.
struct FitStabilityOutput: Encodable {
    var spectrum: String
    var entryID: UUID?
    var xUnit: XUnit
    var yUnit: YUnit
    var note = "Spreads are the range of equally good fits from different starts, not confidence intervals or probabilities. Standard errors assume independent, equal noise."
    var stability: FitStabilityReport

    init(item: LoadedSpectrum, report: FitStabilityReport) {
        spectrum = item.name
        entryID = item.entryID
        xUnit = item.spectrum.xUnit
        yUnit = item.spectrum.yUnit
        stability = report
    }

    var tables: [TextTable] {
        let r = stability
        var title = "\(spectrum): \(Format.range(r.range)), \(r.starts) starts (seed \(r.seed)): "
            + "\(r.convergedRuns) converged, \(r.nearBestRuns) within \(Format.number(100 * r.ssrTolerance))% of the best SSR, "
            + "\(r.solutions.filter(\.nearBest).count) distinct equally good solution(s)"
        title += "\n  envelope area: " + verdictText(r.envelope.verdict, r.envelope.reason) + (spreadText(r.envelope.area).map { " " + $0 } ?? "")
        if let conditioning = r.conditioning {
            title += "\n  condition number \(Format.optional(conditioning.conditionNumber, digits: 3))"
            if let largest = conditioning.largestCorrelation, let pair = conditioning.largestCorrelationPair {
                title += ", largest correlation \(Format.number(largest, digits: 3)) (\(pair.joined(separator: " / ")))"
            }
        }
        if let lag = r.residualLag1Autocorrelation {
            title += "\n  residual lag-1 autocorrelation \(Format.number(lag, digits: 3))"
        }
        let parameterCells: (FitStabilityComponent, FitParameter) -> ExportCell = { component, parameter in
            .text(spreadText(component.parameters[parameter]) ?? "")
        }
        var tables = [TextTable(
            title: title,
            header: ["#", "Model", "Verdict", "Center", "Height", "FWHM", "Mixing", "Area"],
            cells: r.components.map { c in
                [
                    .number("\(c.number)"), .text(c.model.exportTitle), .text(verdictText(c.verdict, c.reason)),
                    parameterCells(c, .center), parameterCells(c, .height), parameterCells(c, .fwhm),
                    parameterCells(c, .mixing),
                    .text(spreadText(c.area) ?? ""),
                ]
            }
        )]
        if !r.alternatives.isEmpty {
            tables.append(TextTable(
                title: "\(spectrum): declared alternatives (envelope area over \(Format.range(r.range)))",
                header: ["Alternative", "Range", "Baseline", "Components", "Converged", "R²", "Envelope area"],
                cells: r.alternatives.map { a in
                    [
                        .text(a.label), .text(Format.range(a.range)), .text(a.baseline.rawValue), .number("\(a.componentCount)"),
                        .text(a.failure == nil ? (a.converged ? "yes" : "no") : "failed"),
                        .number(Format.optional(a.rSquared, digits: 5)), .number(Format.optional(a.envelopeArea)),
                    ]
                }
            ))
        }
        return tables
    }

    private func verdictText(_ verdict: FitStabilityVerdict, _ reason: FitStabilityReason?) -> String {
        switch verdict {
        case .stable: "stable"
        case .unstable: "unstable"
        case .notDetermined: "not determined" + (reason.map { " (\($0.rawValue))" } ?? "")
        }
    }

    /// "1650.1" when every run agrees to the printed digits, else "1648.2 – 1652.9".
    private func spreadText(_ spread: FitStabilitySpread?) -> String? {
        guard let spread else { return nil }
        let low = Format.number(spread.minimum)
        let high = Format.number(spread.maximum)
        return low == high ? low : "\(low) – \(high)"
    }
}
