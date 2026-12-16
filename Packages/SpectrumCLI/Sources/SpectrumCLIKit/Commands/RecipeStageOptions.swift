import ArgumentParser
import Foundation
import SpectrumCore

/// `recipe create` options for the fitting and band-assignment stages, which run
/// on each processed spectrum after peaks and integrations.
struct RecipeStageOptions: ParsableArguments {
    @Option(name: .customLong("fit"), help: "Fit to run, as name=low:high (repeatable).")
    var fits: [String] = []

    @Option(name: .customLong("fit-model"), help: "Model of automatically seeded components: gaussian, lorentzian or pseudo-voigt.")
    var fitModel: FitCommand.ModelArgument = .gaussian

    @Option(name: .customLong("fit-baseline"), help: "Background fitted with the components: none, constant or linear.")
    var fitBaseline: FitCommand.BaselineArgument = .none

    @Option(name: .customLong("fit-direction"), help: "Band direction for fits: maxima or minima. Default: from the y unit.")
    var fitDirection: DirectionArgument?

    @Option(name: .customLong("fit-max-components"), help: "Most components seeded from picked peaks, from 1 to 12.")
    var fitMaxComponents = 8

    @Option(name: .customLong("fit-prominence"), help: "Smallest peak prominence to seed from, as a percent of the y span in the range. Default: 5.")
    var fitProminence: Double?

    @Option(name: .customLong("fit-components"), help: "JSON file of starting components (as for `fit --components`) used instead of seeding from peaks.")
    var fitComponents: String?

    @Flag(name: .customLong("assign-bands"), help: "Score each processed spectrum against the band rules.")
    var assignBands = false

    @Option(name: .customLong("assign-threshold"), help: "Confidence (0 to 1) a band match needs to be kept. Default: 0.6.")
    var assignThreshold: Double?

    @Option(name: .customLong("assign-prominence"), help: "Smallest peak prominence for band assignment, as a percent of the y span. Default: 2.")
    var assignProminence: Double?

    @Option(name: .customLong("assign-distance"), help: "Peaks closer than this (cm-1) are thinned out before band assignment. Default: 4.")
    var assignDistance: Double?

    @Option(name: .customLong("quantify"), help: ArgumentHelp(
        "Predict a concentration in every spectrum with a saved method (repeatable).",
        discussion: "A method file from `quantify calibrate|pls --method-file`, or project.spectrumkit:NAME (its newest version) or project.spectrumkit:NAME@VERSION. The recipe keeps its own copy of that version."
    ))
    var quantify: [String] = []

    func validate() throws {
        guard (1...RecipeFit.maximumAutomaticComponents).contains(fitMaxComponents) else {
            throw ValidationError("--fit-max-components must be from 1 to \(RecipeFit.maximumAutomaticComponents).")
        }
        if let fitProminence, !(fitProminence >= 0) {
            throw ValidationError("--fit-prominence must be zero or more.")
        }
        if let assignThreshold, !(0...1).contains(assignThreshold) {
            throw ValidationError("--assign-threshold must be from 0 to 1.")
        }
        if [assignProminence, assignDistance].contains(where: { $0.map { !($0 >= 0) } ?? false }) {
            throw ValidationError("--assign-prominence and --assign-distance must be zero or more.")
        }
        if fits.isEmpty && fitComponents != nil {
            throw ValidationError("--fit-components goes with --fit.")
        }
    }

