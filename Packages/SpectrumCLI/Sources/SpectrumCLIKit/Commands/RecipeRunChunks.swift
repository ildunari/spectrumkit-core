import Foundation
import SpectrumCore

// `recipe run --chunk N [--resume]`: a long run made N spectra at a time, so a
// crash or a stop loses at most one chunk and the run can carry on from its log.

extension RecipeRunCommand {
    /// What identifies each input across runs: a project entry by its project's path and id, a file
    /// spectrum by the path given on the command line and its name, numbered when
    /// one file holds two spectra of the same name.
    static func resumeKeys(_ set: InputSet) -> [String] {
        var seen: [String: Int] = [:]
        return set.items.map { item in
            // Copies of one project share entry ids, so the project's path is part of the key.
            let base: String
            if let entryID = item.entryID {
                let project = item.projectIndex.map { set.projects[$0].url.standardizedFileURL.path } ?? ""
                base = "entry:\(project)|" + entryID.uuidString.lowercased()
            } else {
                let path = item.fileIndex.flatMap { set.files[$0].path } ?? item.source?.file ?? ""
                base = "file:\(path)|\(item.name)"
            }
            // The same project or file given twice is two inputs, so each occurrence gets its own key.
            let count = seen[base, default: 0] + 1
            seen[base] = count
            return count == 1 ? base : "\(base)#\(count)"
        }
    }

