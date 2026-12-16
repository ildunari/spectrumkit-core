import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit unmix`: explain each spectrum as a non-negative sum of known
/// reference spectra (`SpectralUnmixing`).
struct UnmixCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "unmix",
        abstract: "Fit each spectrum as a non-negative sum of reference spectra (NNLS).",
        discussion: """
        Give the references with --component (repeatable; a file with several \
        columns adds each one). The fit runs on each sample's own x values where it \
        and every reference have data, in absorbance for %T input. Coefficients scale \
        the references as supplied (or, with --normalize-components, by their \
        largest value); they are not concentrations unless the references are \
        response-calibrated. A coefficient of 0 means "not detected at this fit", \
        not absent. Each result reports the residual, its lag-1 autocorrelation (a \
        structured residual suggests a missing component, a shift or a baseline), \
        the condition number and pairwise correlation of the references, and an \
        optional residual-bootstrap spread, which is not a confidence interval. \
        Unknown components are not discovered (no MCR-ALS).
        """
    )

    enum BaselineArgument: String, ExpressibleByArgument, CaseIterable {
        case none, offset, linear

        var value: UnmixingOptions.Baseline {
            switch self {
            case .none: .none
            case .offset: .offset
            case .linear: .linear
            }
        }
    }

    @OptionGroup var input: InputOptions

    @Option(name: .customLong("component"), help: "Reference spectrum file (repeatable, at least one).")
    var components: [String] = []

    @Option(help: "Fit only this x range, as low:high in the sample's x unit. Default: wherever all spectra overlap.")
    var range: RangeArgument?

    @Option(help: "Fit a baseline next to the references, with either sign: none, offset or linear.")
    var baseline: BaselineArgument = .none

    @Flag(name: .customLong("normalize-components"), help: "Scale each reference to a largest absolute value of 1 before fitting.")
    var normalizeComponents = false

    @Option(help: "How references are read at the sample's x values: linear or spline.")
    var method: ResampleCommand.Method = .linear

    @Option(name: .customLong("max-correlation"), help: "Flag reference pairs whose correlation on the fit grid is above this.")
    var maxCorrelation: Double = 0.95

    @Option(name: .customLong("max-condition"), help: "Flag designs whose condition number (unit-length columns) is above this.")
    var maxCondition: Double = 100

    @Option(name: .customLong("max-residual-autocorrelation"), help: "Flag residuals whose lag-1 autocorrelation is above this.")
    var maxResidualAutocorrelation: Double = 0.5

    @Option(help: "Residual block-bootstrap refits for the coefficient spread (0 to 2000). Default: 0, not assessed.")
    var bootstrap: Int = 0

    @Option(name: .customLong("block-length"), help: "Consecutive residual points resampled together in the bootstrap.")
    var blockLength: Int = 10

    @Option(help: "Seed for the bootstrap, so a run repeats exactly.")
    var seed: UInt64 = 1

    @Flag(name: .customLong("no-curves"), help: "Leave the x, observed, fitted and residual arrays out of the JSON.")
    var noCurves = false

    @OptionGroup var output: OutputOptions

    var options: UnmixingOptions {
        UnmixingOptions(
            region: range?.range, baseline: baseline.value, normalizesComponents: normalizeComponents,
            interpolation: method.value, maximumCorrelation: maxCorrelation, maximumConditionNumber: maxCondition,
            maximumResidualAutocorrelation: maxResidualAutocorrelation, bootstrapReplicates: bootstrap,
            bootstrapBlockLength: blockLength, bootstrapSeed: seed)
    }

    func execute(in context: CLIContext) throws {
        guard !components.isEmpty else { throw CLIError("Give at least one reference with --component FILE.") }
        let references = try InputSet.load(components, entries: [], options: input.importOptions, context: context)
            .items.map(\.spectrum)
        let set = try input.load(in: context)
        var results: [UnmixingResult] = []
        for item in set.items {
            var result: UnmixingResult
            do {
                result = try SpectralUnmixing.unmix(item.spectrum, components: references, options: options)
            } catch {
                throw CLIError("\(item.name): \(error.description)")
            }
            result.sampleName = item.name
            if noCurves { result.x = []; result.observed = []; result.fitted = []; result.residual = [] }
            results.append(result)
        }
        try output.emit(results, tables: Self.tables(results), in: context)
    }

    static func tables(_ results: [UnmixingResult]) -> [TextTable] {
        let components = TextTable(
            title: "Components",
            header: ["Spectrum", "Component", "Coefficient", "Share of fitted signal", "Status", "Bootstrap SD", "2.5%", "97.5%"],
            numericColumns: [2, 3, 5, 6, 7],
            rows: results.flatMap { result in
                result.components.enumerated().map { index, part in
                    let spread = result.spread.state == .assessed ? result.spread.components[index] : nil
                    return [result.sampleName, part.name, Format.number(part.coefficient), Format.optional(part.shareOfFittedSignal, digits: 4),
                            statusText(part.status), Format.optional(spread?.standardDeviation),
                            Format.optional(spread?.lowerPercentile), Format.optional(spread?.upperPercentile)]
                }
            })
        let summary = TextTable(
            title: "Fit",
            header: ["Spectrum", "Fitted from", "Fitted to", "Points", "Fit y unit", "Residual RMS", "Variance explained",
                     "Residual lag-1 r", "Condition number", "Largest |r|", "Baseline offset", "Baseline slope", "Calibration"],
            numericColumns: [1, 2, 3, 5, 6, 7, 8, 9, 10, 11],
            rows: results.map { result in
                [result.sampleName, Format.number(result.fittedRange.lowerBound), Format.number(result.fittedRange.upperBound),
                 "\(result.pointCount)",
                 result.fitYUnit.label, Format.number(result.residualRMS), Format.optional(result.fractionOfVarianceExplained, digits: 4),
                 Format.optional(result.residualStructure.lag1Autocorrelation, digits: 3),
                 result.collinearity.isSingular ? "singular" : Format.optional(result.collinearity.conditionNumber, digits: 4),
                 Format.optional(result.collinearity.largestAbsoluteCorrelation, digits: 4),
                 Format.optional(result.baseline?.offset), Format.optional(result.baseline?.slopePerHalfRange),
                 result.calibration.rawValue]
            })
        let warnings = TextTable(
            title: "Warnings", header: ["Spectrum", "Severity", "Kind", "Message"], numericColumns: [],
            rows: results.flatMap { result in
                result.warnings.map { [result.sampleName, $0.severity.rawValue, $0.kind.rawValue, $0.message] }
            })
        return [components, summary, warnings]
    }

    static func statusText(_ status: UnmixingComponent.Status) -> String {
        switch status {
        case .contributes: "contributes"
        case .notDetectedAtThisFit: "not detected at this fit"
        case .notSeparable: "not separable"
        }
    }
}
