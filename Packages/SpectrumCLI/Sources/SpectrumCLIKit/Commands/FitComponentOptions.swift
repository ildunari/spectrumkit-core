import ArgumentParser
import Foundation
import SpectrumCore

/// The model a fit uses: where its components come from (--component,
/// --components or --auto), the baseline, the band direction and the solver
/// limit. Shared by `fit` and `fit stability`, so both read components the same way.
struct FitComponentOptions: ParsableArguments {
    @Option(name: .customLong("component"), help: "A component as words (repeatable); see `spectrumkit fit run --help`.")
    var componentSpecs: [String] = []

    @Option(name: .customLong("components"), help: "JSON file with a list of components.")
    var componentsFile: String?

    @Flag(help: "Start from one component per picked peak in the range.")
    var auto = false

    @Option(help: "Model for --auto: gaussian, lorentzian or pseudo-voigt.")
    var model: FitCommand.ModelArgument = .gaussian

    @Option(name: .customLong("max-components"), help: "Most components --auto suggests.")
    var maxComponents: Int = 8

    @Option(name: .customLong("seed-prominence"), help: "Smallest peak prominence --auto seeds from. Default: 5% of the y span in range.")
    var seedProminence: Double?

    @Option(help: "Background fitted with the components: none, constant or linear.")
    var baseline: FitCommand.BaselineArgument = .none

    @Option(help: "Band direction: maxima or minima. Default: from the y unit.")
    var direction: DirectionArgument?

    @Option(name: .customLong("max-iterations"), help: "Solver iteration limit.")
    var maxIterations: Int = CurveFitterTolerances().maximumIterations

    func validate() throws {
        let sources = (componentSpecs.isEmpty ? 0 : 1) + (componentsFile == nil ? 0 : 1) + (auto ? 1 : 0)
        guard sources == 1 else {
            throw ValidationError("Give components one way: --component, --components or --auto.")
        }
    }

    var fitOptions: PeakFitOptions {
        PeakFitOptions(
            baseline: baseline.value,
            direction: direction?.direction,
            tolerances: CurveFitterTolerances(maximumIterations: maxIterations)
        )
    }

    /// The --component words or --components file, parsed; empty for --auto.
    func specs(in context: CLIContext) throws -> [ComponentSpec] {
        if let componentsFile {
            return try Self.specs(fromFile: componentsFile, in: context)
        }
        return try componentSpecs.enumerated().map { try ComponentSpec(words: $1, number: $0 + 1) }
    }

    static func specs(fromFile path: String, in context: CLIContext) throws -> [ComponentSpec] {
        let url = context.url(for: path)
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw CLIError("Cannot read \(path).")
        }
        return try ComponentSpec.list(fromJSON: data)
    }

    /// The starting components for one spectrum: from `specs`, or suggested from
    /// its peaks with --auto.
    func components(for item: LoadedSpectrum, specs: [ComponentSpec], range: ClosedRange<Double>) throws -> [FitComponent] {
        guard auto else {
            return try ComponentSpec.components(specs, spectrum: item.spectrum, range: range)
        }
        let components = PeakFitter.suggestComponents(
            for: item.spectrum, in: range,
            options: FitSeedOptions(
                model: model.model, maximumCount: maxComponents, minimumProminence: seedProminence,
                direction: direction?.direction, baseline: baseline.value
            )
        )
        if components.isEmpty {
            throw CLIError("\(item.name): no peaks to seed from in \(Format.range(range)); give components with --component.")
        }
        return components
    }
}
