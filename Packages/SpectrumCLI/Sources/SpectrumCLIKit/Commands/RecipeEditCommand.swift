import ArgumentParser
import Foundation
import SpectrumCore

/// `recipe edit`: change a saved recipe's quantification stages, as the batch
/// sheet's Quantification section does (Add Method, Use Version N, Remove),
/// remove all its processing steps (the Steps section's Remove All Steps), or set
/// its group steps and library search. Each edit is saved as a new recipe version
/// with a note.
struct RecipeEditCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "edit",
        abstract: "Add, update or remove a recipe's quantification stages, or remove all its steps; saves a new recipe version.",
        discussion: """
        --quantify takes a method as `recipe create --quantify` does (a method file, \
        project.spectrumkit:NAME or project.spectrumkit:NAME@VERSION). A method the \
        recipe already uses is replaced by the version given, in place; any other is \
        added. --remove-quantify takes the column name (the analyte, or the method's \
        name). --clear-steps removes every processing step, keeping the \
        measurements, stages and references; earlier versions keep their steps. \
        --group-replicates, --subtract-blank and --library-search set those stages \
        (see `recipe create --help`); --no-group-replicates, --no-subtract-blank and \
        --no-library-search remove them. \
        Example, moving a recipe to the newest version of its PEG method:

          spectrumkit recipe edit Carbonyl --quantify Lab.spectrumkit:PEG
        """
    )

    @Argument(help: "Recipe name or id, or a recipe .json file (edited in place).")
    var recipe: String

    @Option(name: .customLong("quantify"), help: "A method to add, or a new version of one the recipe uses (repeatable).")
    var quantify: [String] = []

    @Option(name: .customLong("remove-quantify"), help: "A quantification to remove, by analyte or method name (repeatable).")
    var removeQuantify: [String] = []

    @Flag(name: .customLong("clear-steps"), help: "Remove every processing step; measurements, stages and references stay.")
    var clearSteps = false

    @OptionGroup(title: "Group steps and library search")
    var groups: RecipeGroupOptions

    @Flag(name: .customLong("no-group-replicates"), help: "Stop averaging replicates.")
    var noGroupReplicates = false

    @Flag(name: .customLong("no-subtract-blank"), help: "Stop subtracting the batch's blank.")
    var noSubtractBlank = false

    @Flag(name: .customLong("no-library-search"), help: "Stop searching the reference library.")
    var noLibrarySearch = false

    @Option(help: "Note for the new version. Default: what changed.")
    var note: String?

    @OptionGroup var library: RecipeLibraryOptions
    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let changesGroups = groups.isSet || noGroupReplicates || noSubtractBlank || noLibrarySearch
        guard !quantify.isEmpty || !removeQuantify.isEmpty || clearSteps || changesGroups else {
            throw CLIError("Give --quantify, --remove-quantify, --clear-steps, or a group step or library search option.")
        }
        if noGroupReplicates && groups.groupReplicates != nil { throw CLIError("Use --group-replicates or --no-group-replicates, not both.") }
        if noSubtractBlank && groups.subtractBlank != nil { throw CLIError("Use --subtract-blank or --no-subtract-blank, not both.") }
        if noLibrarySearch && groups.librarySearch { throw CLIError("Use --library-search or --no-library-search, not both.") }
        // A recipe file is edited where it is; a name or id edits the library.
        let fileURL = context.url(for: recipe)
        let isFile = recipe.lowercased().hasSuffix(".json") && FileManager.default.fileExists(atPath: fileURL.path)
        var target = try library.resolve(recipe, in: context)
        let original = target
        // Saving rewrites every version, so one from a newer SpectrumKit would lose
        // the settings this build cannot read.
        if let schema = target.newestUnsupportedSchemaVersion {
            throw CLIError("A version of \(target.name) was saved by a newer SpectrumKit (recipe schema \(schema); this build reads up to \(RecipeSnapshot.currentSchemaVersion)). It was not changed.")
        }
        var changes: [String] = []
        if clearSteps {
            if target.steps.isEmpty {
                context.warn("\(target.name) has no steps to remove.")
            } else {
                changes.append(target.steps.count == 1 ? "Removed the step" : "Removed all \(target.steps.count) steps")
                target.steps = []
            }
        }
        var quantifications = target.analysis.quantifications
        for name in removeQuantify {
            // The column name is unique in a recipe, so it wins; a method name must
            // name exactly one stage.
            let byMethod = quantifications.indices.filter { quantifications[$0].method.name.caseInsensitiveCompare(name) == .orderedSame }
            guard let index = quantifications.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })
                ?? (byMethod.count == 1 ? byMethod.first : nil) else {
                if byMethod.count > 1 {
                    let columns = byMethod.map { quantifications[$0].name }.joined(separator: ", ")
                    throw CLIError("\"\(name)\" is the method of \(byMethod.count) quantifications (\(columns)); remove one by its analyte. Nothing was saved.")
                }
                let known = quantifications.map(\.name).joined(separator: ", ")
                throw CLIError("\(target.name) has no quantification \"\(name)\" (it has \(known.isEmpty ? "none" : known)).")
            }
            changes.append("Removed quantification \(quantifications[index].name)")
            quantifications.remove(at: index)
        }
        for text in quantify {
            let method = try RecipeStageOptions.method(from: text, in: context)
            if let index = quantifications.firstIndex(where: { $0.method.id == method.id }) {
                let old = quantifications[index].method
                guard old != method else {
                    context.warn("\(target.name) already uses \(method.name) version \(method.version).")
                    continue
                }
                quantifications[index].method = method
                changes.append("\(method.name) version \(method.version)")
            } else {
                quantifications.append(RecipeQuantification(method: method))
                changes.append("Added quantification \(RecipeQuantification(method: method).name)")
            }
        }
        // Columns and replicate rows are named after the analyte, so two with one
        // name could not be told apart.
        var seen: Set<String> = []
        for quantification in quantifications where !seen.insert(quantification.name.lowercased()).inserted {
            throw CLIError("Two methods would measure \"\(quantification.name)\"; a recipe can predict each analyte once. Nothing was saved.")
        }
        var grouping = target.analysis.grouping ?? RecipeGrouping()
        if let rule = groups.replicateRule { grouping.replicates = rule }
        if let rule = groups.blankRule { grouping.blank = rule }
        if noGroupReplicates { grouping.replicates = nil }
        if noSubtractBlank { grouping.blank = nil }
        try RecipeGroupOptions.check(grouping)
        if grouping != (target.analysis.grouping ?? RecipeGrouping()) {
            changes.append(grouping.isEmpty ? "Removed the group steps" : "Group steps: " + grouping.descriptions.joined(separator: ", "))
            target.analysis.grouping = grouping.isEmpty ? nil : grouping
        }
        let search = noLibrarySearch ? nil : groups.search ?? target.analysis.librarySearch
        if search != target.analysis.librarySearch {
            changes.append(search == nil ? "Removed the library search" : "Library search, best \(search?.hitCount ?? 0) matches")
            target.analysis.librarySearch = search
        }
        guard !changes.isEmpty else {
            try output.emit(target, tables: RecipeShowCommand.tables(target), in: context)
            return
        }
        target.analysis.quantifications = quantifications
        target.commitRevision(note: note ?? changes.joined(separator: "; "))
        if isFile {
            try FileWriting.write(RecipeFiles.encode(target), to: fileURL)
        } else {
            // Only this recipe is replaced, in the library as it is when saved, so
            // other recipes saved meanwhile (by the app, say) are kept.
            let edited = target
            try library.modify(in: context) { contents, url in
                let current = try library.resolve(recipe, in: contents, at: url)
                guard current == original,
                      let index = contents.recipes.firstIndex(where: { $0.id == edited.id }) else {
                    throw CLIError("\(original.name) changed while it was being edited. Nothing was saved; run the edit again.")
                }
                contents.recipes[index] = edited
            }
        }
        context.note("Saved \(target.name) version \(target.version): \(changes.joined(separator: "; ")).")
        try output.emit(target, tables: RecipeShowCommand.tables(target), in: context)
    }
}
