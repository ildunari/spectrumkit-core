import ArgumentParser
import Foundation
import SpectrumCore

// MARK: - run

struct RecipeRunCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run a recipe on every input spectrum and report the results.",
        discussion: """
        Prints one result per spectrum: status (ok, flagged or failed), flags, peaks, \
        integrations, fits and likely band groups. CSV and TSV match the app's batch export. --spectra prints the \
        processed spectra instead, for piping. --in-place adds the recipe's steps to \
        the selected entries of the input projects and saves them; it saves nothing if \
        any spectrum fails. --add-to PROJECT adds the input files' spectra that did not \
        fail to that project, in a new folder named for the recipe and its version, each \
        with the recipe's steps in its history (the app's batch "Add to Project"). \
        --manifest writes manifest.json next to the --output file: the SpectrumKit \
        version, the date, each input's SHA-256, each spectrum's processing steps, \
        the recipe with all its settings, and the file written. --log writes \
        run-log.json there too: each spectrum's steps with their times and \
        outcomes, stage timings, notes, warnings and flags. --chunk N runs N \
        spectra at a time and writes each chunk's results (NAME-part-001.csv and \
        so on) and run-log.json as it goes; --resume continues such a run from its \
        run log, skipping the spectra it already ran.
        """
    )

    @Argument(help: "Recipe name, id, or .json file.")
    var recipe: String

    @OptionGroup var target: StepTargetOptions

    @Flag(help: "Print the processed spectra instead of the results table.")
    var spectra = false

    @Option(name: .customLong("recipe-version"), help: "Run this earlier saved version of the recipe instead of the current one.")
    var recipeVersion: Int?

    @Option(help: "JSON file of per-spectrum overrides, keyed by spectrum name or entry id (see docs/cli.md).")
    var overrides: String?

    @Option(name: .customLong("add-to"), help: "Add the spectra that did not fail to this .spectrumkit project, in a folder named for the recipe.")
    var addTo: String?

    @Flag(help: "Also write manifest.json next to the --output file, a reproducibility record of the inputs, recipe and steps.")
    var manifest = false

    @Flag(help: "Also write run-log.json next to the --output file: each spectrum's steps, timings, warnings and flags.")
    var log = false

    @Option(help: "Run this many spectra at a time, writing each chunk's results and run-log.json beside --output as it finishes.")
    var chunk: Int?

    @Flag(help: "With --chunk, continue the run whose run-log.json is beside --output, skipping the spectra it already ran.")
    var resume = false

    @Option(help: "Spectra to run at the same time. Default: one per processor core. Results are the same whatever the number.")
    var jobs: Int?

    @OptionGroup var library: RecipeLibraryOptions

    @OptionGroup var referenceLibrary: BatchReferenceOptions

    @OptionGroup(title: "Figures")
    var figures: BatchFigureOptions

    func validate() throws {
        if let jobs, jobs < 1 { throw ValidationError("--jobs must be 1 or more.") }
        if let chunk, chunk < 1 { throw ValidationError("--chunk must be 1 or more.") }
        if resume && chunk == nil { throw ValidationError("--resume continues a run made with --chunk; give --chunk too.") }
    }

    /// The recipe as saved at `version`, or as it is now when no version is given.
    /// Either way, a version saved by a newer SpectrumKit is refused here with a
    /// clear message (``RecipeRunner`` would otherwise fail every spectrum).
    static func pick(_ version: Int?, of recipe: Recipe) throws -> Recipe {
        let version = version ?? recipe.version
        if let old = recipe.atVersion(version) { return old }
        if let revision = recipe.revisions.first(where: { $0.version == version }) {
            if let schema = revision.schemaVersion, schema > RecipeSnapshot.currentSchemaVersion {
                throw CLIError("Version \(version) of \(recipe.name) was saved by a newer SpectrumKit (recipe schema \(schema); this build reads up to \(RecipeSnapshot.currentSchemaVersion)), so it cannot be run here.")
            }
            throw CLIError("Version \(version) of \(recipe.name) was saved before recipe versions kept their settings, so it cannot be run again.")
        }
        throw CLIError("\(recipe.name) has no version \(version); it is at version \(recipe.version).")
    }

    /// Removes project entries that are `recipe`'s own references, filed by an
    /// earlier --in-place run, from the inputs. Returns how many were removed.
    static func removeFiledReferences(of recipe: Recipe, from set: inout InputSet) -> Int {
        let filed: [Int: Set<UUID>] = Dictionary(uniqueKeysWithValues: set.projects.indices.map { index in
            var copy = set.projects[index].project
            return (index, Set(copy.addReferences(of: recipe).values))
        })
        let before = set.items.count
        set.items.removeAll { item in
            guard let index = item.projectIndex, let id = item.entryID else { return false }
            return filed[index]?.contains(id) == true
        }
        return before - set.items.count
    }

    func execute(in context: CLIContext) throws {
        let recipe = try Self.pick(recipeVersion, of: library.resolve(recipe, in: context))
        if manifest, target.output.output == nil || target.output.output == "-" {
            throw CLIError("--manifest is written next to the results, so it needs --output FILE.")
        }
        if manifest, let output = target.output.output,
           (output as NSString).lastPathComponent.lowercased() == ExportManifest.fileName {
            // Case-insensitive, as macOS file systems usually are.
            throw CLIError("--output \(output) would be replaced by \(ExportManifest.fileName); give the results another name.")
        }
        if log || chunk != nil {
            let option = chunk != nil ? "--chunk" : "--log"
            guard let output = target.output.output, output != "-" else {
                throw CLIError("\(option) writes \(BatchRunLog.fileName) next to the results, so it needs --output FILE.")
            }
            if (output as NSString).lastPathComponent.lowercased().hasPrefix("run-log") {
                throw CLIError("--output \(output) could be taken for the run log; give the results another name.")
            }
        }
        if chunk != nil {
            if spectra || target.inPlace || addTo != nil {
                throw CLIError("--chunk writes results tables; it does not go with --spectra, --in-place or --add-to.")
            }
        }
        var set = try target.input.load(in: context)
        if addTo != nil {
            guard !target.inPlace else { throw CLIError("Use --in-place or --add-to, not both.") }
            guard set.projects.isEmpty else {
                throw CLIError("--add-to adds spectrum files; these spectra are already in a project (use --in-place to process them there).")
            }
        }
        if target.inPlace {
            guard set.files.isEmpty, !set.projects.isEmpty else {
                throw CLIError("--in-place needs .spectrumkit project inputs only; files have no history to save into.")
            }
        }

        // The recipe's own references, filed into a project by an earlier --in-place
        // run, are not targets: the recipe would subtract a reference from itself.
        let left = Self.removeFiledReferences(of: recipe, from: &set)
        if left > 0 {
            context.warn("Left out \(left) spectrum(s) that are this recipe's own references.")
        }
        guard !set.items.isEmpty else { throw CLIError("Every input is one of the recipe's references; there is nothing to run it on.") }

        // Group steps: replicates averaged and the batch's blank subtracted, before
        // anything else looks at the inputs.
        if recipe.analysis.grouping != nil, addTo != nil {
            throw CLIError("\(recipe.name) has group steps, and --add-to adds each input file as it is. Use --spectra to save the combined spectra instead.")
        }
        let units = try Self.applyGrouping(of: recipe, to: &set, in: context)
        let referenceEntries = Self.batchLibrary(for: recipe, options: referenceLibrary, in: context)
        let figureWriter = try figures.writer(in: context)

        // Loaded once for the whole batch, not once per spectrum.
        let catalog = RecipeRunner.catalog(for: recipe)
        let overrideMap = try overrides.map { try RecipeOverrideFile.load($0, recipe: recipe, in: context) } ?? [:]
        // Keys match a spectrum's name, its file's name, or its entry id, ignoring case.
        var lowered: [String: RecipeOverride] = [:]
        for key in overrideMap.keys.sorted() {
            guard lowered.updateValue(overrideMap[key]!, forKey: key.lowercased()) == nil else {
                throw CLIError("The overrides have two keys that differ only in case (\(key)); keys ignore case, so keep one.")
            }
        }
        func keys(_ item: LoadedSpectrum) -> [String] {
            [item.name, item.source?.file, item.entryID?.uuidString].compactMap { $0?.lowercased() }
        }
        for key in overrideMap.keys.sorted() {
            let matching = set.items.filter { keys($0).contains(key.lowercased()) }
            if matching.isEmpty {
                context.warn("The overrides name \(key), which is not among the inputs; it was not used.")
            } else if matching.count > 1 {
                // Applying one override to several spectra by accident changes their numbers quietly.
                throw CLIError("The override \(key) matches \(matching.count) inputs; key it by entry id (`spectrumkit project list` shows them) or give the spectra distinct names.")
            }
        }
        for item in set.items {
            let named = Set(keys(item).filter { lowered[$0] != nil })
            if named.count > 1 {
                throw CLIError("\(item.name) has more than one override (\(named.sorted().joined(separator: ", "))); keep one.")
            }
        }
        func override(for item: LoadedSpectrum) -> RecipeOverride? {
            keys(item).lazy.compactMap { lowered[$0] }.first
        }
        /// The steps a spectrum ran with: the recipe's, or its override's.
        func effectiveSteps(_ item: LoadedSpectrum) -> [ProcessingStep] {
            (try? override(for: item)?.apply(to: recipe).get().steps) ?? recipe.activeSteps
        }
        func run(_ item: LoadedSpectrum, chunk: Int? = nil) -> (result: BatchItemResult, log: BatchItemLog) {
            RecipeRunner.runLogged(
                recipe, on: item.spectrum, measured: set.measured(item), inputPreprocessing: QuantifyPreprocessing.contract(item),
                name: item.name, id: item.entryID, override: override(for: item), catalog: catalog,
                library: referenceEntries, group: units[item.spectrum.id],
                entryID: item.entryID, sourceFile: item.source?.file, chunk: chunk
            )
        }
        if let chunk {
            try runInChunks(of: chunk, recipe: recipe, set: set, steps: effectiveSteps, run: run, figures: figureWriter, library: referenceEntries, in: context)
            return
        }
        let startedAt = Date()
        // Each spectrum's run reads only what it is given, so they go side by side;
        // the results come back in the inputs' order.
        let ranWithLogs = BatchParallel.map(set.items, workers: jobs) { run($0) }.compactMap { $0 }
        let results = ranWithLogs.map(\.result)
        try figureWriter?.write(results, overlay: true, in: context)
        if log, let output = target.output.output {
            let record = BatchRunLog(tool: ManifestSupport.tool, recipe: recipe, startedAt: startedAt, finishedAt: Date(),
                                     planned: set.items.count, items: ranWithLogs.map(\.log))
            let name = try record.write(into: context.url(for: output).deletingLastPathComponent())
            context.note("Wrote the run log to \(name).")
        }
        let failed = results.filter { $0.status == .failed }
        let flagged = results.filter { $0.status == .flagged }.count
        if flagged + failed.count > 0 {
            context.warn("\(failed.count) of \(results.count) spectra failed and \(flagged) were flagged; see their status and flags.")
        }

        if target.inPlace {
            guard failed.isEmpty else {
                throw CLIError("Nothing was saved: \(failed.count) spectrum(s) failed (\(failed.map(\.name).joined(separator: ", "))).")
            }
            for index in set.projects.indices {
                var project = set.projects[index].project
                // Arithmetic on the recipe's references needs them as entries.
                let referenceIDs = project.addReferences(of: recipe)
                let selected = set.items.filter { $0.projectIndex == index }
                for item in selected {
                    // A reference the recipe subtracts is never a target: it would subtract itself.
                    guard let id = item.entryID, !Set(referenceIDs.values).contains(id),
                          let entryIndex = project.entries.firstIndex(where: { $0.id == id }) else { continue }
                    for step in effectiveSteps(item) {
                        project.entries[entryIndex].appendStep(ProcessingStep(parameters: step.parameters.replacingOperands(referenceIDs)))
                    }
                }
                try ProjectStore.write(project, to: set.projects[index].url)
                set.projects[index].project = project
            }
        }

        if let addTo {
            let url = context.url(for: addTo)
            var project = try ProjectStore.read(url)
            // As the app's batch: spectra are matched by id, so two files of the same
            // name are each added; failed spectra are left out.
            let accepted = zip(set.items, results).filter { $0.1.status != .failed }.map(\.0)
            guard !accepted.isEmpty else { throw CLIError("Every spectrum failed; nothing was added to \(url.lastPathComponent).") }
            let referenceIDs = project.addReferences(of: recipe)
            let folder = ProjectFolder(name: "\(recipe.name) v\(recipe.version)")
            project.folders.append(folder)
            let added = ProjectStore.add(set.files, to: &project, folderID: folder.id, keep: Set(accepted.map(\.spectrum.id)))
            let itemsByID = Dictionary(accepted.map { ($0.spectrum.id, $0) }, uniquingKeysWith: { first, _ in first })
            for entry in added {
                guard let item = itemsByID[entry.spectrum.id],
                      let index = project.entries.firstIndex(where: { $0.id == entry.id }) else { continue }
                for step in effectiveSteps(item) {
                    project.entries[index].appendStep(ProcessingStep(parameters: step.parameters.replacingOperands(referenceIDs)))
                }
            }
            try ProjectStore.write(project, to: url)
            context.note("Added \(added.count) spectrum(s) to \(url.lastPathComponent) in the folder \"\(folder.name)\".")
        }

        if spectra {
            var processed: [LoadedSpectrum] = []
            var ran: [ManifestSpectrum] = []
            for (item, result) in zip(set.items, results) {
                guard let spectrum = result.processed else { continue }
                var updated = item
                updated.spectrum = spectrum
                var steps = effectiveSteps(item)
                // The references these steps subtract, merge or correct against travel with the spectrum,
                // so `recipe create --from` can keep those steps.
                let used = Set(steps.flatMap(\.parameters.recipeOperandEntryIDs))
                var renamed: [UUID: UUID] = [:]
                var remapped: [ExportManifest.RecipeRecord.Reference] = []
                for reference in recipe.references where used.contains(reference.id) {
                    guard let carried = updated.references.first(where: { $0.id == reference.id }) else {
                        // Another recipe's reference may already use this name.
                        let name = updated.references.freeName(reference.name)
                        updated.references.append(name == reference.name ? reference : RecipeReference(id: reference.id, name: name, spectrum: reference.spectrum, origin: reference.origin, addedDate: reference.addedDate))
                        continue
                    }
                    // Same id with other data (an older recipe version ran first): the new
                    // steps get their own copy, so earlier steps keep the data they used.
                    guard carried.fingerprint != reference.fingerprint else { continue }
                    let copy = RecipeReference(name: updated.references.freeName(reference.name), spectrum: reference.spectrum, origin: reference.origin, addedDate: reference.addedDate)
                    renamed[reference.id] = copy.id
                    // The manifest's recipe lists the reference under its recipe id;
                    // the steps name the copy, so the copy is recorded with the spectrum.
                    remapped.append(ExportManifest.RecipeRecord.Reference(copy, originalID: reference.id))
                    updated.references.append(copy)
                }
                if !renamed.isEmpty {
                    for index in steps.indices { steps[index].parameters = steps[index].parameters.replacingOperands(renamed) }
                }
                updated.history += steps
                // A run that changed nothing (an analysis-only recipe, or an override that
                // skips every step) keeps the spread the input already had.
                updated.replicates = steps.contains(where: \.isEnabled)
                    ? Self.replicates(of: item.spectrum, steps: steps, result: spectrum, references: updated.references)
                    : item.currentReplicates
                processed.append(updated)
                ran.append(ManifestSpectrum(item: updated, steps: updated.history, override: override(for: updated), remappedReferences: remapped))
            }
            guard !processed.isEmpty else { throw CLIError("Every spectrum failed; there is nothing to print.") }
            try target.output.emitSpectra(processed, in: context)
            try writeManifest(recipe: recipe, set: set, spectra: ran, kind: "recipe spectra", in: context)
            return
        }

        try emitResults(results, items: set.items, recipe: recipe, to: target.output, in: context)
        let ran = zip(set.items, results).map { item, result in
            ManifestSpectrum(item: item, steps: result.processed == nil ? item.history : item.history + effectiveSteps(item), override: result.override)
        }
        try writeManifest(recipe: recipe, set: set, spectra: ran, kind: "recipe results", in: context)
    }

    /// One spectrum as a recipe run's manifest records it.
    struct ManifestSpectrum {
        var item: LoadedSpectrum
        /// The steps it ran with, after any it already had.
        var steps: [ProcessingStep]
        var override: RecipeOverride?
        /// Recipe references the steps use under a new id (`--spectra`, when the
        /// spectrum already carried an older copy with the recipe's id).
        var remappedReferences: [ExportManifest.RecipeRecord.Reference] = []
    }

    /// With --manifest, manifest.json in the --output file's folder: the inputs,
    /// each spectrum with the steps it ran, its override, its input and any reference
    /// it carries under a new id, the recipe and the output.
    func writeManifest(recipe: Recipe, set: InputSet, spectra: [ManifestSpectrum], kind: String, output: String? = nil, in context: CLIContext) throws {
        guard manifest, let output = output ?? target.output.output else { return }
        let url = context.url(for: output)
        let records = spectra.map { ran in
            ExportManifest.SpectrumRecord(
                name: ran.item.name, entryID: ran.item.entryID, sourceFile: ran.item.source?.file, history: ran.steps,
                override: ran.override, remappedReferences: ran.remappedReferences
            )
        }
        let provenance = ManifestSupport.Snapshot(set)
        let record = ExportManifest(
            tool: ManifestSupport.tool, exportedAt: Date(), kind: "\(kind) (\(target.output.format.rawValue))",
            inputs: provenance.inputs,
            spectra: provenance.linked(records, items: spectra.map(\.item)) + provenance.operandRecords,
            recipe: recipe,
            outputs: [url.lastPathComponent]
        )
        // An earlier run's manifest in the same folder is kept; this one gets a number.
        let folder = url.deletingLastPathComponent()
        // The name is claimed with an exclusive create, so another run's manifest
        // written since the folder was listed is not replaced either.
        _ = try NoOverwriteWriting.writeManifest(record.jsonData(), into: folder, taken: NoOverwriteWriting.existingNames(in: folder))
    }
}