    /// A hash of everything in `recipe`: steps, measurements and references.
    static func fingerprint(of recipe: Recipe) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return ExportManifest.Input(fileName: "recipe", data: try encoder.encode(recipe)).sha256
    }

    /// A hash of what the inputs hold: each file's path, bytes and import options, and each
    /// project's contents.
    static func fingerprint(of set: InputSet) throws -> String {
        var parts: [String] = []
        for file in set.files {
            let options = file.importOptions.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
            parts.append("file|\(file.path ?? "")|\(ExportManifest.Input(fileName: "input", data: file.data).sha256)|\(options)")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for project in set.projects {
            let data = try encoder.encode(project.project)
            parts.append("project|\(project.url.standardizedFileURL.path)|\(ExportManifest.Input(fileName: "project", data: data).sha256)")
        }
        return ExportManifest.Input(fileName: "inputs", data: Data(parts.joined(separator: "\n").utf8)).sha256
    }

    /// A hash of the reference library a library search ranks against: each entry's
    /// id, name and content hash, and why it could not be loaded when it could not.
    static func fingerprint(of library: BatchLibrary) -> String {
        let lines = library.entries.map { "\($0.id)|\($0.name)|\($0.contentHash)" }.sorted() + ["problem:\(library.problem ?? "")"]
        return ExportManifest.Input(fileName: "library", data: Data(lines.joined(separator: "\n").utf8)).sha256
    }

    /// The file chunk `number` of `output` is written to: "carbonyl.csv" gives
    /// "carbonyl-part-001.csv", beside it.
    static func partPath(of output: String, chunk number: Int) -> String {
        let path = output as NSString
        let ext = path.pathExtension
        let stem = (path.lastPathComponent as NSString).deletingPathExtension
        let name = String(format: "%@-part-%03d", stem, number) + (ext.isEmpty ? "" : "." + ext)
        let folder = path.deletingLastPathComponent
        return folder.isEmpty ? name : (folder as NSString).appendingPathComponent(name)
    }

    /// Runs `set` N spectra at a time. After each chunk its results go to their
    /// own part file (``partPath(of:chunk:)``), its manifest (with --manifest) beside
    /// them, and run-log.json is rewritten with the chunk added. With --resume the
    /// run log already there says which spectra ran; they are skipped.
    func runInChunks(
        of size: Int, recipe: Recipe, set: InputSet, steps: (LoadedSpectrum) -> [ProcessingStep],
        run: @escaping (LoadedSpectrum, Int?) -> (result: BatchItemResult, log: BatchItemLog),
        figures: BatchFigureWriter? = nil, library: BatchLibrary? = nil, in context: CLIContext
    ) throws {
        guard let output = target.output.output else { return }
        let folder = context.url(for: output).deletingLastPathComponent()
        let logURL = folder.appendingPathComponent(BatchRunLog.fileName)
        var record: BatchRunLog
        let keys = Self.resumeKeys(set)
        // The overrides change results, so a resume must use the same ones.
        var settings = try overrides.map { path -> String in
            guard let data = FileManager.default.contents(atPath: context.url(for: path).path) else { throw CLIError("Cannot read \(path).") }
            return "overrides:" + ExportManifest.Input(fileName: "overrides", data: data).sha256
        } ?? "overrides:none"
        // A library search gives other matches with another library, so it is part of the settings too.
        if let library { settings += "|library:" + Self.fingerprint(of: library) }
        // Inputs edited in place keep their keys but not their results, so what they contain is hashed too.
        let fingerprint = try Self.fingerprint(of: set)
        let outputName = (output as NSString).lastPathComponent
        let outputFormat = target.output.format.rawValue
        let recipeFingerprint = try Self.fingerprint(of: recipe)
        var remaining = Array(set.items.indices)
        if resume {
            guard let data = FileManager.default.contents(atPath: logURL.path) else {
                throw CLIError("--resume continues the run logged in \(BatchRunLog.fileName) beside the results, and there is none in \(folder.path).")
            }
            do { record = try BatchRunLog.decode(data) } catch {
                throw CLIError("\(BatchRunLog.fileName) could not be read (\(error)); nothing was run.")
            }
            guard record.chunkSize != nil else {
                throw CLIError("\(BatchRunLog.fileName) is from a run made without --chunk, so there is nothing to resume.")
            }
            guard record.chunkSize == size else {
                throw CLIError("\(BatchRunLog.fileName) was started with --chunk \(record.chunkSize ?? 0), not \(size); resume with the same --chunk, or write the results elsewhere.")
            }
            // Other versions may process differently, and the log names only one tool.
            guard record.tool == ManifestSupport.tool else {
                throw CLIError("\(BatchRunLog.fileName) was written by SpectrumKit \(record.tool.version), and this is \(ManifestSupport.tool.version); resume with the version that started the run, or write the results elsewhere.")
            }
            if let logged = record.outputName, logged != outputName {
                throw CLIError("The run in \(BatchRunLog.fileName) writes \(logged), not \(outputName); resume with the same --output, or write the results elsewhere.")
            }
            guard record.recipe.id == recipe.id, record.recipe.version == recipe.version else {
                throw CLIError("\(BatchRunLog.fileName) is a run of \(record.recipe.name) version \(record.recipe.version), not \(recipe.name) version \(recipe.version); resume it with that recipe, or write elsewhere.")
            }
            // Resuming with other inputs would mix two runs in one log.
            if let logged = record.inputKeys, logged.sorted() != keys.sorted() {
                let added = Swift.Set(keys).subtracting(logged).count, missing = Swift.Set(logged).subtracting(keys).count
                throw CLIError("These inputs are not the ones \(BatchRunLog.fileName) was started with (\(added) new, \(missing) missing); resume with the same inputs, or write the results elsewhere.")
            }
            if let logged = record.settings, logged != settings {
                let what = library == nil ? "other --overrides than these" : "other --overrides or another reference library than these"
                throw CLIError("The run in \(BatchRunLog.fileName) used \(what); resume with the same overrides file and reference library, or write the results elsewhere.")
            }
            if let logged = record.outputFormat, logged != outputFormat {
                throw CLIError("The run in \(BatchRunLog.fileName) writes \(logged), not \(outputFormat); resume with the same --format, or write the results elsewhere.")
            }
            if let logged = record.recipeFingerprint, logged != recipeFingerprint {
                throw CLIError("The recipe's contents have changed since \(BatchRunLog.fileName) was started (same id and version); resume with the recipe as it was, or write the results elsewhere.")
            }
            if let logged = record.inputFingerprint, logged != fingerprint {
                throw CLIError("The inputs have changed since \(BatchRunLog.fileName) was started (same names, other contents or import options); start a new run, or write the results elsewhere.")
            }
            // A chunk whose results are gone is not done, whatever the log says.
            for chunk in record.chunks {
                if let missing = chunk.outputs.first(where: { !FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }) {
                    throw CLIError("\(BatchRunLog.fileName) lists \(missing) from chunk \(chunk.number), but it is not in \(folder.path); restore it, or start a new run elsewhere.")
                }
            }
            let done = record.doneKeys
            // A spectrum cut short by a stop is run again; its old line goes.
            record.items.removeAll(where: \.stopped)
            remaining.removeAll { done.contains(keys[$0]) }
            let skipped = set.items.count - remaining.count
            context.note("Resuming: \(skipped) of \(set.items.count) spectra already ran; \(remaining.count) to go.")
            record.planned = set.items.count
        } else {
            guard !FileManager.default.fileExists(atPath: logURL.path) else {
                throw CLIError("\(folder.path) already holds \(BatchRunLog.fileName). Add --resume to continue that run, or write the results elsewhere.")
            }
            record = BatchRunLog(tool: ManifestSupport.tool, recipe: recipe, startedAt: Date(), chunkSize: size, planned: set.items.count)
        }
        record.inputKeys = keys
        record.settings = settings
        record.outputName = outputName
        record.outputFormat = outputFormat
        record.recipeFingerprint = recipeFingerprint
        record.inputFingerprint = fingerprint

        // Figure names are given out over every input in key order, not as chunks
        // run, so a resumed run names a repeated sample as the first run would have
        // and never writes over a finished chunk's figure.
        let figureStems: [String]? = figures.map { writer in
            let order = set.items.indices.sorted { keys[$0] < keys[$1] }
            let stems = writer.stems(for: order.map { set.items[$0].name })
            var byIndex = [String](repeating: "", count: set.items.count)
            for (index, stem) in zip(order, stems) { byIndex[index] = stem }
            return byIndex
        }
        let chunks = stride(from: 0, to: remaining.count, by: size).map { Array(remaining[$0 ..< min($0 + size, remaining.count)]) }
        let first = record.chunks.map(\.number).max().map { $0 + 1 } ?? 1
        var totals = (failed: 0, flagged: 0)
        for (offset, indices) in chunks.enumerated() {
            let number = first + offset
            let items = indices.map { set.items[$0] }
            let attempts: [(result: BatchItemResult, log: BatchItemLog)?] = BatchParallel.map(indices, workers: jobs) { index in
                var ran = run(set.items[index], number)
                ran.log.key = keys[index]
                return ran
            }
            // A stop leaves gaps, so each result keeps its own input's figure name.
            let stems = figureStems.map { all in zip(indices, attempts).compactMap { index, item in item == nil ? nil : all[index] } }
            let ran = attempts.compactMap { $0 }
            let results = ran.map(\.result)
            // One figure per spectrum; a chunked run holds no whole batch to overlay.
            try figures?.write(results, stems: stems, overlay: false, in: context)
            totals.failed += results.filter { $0.status == .failed }.count
            totals.flagged += results.filter { $0.status == .flagged }.count

            let part = Self.partPath(of: output, chunk: number)
            var partOutput = target.output
            partOutput.output = part
            try emitResults(results, items: items, recipe: recipe, to: partOutput, in: context)
            var outputs = [(part as NSString).lastPathComponent]

            if manifest {
                var subset = set
                subset.items = items
                // Only this chunk's files are hashed into its manifest.
                // A sample made by group steps also names its other replicates and its blanks.
                let used = Array(Swift.Set(items.flatMap { [$0.fileIndex].compactMap { $0 } + $0.groupFileIndexes })).sorted()
                let renumbered = Dictionary(uniqueKeysWithValues: used.enumerated().map { ($1, $0) })
                subset.files = used.map { set.files[$0] }
                for index in subset.items.indices {
                    subset.items[index].fileIndex = subset.items[index].fileIndex.flatMap { renumbered[$0] }
                    subset.items[index].groupFileIndexes = subset.items[index].groupFileIndexes.compactMap { renumbered[$0] }
                }
                let spectra = zip(subset.items, results).map { item, result in
                    ManifestSpectrum(item: item, steps: result.processed == nil ? item.history : item.history + steps(item), override: result.override)
                }
                let taken = try NoOverwriteWriting.existingNames(in: folder)
                try writeManifest(recipe: recipe, set: subset, spectra: spectra, kind: "recipe results, chunk \(number)", output: part, in: context)
                outputs += try NoOverwriteWriting.existingNames(in: folder).subtracting(taken).sorted()
            }

            record.items += ran.map(\.log)
            record.chunks.append(BatchRunLog.Chunk(number: number, spectra: items.count, outputs: outputs, finishedAt: Date()))
            if offset == chunks.count - 1 { record.finishedAt = Date() }
            // Written after the chunk's results, so the log never lists a spectrum
            // whose results are not on disk.
            try FileWriting.write(record.jsonData(), to: logURL)
            context.note("Chunk \(number): \(items.count) spectra, results in \(outputs[0]).")
        }
        if chunks.isEmpty {
            record.finishedAt = record.finishedAt ?? Date()
            try FileWriting.write(record.jsonData(), to: logURL)
            context.note("Every spectrum already ran; nothing was run.")
        }
        if totals.failed + totals.flagged > 0 {
            context.warn("\(totals.failed) of \(remaining.count) spectra failed and \(totals.flagged) were flagged; see their status and flags.")
        }
    }
}
