import ArgumentParser
import Foundation
import SpectrumCore

// MARK: - create

struct RecipeCreateCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Save a recipe from a steps file or from a spectrum's history.",
        discussion: """
        Steps come from --steps (the same JSON `process apply` reads, or a recipe \
        file) or --from (a processed spectrum: spectra JSON from another command, or \
        a project entry with --entry). Arithmetic on other spectra is kept only when \
        the recipe can carry them: --reference name=file adds a spectrum the recipe \
        keeps a copy of, --subtract-reference name subtracts it first, and with --from \
        a project the spectra its history subtracts or adds become references. \
        After peaks and integrations a recipe can fit bands (--fit, seeded from \
        picked peaks or from --fit-components) and assign band groups \
        (--assign-bands). The recipe is added to the library unless --to-file is given.
        """
    )

    @Option(help: "Recipe name. A name already in the library gets a number (\"Carbonyl 2\").")
    var name: String

    @Option(help: "JSON file with the steps.")
    var steps: String?

    @Option(help: "Take the steps from this spectrum's processing history (a file or project).")
    var from: String?

    @Option(name: .customLong("entry"), help: "With a project for --from: the spectrum, by name or id.")
    var entry: String?

    @Flag(help: "Pick peaks after processing.")
    var peaks = false

    @Option(name: .customLong("peak-direction"), help: "maxima or minima. Default: chosen from the y unit.")
    var peakDirection: DirectionArgument?

    @Option(name: .customLong("peak-prominence"), help: "Smallest peak prominence, as a percent of the y span. Default: 5.")
    var peakProminence: Double?

    @Option(name: .customLong("peak-distance"), help: "Smallest distance between peaks, in x units (read in cm⁻¹ on eV and THz axes, and in eV on keV axes). Default: 8.")
    var peakDistance: Double?

    @Option(name: .customLong("integrate"), help: "Integration to measure, as name=low:high (repeatable).")
    var integrations: [String] = []

    @Option(name: .customLong("integration-baseline"), help: "zero or linear. Default: linear.")
    var integrationBaseline: IntegrateCommand.Baseline?

    @OptionGroup var stages: RecipeStageOptions
    @OptionGroup var referenceOptions: RecipeReferenceOptions

    @Option(help: "Note for the first version.")
    var note = "Created"

    @Option(name: .customLong("to-file"), help: "Write the recipe to this .json file instead of the library.")
    var toFile: String?

    @OptionGroup(title: "Group steps and library search")
    var groups: RecipeGroupOptions

    @OptionGroup var library: RecipeLibraryOptions
    @OptionGroup var output: OutputOptions

    func validate() throws {
        guard (steps == nil) != (from == nil) else {
            throw ValidationError("Give exactly one of --steps or --from.")
        }
        if entry != nil && from == nil {
            throw ValidationError("--entry goes with --from.")
        }
        if !peaks && peakDirection == nil && (peakProminence != nil || peakDistance != nil) {
            throw ValidationError("--peak-prominence and --peak-distance require --peaks or --peak-direction.")
        }
        if integrations.isEmpty && integrationBaseline != nil {
            throw ValidationError("--integration-baseline requires --integrate.")
        }
        if let peakProminence, !(peakProminence.isFinite && peakProminence >= 0) {
            throw ValidationError("--peak-prominence must be a finite number of zero or more.")
        }
        if let peakDistance, !(peakDistance.isFinite && peakDistance >= 0) {
            throw ValidationError("--peak-distance must be a finite number of zero or more.")
        }
    }

    func execute(in context: CLIContext) throws {
        var references = try referenceOptions.load(in: context)
        let loaded = try loadSteps(in: context)
        references += loaded.references
        // A recipe from --steps can carry references of its own; one name for two
        // spectra would make --subtract-reference pick one of them silently.
        var names: Set<String> = []
        for reference in references where !names.insert(reference.name).inserted {
            throw CLIError("Two references are called \(reference.name) (from --reference and the --steps recipe); rename one.")
        }
        let stepList = try referenceOptions.subtractionSteps(references) + loaded.steps
        if loaded.skipped > 0 {
            let reason = from != nil
                ? "disabled steps do not go in recipes."
                : "disabled steps, and arithmetic on spectra the recipe cannot carry, do not go in recipes."
            context.warn("Left out \(loaded.skipped) step(s): \(reason)")
        }
        let analysis = RecipeAnalysis(
            peaks: peaks || peakDirection != nil
                ? RecipePeakSettings(
                    direction: peakDirection?.direction,
                    prominencePercent: peakProminence ?? 5,
                    minimumDistance: peakDistance ?? 8
                )
                : nil,
            integrations: try integrations.map(parseIntegration),
            fits: try stages.recipeFits(in: context),
            bandAssignment: stages.bandAssignment,
            quantifications: try stages.recipeQuantifications(in: context),
            grouping: try groups.grouping(),
            librarySearch: groups.search
        )
        let hasAnalysis = analysis.peaks != nil
            || !analysis.integrations.isEmpty
            || !analysis.fits.isEmpty
            || analysis.bandAssignment != nil
            || !analysis.quantifications.isEmpty
            || analysis.grouping != nil
            || analysis.librarySearch != nil
        guard !stepList.isEmpty || hasAnalysis else {
            throw CLIError("The recipe would have no steps or analysis stages.")
        }

        var recipe: Recipe
        if let toFile {
            recipe = Recipe(name: name, steps: stepList, analysis: analysis, references: references, note: note)
            try FileWriting.write(RecipeFiles.encode(recipe), to: context.url(for: toFile))
        } else {
            // Named against the library as it is when saved, so a recipe the app
            // added meanwhile is kept and its name stays unique.
            let (url, created) = try library.modify(in: context) { existing, _ in
                let taken = Set(existing.recipes.map(\.name) + existing.unreadable.compactMap(\.name))
                let created = Recipe(name: Self.uniqueName(name, taken: taken), steps: stepList, analysis: analysis, references: references, note: note)
                existing.recipes.append(created)
                return created
            }
            recipe = created
            context.note("Saved \(recipe.name) to \(url.path).")
        }
        try output.emit(recipe, tables: RecipeShowCommand.tables(recipe), in: context)
    }

    private func loadSteps(in context: CLIContext) throws -> (steps: [ProcessingStep], references: [RecipeReference], skipped: Int) {
        if let steps {
            let url = context.url(for: steps)
            guard let data = FileManager.default.contents(atPath: url.path) else {
                throw CLIError("Cannot read the steps file \(steps).")
            }
            if let recipes = try? RecipeFiles.decode(data, from: steps), recipes.count == 1 {
                // A recipe file's arithmetic uses its own references; keep them.
                let source = recipes[0]
                let operands = Dictionary(source.references.map { ($0.id, (name: $0.name, spectrum: $0.spectrum)) }, uniquingKeysWith: { first, _ in first })
                return Recipe.steps(from: source.steps, capturing: operands)
            }
            let plain = Recipe.steps(from: try ApplyStepsCommand.decodeSteps(data))
            return (plain.steps, [], plain.skipped)
        }
        let set = try InputSet.load([from ?? "-"], entries: entry.map { [$0] } ?? [], options: try ImportOptions.parse([]), context: context)
        let item = try set.single("recipe create --from")
        guard !item.history.isEmpty else {
            throw CLIError("\(item.name) has no processing history to make a recipe from.")
        }
        // Spectra the history combines with become references, as shown in the project.
        var operands: [UUID: (name: String, spectrum: Spectrum)] = [:]
        if let index = item.projectIndex {
            let project = set.projects[index].project
            let ids = item.history.flatMap(\.parameters.recipeOperandEntryIDs)
            if !ids.isEmpty {
                let replay = try ProjectReplay(project, entries: ids)
                for id in ids {
                    if let spectrum = replay.spectra[id], !replay.incomplete.contains(id), let entry = project.entry(id: id) {
                        operands[id] = (entry.name, spectrum)
                    }
                }
            }
        }
        // Spectra from `recipe run --spectra` and piped `process` commands carry the
        // references their history used.
        for reference in item.references where operands[reference.id] == nil {
            operands[reference.id] = (reference.name, reference.spectrum)
        }
        let uncapturable = item.history.filter { step in
            guard step.isEnabled else { return false }
            let recipeOperands = step.parameters.recipeOperandEntryIDs
            if !recipeOperands.isEmpty {
                return !recipeOperands.allSatisfy { operands[$0] != nil }
            }
            return step.parameters.needsRecipeReference || !step.parameters.operandEntryIDs.isEmpty
        }
        if !uncapturable.isEmpty {
            let kinds = uncapturable.map(\.kind.rawValue).joined(separator: ", ")
            throw CLIError(
                "Cannot create a recipe from \(item.name): \(uncapturable.count) step(s) (\(kinds)) rely on operand spectra that are missing from the input or cannot be carried by a recipe."
            )
        }
        return Recipe.steps(from: item.history, capturing: operands)
    }

    private func parseIntegration(_ text: String) throws -> RecipeIntegration {
        guard let equals = text.lastIndex(of: "="),
              let range = RangeArgument(argument: String(text[text.index(after: equals)...])) else {
            throw CLIError("--integrate \"\(text)\" should look like name=low:high, for example \"Carbonyl=1800:1650\".")
        }
        let label = text[..<equals].trimmingCharacters(in: .whitespaces)
        return RecipeIntegration(name: label.isEmpty ? Format.range(range.range) : label, range: range.range, baseline: (integrationBaseline ?? .linear).value)
    }

    /// The app's rule: "Carbonyl", then "Carbonyl 2", "Carbonyl 3"…
    static func uniqueName(_ name: String, taken: Set<String>) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Recipe" : trimmed
        guard taken.contains(base) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }
}