extension RecipeRunCommand {
    /// The replicates behind a recipe whose last step averages the spectrum with its
    /// references: the spectrum as it was before that step plus the references, so
    /// `figure` can shade the band. Nil for other recipes, or when the statistics' mean
    /// is not the spectrum the recipe produced (a step was skipped on the way).
    static func replicates(of input: Spectrum, steps: [ProcessingStep], result: Spectrum, references: [RecipeReference]) -> ReplicateSpectrumStatistics? {
        guard let average = ReplicateSpectrumStatistics.averageStep(in: steps) else { return nil }
        let operands = Dictionary(references.map { ($0.id, $0.spectrum) }, uniquingKeysWith: { first, _ in first })
        let applier = ProcessingStepApplier()
        guard let before = try? steps[..<average.index].filter(\.isEnabled).reduce(input, { try applier.apply($1, to: $0, operands: operands) }) else { return nil }
        var replicates = [before]
        for id in average.parameters.operandEntryIDs {
            guard let spectrum = operands[id] else { return nil }
            replicates.append(spectrum)
        }
        guard var statistics = try? ReplicateSpectrumStatistics(replicates),
              statistics.mean.xValues == result.xValues,
              zip(statistics.mean.yValues, result.yValues).allSatisfy({ abs($0 - $1) <= 1e-9 * max(1, abs($1)) }) else { return nil }
        statistics.mean = result
        return statistics
    }
}