    /// The fit stages, with a --fit-components template read once and given fresh
    /// ids for each fit.
    func recipeFits(in context: CLIContext) throws -> [RecipeFit] {
        var specs: [ComponentSpec]?
        if let fitComponents {
            let url = context.url(for: fitComponents)
            guard let data = FileManager.default.contents(atPath: url.path) else {
                throw CLIError("Cannot read \(fitComponents).")
            }
            specs = try ComponentSpec.list(fromJSON: data)
        }
        return try fits.map { text in
            // name=low:high, or just low:high (the fit is then named after its range).
            let equals = text.lastIndex(of: "=")
            let rangeText = equals.map { String(text[text.index(after: $0)...]) } ?? text
            guard let range = RangeArgument(argument: rangeText) else {
                throw CLIError("--fit \"\(text)\" should look like name=low:high, for example \"Amide I=1720:1580\".")
            }
            let label = equals.map { text[..<$0].trimmingCharacters(in: .whitespaces) } ?? ""
            let seeding: RecipeFitSeeding
            if let specs {
                seeding = .template(try ComponentSpec.components(specs, spectrum: nil, range: range.range))
            } else {
                seeding = .automatic(maximumCount: fitMaxComponents, prominencePercent: fitProminence)
            }
            return RecipeFit(
                name: label.isEmpty ? Format.range(range.range) : label, range: range.range,
                model: fitModel.model, baseline: fitBaseline.value, direction: fitDirection?.direction, seeding: seeding
            )
        }
    }

    /// The quantification stages: each method read, checked and copied into the recipe.
    func recipeQuantifications(in context: CLIContext) throws -> [RecipeQuantification] {
        let list = try quantify.map { RecipeQuantification(method: try Self.method(from: $0, in: context)) }
        // Columns and replicate rows are named after the analyte, so two with one
        // name could not be told apart.
        var seen: Set<String> = []
        for quantification in list where !seen.insert(quantification.name.lowercased()).inserted {
            throw CLIError("--quantify: two methods measure \"\(quantification.name)\"; a recipe can predict each analyte once.")
        }
        return list
    }

    /// A method from a method file, or from project.spectrumkit:NAME[@VERSION].
    static func method(from text: String, in context: CLIContext) throws -> QuantMethod {
        let method: QuantMethod
        if let marker = text.range(of: ".spectrumkit:", options: .backwards) {
            let path = String(text[..<marker.lowerBound]) + ".spectrumkit"
            var key = String(text[marker.upperBound...])
            var version: Int?
            if let at = key.lastIndex(of: "@"), let number = Int(key[key.index(after: at)...]) {
                version = number
                key = String(key[..<at])
            }
            let project = try ProjectStore.read(context.url(for: path))
            guard let latest = try QuantifyMethodsCommand.find(key, in: project) else {
                throw CLIError("--quantify \(text): \(path) has no method \"\(key)\"; `spectrumkit quantify methods \(path)` lists them.")
            }
            if let version {
                guard let exact = project.quantMethod(id: latest.id, version: version) else {
                    throw CLIError("--quantify \(text): \(path) has no version \(version) of \"\(latest.name)\".")
                }
                method = exact
            } else {
                method = latest
            }
        } else {
            guard let data = FileManager.default.contents(atPath: context.url(for: text).path) else {
                throw CLIError("--quantify \(text): cannot read the method file. For a method saved in a project, write project.spectrumkit:NAME.")
            }
            do {
                method = try JSONOutput.decoder().decode(QuantMethod.self, from: data)
            } catch {
                throw CLIError("--quantify \(text) is not a SpectrumKit method file (\(error.localizedDescription)).")
            }
        }
        do throws(QuantificationError) {
            try method.validate()
        } catch {
            throw CLIError("--quantify \(text): \(error.description)")
        }
        return method
    }

    /// Band assignment, on when --assign-bands or any --assign-… option is given.
    var bandAssignment: RecipeBandAssignment? {
        guard assignBands || assignThreshold != nil || assignProminence != nil || assignDistance != nil else { return nil }
        var peaks: RecipeBandPeakSettings?
        if assignProminence != nil || assignDistance != nil {
            let defaults = RecipeBandPeakSettings()
            peaks = RecipeBandPeakSettings(
                prominencePercent: assignProminence ?? defaults.prominencePercent,
                minimumDistance: assignDistance ?? defaults.minimumDistance
            )
        }
        return RecipeBandAssignment(threshold: assignThreshold ?? 0.6, peaks: peaks)
    }
}
