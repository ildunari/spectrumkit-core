import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit recipe …`: batch recipes (saved processing steps plus the
/// measurements to take afterwards), shared with the app's recipe library.
struct RecipeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "recipe",
        abstract: "Create, inspect and run batch recipes.",
        discussion: """
        By default recipes live in the app's library file, Recipes.json. On macOS the \
        sandboxed app keeps it in its container, ~/Library/Containers/com.ildunari.SpectrumKit/\
        Data/Library/Application Support/SpectrumKit, and this is used once the app has \
        run; before that, and on Linux, the default is SpectrumKit/Recipes.json in the \
        user's Application Support folder (~/.local/share on Linux). `recipe list \
        --show-library` prints the file in use. Use --library or SPECTRUMKIT_RECIPES to \
        point at another library file. Where a command takes a recipe, give its name, its \
        id, or the path of a recipe .json file.
        """,
        subcommands: [
            RecipeListCommand.self, RecipeShowCommand.self, RecipeCreateCommand.self,
            RecipeRunCommand.self, RecipeQualifyCommand.self, RecipeEditCommand.self, RecipeRemoveCommand.self,
        ]
    )
}

// MARK: - Library

struct RecipeLibraryOptions: ParsableArguments {
    @Option(help: "Recipe library file. Default: $SPECTRUMKIT_RECIPES, else the app's Recipes.json (see `recipe --help`).")
    var library: String?

    func url(in context: CLIContext) throws -> URL {
        if let library { return context.url(for: library) }
        if let path = ProcessInfo.processInfo.environment["SPECTRUMKIT_RECIPES"], !path.isEmpty {
            return context.url(for: path)
        }
        guard let url = RecipeLibraryLocation.defaultURL() else {
            throw CLIError("No Application Support folder was found; give --library.")
        }
        return url
    }

    func load(in context: CLIContext) throws -> (url: URL, recipes: [Recipe]) {
        let (url, contents) = try loadContents(in: context)
        return (url, contents.recipes)
    }

    /// The library, including the recipes this build could not decode (from a newer
    /// SpectrumKit, or damaged), which a save must write back unchanged.
    func loadContents(in context: CLIContext) throws -> (url: URL, contents: RecipeLibraryContents) {
        let url = try url(in: context)
        guard FileManager.default.fileExists(atPath: url.path) else { return (url, RecipeLibraryContents()) }
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw CLIError("Cannot read the recipe library \(url.path).")
        }
        return (url, try RecipeFiles.decodeLibrary(data, from: url.lastPathComponent))
    }

    /// Changes the library as one transaction (`RecipeLibraryFile.modify`): holding
    /// the lock the app also takes, it reads the file as it is now, lets `change`
    /// edit it by recipe id, and saves it, so a recipe the app or another run saved
    /// since this command started is kept. Refuses a library holding a decoded
    /// recipe with a version saved by a newer SpectrumKit: rewriting it would drop
    /// the settings and versions this build cannot read, as the app's read-only
    /// library does not. Recipes that did not decode at all are kept as they are
    /// and written back unchanged. Nothing is saved when `change` throws.
    @discardableResult
    func modify<T>(in context: CLIContext, _ change: (inout RecipeLibraryContents, URL) throws -> T) throws -> (url: URL, result: T) {
        let url = try url(in: context)
        let saved = try RecipeLibraryFile(url: url).modify(decoding: { try RecipeFiles.decodeLibrary($0, from: url.lastPathComponent) }) { contents in
            if let schema = Recipe.newestUnsupportedSchemaVersion(in: contents.recipes) {
                throw CLIError("\(url.path) was saved by a newer SpectrumKit (recipe schema \(schema); this build reads up to \(RecipeSnapshot.currentSchemaVersion)). It was not changed; use that SpectrumKit, or --library to save into another file.")
            }
            return try change(&contents, url)
        }
        return (url, saved.result)
    }

    /// Finds a recipe by file path, id, exact name, then case-insensitive name.
    func resolve(_ reference: String, in context: CLIContext) throws -> Recipe {
        let fileURL = context.url(for: reference)
        if reference.lowercased().hasSuffix(".json"), FileManager.default.fileExists(atPath: fileURL.path) {
            guard let data = FileManager.default.contents(atPath: fileURL.path) else {
                throw CLIError("Cannot read the recipe file \(reference).")
            }
            let recipes = try RecipeFiles.decode(data, from: reference)
            guard recipes.count == 1 else {
                throw CLIError("\(reference) holds \(recipes.count) recipes; give one recipe's file, or use --library \(reference) with a name.")
            }
            return recipes[0]
        }
        let (url, contents) = try loadContents(in: context)
        return try resolve(reference, in: contents, at: url)
    }

    /// Resolve against a captured library, including inside its modification lock.
    /// Names never choose one arbitrary entry when several candidates match.
    func resolve(_ reference: String, in contents: RecipeLibraryContents, at url: URL) throws -> Recipe {
        let recipes = contents.recipes
        // Unreadable entries still reserve their identities. An exact future or
        // damaged recipe must not fall through to another readable spelling.
        func unique(_ candidates: [Recipe], unreadable: [UnreadableRecipe]) throws -> Recipe? {
            guard candidates.count + unreadable.count <= 1 else {
                let choices = candidates.map { "\($0.name) (\($0.id.uuidString))" }
                    + unreadable.map { "\($0.name ?? "Unnamed recipe") (\($0.id?.uuidString ?? "no ID"), unreadable)" }
                throw CLIError("Recipe \"\(reference)\" is ambiguous in \(url.path): \(choices.joined(separator: ", ")). Give a recipe id. Nothing was changed.")
            }
            if let unreadable = unreadable.first {
                let why = unreadable.newerSchemaVersion.map { "it was saved by a newer SpectrumKit (recipe schema \($0); this build reads up to \(RecipeSnapshot.currentSchemaVersion))" }
                    ?? "it is damaged or was saved by a newer SpectrumKit (\(unreadable.reason))"
                throw CLIError("Recipe \"\(reference)\" in \(url.path) cannot be read here: \(why).")
            }
            return candidates.first
        }
        if let id = UUID(uuidString: reference), let recipe = try unique(
            recipes.filter { $0.id == id }, unreadable: contents.unreadable.filter { $0.id == id }
        ) { return recipe }
        if let recipe = try unique(
            recipes.filter { $0.name == reference }, unreadable: contents.unreadable.filter { $0.name == reference }
        ) { return recipe }
        if let recipe = try unique(
            recipes.filter { $0.name.caseInsensitiveCompare(reference) == .orderedSame },
            unreadable: contents.unreadable.filter { $0.name?.caseInsensitiveCompare(reference) == .orderedSame }
        ) { return recipe }
        let names = recipes.map(\.name).joined(separator: ", ")
        throw CLIError("No recipe \"\(reference)\" in \(url.path)." + (names.isEmpty ? " The library is empty." : " Recipes: \(names)."))
    }
}

/// Reading and writing recipe JSON the way the app's `RecipeLibrary` does: a plain
/// `JSONEncoder` (dates as seconds since 2001), pretty-printed, sorted keys.
enum RecipeFiles {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }

    /// One recipe or a list of them, with dates written by the app or by `--format json`.
    /// Refuses a file holding a recipe this build cannot decode.
    static func decode(_ data: Data, from name: String) throws -> [Recipe] {
        let contents = try decodeLibrary(data, from: name)
        if let summary = contents.unreadableSummary { throw CLIError("\(name): \(summary)") }
        return contents.recipes
    }

    /// A library file (or one recipe), where a recipe that does not decode fails
    /// alone: it is returned in ``RecipeLibraryContents/unreadable`` rather than
    /// making the whole library unreadable.
    static func decodeLibrary(_ data: Data, from name: String) throws -> RecipeLibraryContents {
        var best: RecipeLibraryContents?
        for decoder in [JSONDecoder(), JSONOutput.decoder()] {
            if let contents = try? RecipeLibraryContents(decoding: data, using: decoder) {
                if contents.unreadable.isEmpty { return contents }
                if best == nil || contents.recipes.count > best!.recipes.count { best = contents }
            }
            if let one = try? decoder.decode(Recipe.self, from: data) { return RecipeLibraryContents(recipes: [one]) }
        }
        // A list in which some recipes need a newer build or are damaged.
        if let best, !best.recipes.isEmpty || best.unreadable.contains(where: { $0.name != nil }) { return best }
        throw CLIError("\(name) is not a recipe file (JSON written by the app's recipe library or `spectrumkit recipe`).")
    }

}

// MARK: - list, show, remove

struct RecipeSummary: Encodable {
    var id: UUID
    var name: String
    var version: Int
    var steps: [String]
    var peaks: Bool
    var integrations: [String]
    var fits: [String]
    var bands: Bool
    var quantifies: [String]
    var updated: Date?

    init(_ recipe: Recipe) {
        id = recipe.id
        name = recipe.name
        version = recipe.version
        steps = recipe.activeSteps.map(\.kind.rawValue)
        peaks = recipe.analysis.peaks != nil
        integrations = recipe.analysis.integrations.map(\.name)
        fits = recipe.analysis.fits.map(\.name)
        bands = recipe.analysis.bandAssignment != nil
        quantifies = recipe.analysis.quantifications.map(\.label)
        updated = recipe.revisions.last?.date
    }

    static func table(_ summaries: [RecipeSummary]) -> TextTable {
        TextTable(
            header: ["Name", "Version", "Steps", "Peaks", "Integrations", "Fits", "Bands", "Quantifies", "Updated", "ID"],
            numericColumns: [1], rows: summaries.map {
                [
                    $0.name, String($0.version), $0.steps.joined(separator: " > "), $0.peaks ? "yes" : "no",
                    $0.integrations.joined(separator: "; "), $0.fits.joined(separator: "; "), $0.bands ? "yes" : "no",
                    $0.quantifies.joined(separator: "; "),
                    $0.updated.map { ISO8601DateFormatter().string(from: $0) } ?? "", $0.id.uuidString,
                ]
            }
        )
    }
}

struct RecipeListCommand: ContextCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List the recipes in the library.")

    @OptionGroup var library: RecipeLibraryOptions
    @OptionGroup var output: OutputOptions

    @Flag(name: .customLong("show-library"), help: "Print only the path of the library file in use.")
    var showLibrary = false

    func execute(in context: CLIContext) throws {
        // The path comes first so it still prints when the library will not decode.
        if showLibrary {
            try output.emit(try library.url(in: context).path + "\n", in: context)
            return
        }
        let (url, contents) = try library.loadContents(in: context)
        if let summary = contents.unreadableSummary { context.warn(summary) }
        let recipes = contents.recipes
        let summaries = recipes.map(RecipeSummary.init)
        var table = RecipeSummary.table(summaries)
        table.title = "Library: \(url.path)"
        try output.emit(summaries, tables: [table], in: context)
    }
}

struct RecipeShowCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Print one recipe: its steps, measurements and versions.",
        discussion: "JSON output is the full recipe, which `recipe run` and `recipe create --steps` accept back."
    )

    @Argument(help: "Recipe name, id, or .json file.")
    var recipe: String

    @OptionGroup var library: RecipeLibraryOptions
    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let recipe = try library.resolve(recipe, in: context)
        try output.emit(recipe, tables: Self.tables(recipe), in: context)
    }

    static func tables(_ recipe: Recipe) -> [TextTable] {
        let steps = TextTable(
            title: "\(recipe.name), version \(recipe.version)",
            header: ["#", "Step", "Enabled"],
            numericColumns: [0], rows: recipe.steps.enumerated().map { [String($0 + 1), $1.kind.rawValue, $1.isEnabled ? "yes" : "no"] }
        )
        var measurements: [[String]] = []
        for (index, line) in (recipe.analysis.grouping?.descriptions ?? []).enumerated() {
            measurements.append(["Group step \(index + 1)", line])
        }
        if let peaks = recipe.analysis.peaks {
            let direction = peaks.direction.map { $0 == .maxima ? "maxima" : "minima" } ?? "auto"
            measurements.append(["Peaks", "\(direction), prominence \(Format.number(peaks.prominencePercent))% of span, distance \(Format.number(peaks.minimumDistance))"])
        }
        for integration in recipe.analysis.integrations {
            measurements.append([integration.name, "integrate \(Format.range(integration.range)), \(integration.baseline == .zero ? "zero" : "linear") baseline"])
        }
        for fit in recipe.analysis.fits {
            measurements.append([fit.name, Self.describe(fit)])
        }
        if let bands = recipe.analysis.bandAssignment {
            var setting = "assign bands, keep matches at \(Format.number(bands.threshold * 100))% confidence or more"
            if let peaks = bands.peaks {
                setting += ", prominence \(Format.number(peaks.prominencePercent))% of span, distance \(Format.number(peaks.minimumDistance)) cm-1"
            }
            measurements.append(["Bands", setting])
        }
        for quantification in recipe.analysis.quantifications {
            let method = quantification.method
            let kind = if case .pls = method.model { "PLS" } else { "calibration line" }
            measurements.append([quantification.label, "predict with \(method.name) version \(method.version) (\(kind))"])
        }
        if let search = recipe.analysis.librarySearch {
            measurements.append(["Library search", "best \(search.hitCount) matches by \(search.options.method.identifier), flag a best match below \(Format.number(search.weakScore))"])
        }
        let revisions = TextTable(
            title: "Versions",
            header: ["Version", "Date", "Steps", "Note"],
            numericColumns: [0, 2], rows: recipe.revisions.map {
                [String($0.version), ISO8601DateFormatter().string(from: $0.date), String($0.stepCount), $0.note]
            }
        )
        return [steps, TextTable(title: "Measurements", header: ["Name", "Setting"], numericColumns: [], rows: measurements), revisions]
    }

    /// "fit 1580–1720, up to 8 gaussian peaks from picked peaks, linear baseline".
    static func describe(_ fit: RecipeFit) -> String {
        var text = "fit \(Format.range(fit.range)), "
        switch fit.seeding {
        case let .automatic(maximumCount, prominencePercent):
            text += "up to \(maximumCount) \(fit.model == .pseudoVoigt ? "pseudo-voigt" : fit.model.rawValue) peaks from picked peaks"
            if let prominencePercent { text += " (prominence \(Format.number(prominencePercent))% of span)" }
        case let .template(components):
            text += "\(components.count) template peak(s)"
        }
        text += ", \(fit.baseline.rawValue) baseline"
        if let direction = fit.direction { text += ", \(direction.rawValue)" }
        return text
    }
}

struct RecipeRemoveCommand: ContextCommand {
    static let configuration = CommandConfiguration(commandName: "remove", abstract: "Delete a recipe from the library.")

    @Argument(help: "Recipe name or id.")
    var recipe: String

    @OptionGroup var library: RecipeLibraryOptions

    func execute(in context: CLIContext) throws {
        let isFile = recipe.lowercased().hasSuffix(".json") && FileManager.default.fileExists(atPath: context.url(for: recipe).path)
        let fileTarget = isFile ? try library.resolve(recipe, in: context) : nil
        // Resolve under the same lock that protects the removal, so a name made
        // ambiguous by a concurrent save cannot delete an arbitrary recipe.
        let (url, target) = try library.modify(in: context) { contents, url in
            if let fileTarget, !contents.recipes.contains(where: { $0.id == fileTarget.id }) {
                throw CLIError("\(recipe) is a recipe file, not a library recipe; delete the file instead.")
            }
            let target = try library.resolve(fileTarget?.id.uuidString ?? recipe, in: contents, at: url)
            contents.recipes.removeAll { $0.id == target.id }
            return target
        }
        context.note("Removed \(target.name) from \(url.path).")
    }
}
