import Foundation
import SpectrumCore

// `recipe run` with a recipe that has group steps or a library search: the
// inputs are put together into samples before the run, and the reference library
// is loaded once for all of them.

extension RecipeRunCommand {
    /// Replaces the inputs with the recipe's group units: each sample's replicates
    /// averaged and the batch's blank subtracted, as one spectrum that carries the
    /// group steps in its history and the spectra they used as references. Blanks
    /// are taken out of the inputs. Returns each unit by the id of its spectrum;
    /// empty for a recipe without group steps.
    static func applyGrouping(of recipe: Recipe, to set: inout InputSet, in context: CLIContext) throws -> [UUID: BatchGroupInput] {
        guard let grouping = recipe.analysis.grouping, !grouping.isEmpty else { return [:] }
        guard set.projects.isEmpty else {
            throw CLIError("\(recipe.name) has group steps (\(grouping.descriptions.joined(separator: "; "))), which work on spectrum files. In a project, average spectra with `spectrumkit project average` and run a recipe without group steps.")
        }
        // Ids of their own: the same file given twice holds the same spectrum ids.
        let ids = set.items.map { _ in UUID() }
        let members = zip(ids, set.items).map { id, item in
            let path = item.fileIndex.flatMap { set.files[$0].path }
            return BatchGroupMember(id: id, name: item.name, folder: path.map { ($0 as NSString).deletingLastPathComponent })
        }
        let plan: BatchGroupPlan
        do {
            plan = try BatchGroupPlan.make(grouping, members: members)
        } catch {
            throw CLIError(ErrorMessages.describe(error))
        }
        guard !plan.units.isEmpty else {
            throw CLIError("Every input is a blank, so there is nothing left to run \(recipe.name) on.")
        }
        let spectra = Dictionary(uniqueKeysWithValues: zip(ids, set.items.map(\.spectrum)))
        let names = Dictionary(uniqueKeysWithValues: zip(ids, set.items.map(\.name)))
        let position = Dictionary(uniqueKeysWithValues: zip(ids, set.items.indices))
        var units: [UUID: BatchGroupInput] = [:]
        var items: [LoadedSpectrum] = []
        for input in plan.inputs(grouping, spectra: spectra, names: names) {
            guard let index = position[input.unit.id] else { continue }
            var item = set.items[index]
            item.spectrum = input.spectrum
            let others = input.unit.memberIDs.dropFirst() + input.unit.blankIDs
            item.groupFileIndexes = others.compactMap { position[$0].flatMap { set.items[$0].fileIndex } }
            if input.failure == nil {
                item.history += input.steps
                item.references += input.references
            } else {
                // Named for the sample even though it holds one replicate: the row fails.
                item.spectrum.name = input.unit.name
            }
            units[item.spectrum.id] = input
            items.append(item)
        }
        set.items = items
        let averaged = plan.units.filter { $0.memberIDs.count > 1 }
        var parts = ["\(members.count) spectra make \(plan.units.count) sample(s)"]
        if grouping.replicates != nil { parts.append("\(averaged.count) averaged from replicates") }
        if grouping.blank != nil { parts.append("\(plan.blankIDs.count) blank(s) subtracted and left out") }
        context.note("Group steps: " + parts.joined(separator: ", ") + ".")
        return units
    }

    /// The reference library the recipe's library search uses, or nil when the
    /// recipe does not search. A library that cannot be read is reported once here
    /// and flagged on every spectrum.
    static func batchLibrary(for recipe: Recipe, options: BatchReferenceOptions, in context: CLIContext) -> BatchLibrary? {
        guard recipe.analysis.librarySearch != nil else { return nil }
        do {
            let folder = try options.folder(in: context)
            let user = ReferenceLibrary.load(folder: folder, origin: .user)
            let library = options.noBundled ? user : ReferenceLibrary.merged(try ReferenceLibrary.bundled(), user)
            for problem in library.problems { context.warn("\(problem.file): \(problem)") }
            return BatchLibrary(entries: library.entries)
        } catch {
            let message = ErrorMessages.describe(error)
            context.warn("The reference library could not be read: \(message)")
            return BatchLibrary(entries: [], problem: message)
        }
    }
}
