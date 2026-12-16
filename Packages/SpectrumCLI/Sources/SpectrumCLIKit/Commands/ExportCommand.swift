import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit export`: every spectrum to its own file in a folder (the app's
/// File > Export > Export Each Spectrum…).
struct ExportCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Write each spectrum to its own file in a folder: CSV, TSV, JCAMP-DX or Excel (XLSX).",
        discussion: """
        Inputs are spectrum files, folders of them, projects (every entry, or those \
        named with --entry) or spectra JSON. Each spectrum is written processed (as \
        the app plots it) or, with --original, as imported. --name-template names the \
        files: {name} is the spectrum's name, {index} its position (zero-padded), \
        {source} the file it came from. Names are made safe for any file system and \
        never overwrite each other or a file already in the folder (the second \
        "Sample.csv" becomes "Sample 2.csv") unless --overwrite is given. --manifest \
        also writes manifest.json: the SpectrumKit version, the date, each input's \
        SHA-256 and how it was read (reader, options, import notes), each spectrum's \
        processing steps and the input it came from (or, for an average, what it was \
        made from) and the files written. Prints the paths written.
        """
    )

    @OptionGroup var input: InputOptions

    @Flag(help: "Export every spectrum in the inputs (the default without --entry).")
    var all = false

    @Option(help: "The folder to write into; created if missing.")
    var to: String

    @Option(name: .shortAndLong, help: "csv, tsv, jcamp (JCAMP-DX .jdx) or xlsx (Excel).")
    var format: FormatArgument = .csv

    @Option(name: .customLong("name-template"), help: "File name without extension, from {name}, {index} and {source}.")
    var nameTemplate: String = SpectrumBatchExport.Options.defaultTemplate

    @Flag(help: "Write the data as imported, without the processing steps.")
    var original = false

    @Option(name: .customLong("export-y-unit"), help: "Convert y between absorbance and transmittance. Rejects unconvertible units or %T <= 0.")
    var exportYUnit: YUnitArgument?

    @Flag(help: "Also write manifest.json, a reproducibility record of the inputs, steps and files.")
    var manifest = false

    @Flag(help: "Replace files of the same name in the folder instead of numbering the new ones.")
    var overwrite = false

    enum FormatArgument: String, ExpressibleByArgument, CaseIterable {
        case csv, tsv, jcamp, xlsx

        init?(argument: String) {
            switch argument.lowercased() {
            case "jcamp", "jcamp-dx", "jdx", "dx": self = .jcamp
            case "excel": self = .xlsx
            default: self.init(rawValue: argument.lowercased())
            }
        }

        var format: SpectrumBatchExport.Format {
            switch self {
            case .csv: .csv
            case .tsv: .tsv
            case .jcamp: .jcamp
            case .xlsx: .xlsx
            }
        }
    }

    func execute(in context: CLIContext) throws {
        if all && !input.entries.isEmpty {
            throw CLIError("Use --all or --entry, not both.")
        }
        let paths = try FolderInputs.expand(input.paths(in: context), in: context)
        let set = try InputSet.load(
            paths, entries: input.entries, options: input.importOptions,
            context: context, mode: original ? .original : .processed
        )
        let items = try set.items.map { item -> SpectrumBatchExport.Item in
            let baseSpectrum: Spectrum
            let history: [ProcessingStep]
            if original {
                if item.projectIndex == nil, !item.history.isEmpty {
                    context.warn("\(item.name) came as spectra JSON, which holds the processed values, so it is written as given.")
                }
                baseSpectrum = set.measured(item)
                history = []
            } else {
                baseSpectrum = item.spectrum
                history = item.history
            }
            let exportedSpectrum: Spectrum
            if let target = exportYUnit?.unit {
                do {
                    exportedSpectrum = try baseSpectrum.converted(to: target)
                } catch {
                    throw CLIError("\(item.name): \(ErrorMessages.describe(error))")
                }
            } else {
                exportedSpectrum = baseSpectrum
            }
            return SpectrumBatchExport.Item(spectrum: exportedSpectrum, history: history, sourceFileName: item.source?.file)
        }

        let folder = context.url(for: to)
        var existing: Set<String> = []
        if !overwrite {
            do {
                existing = try NoOverwriteWriting.existingNames(in: folder)
            } catch {
                throw CLIError("Cannot list \(folder.path) to keep the files already in it: \(ErrorMessages.describe(error))")
            }
        }
        // An earlier export's manifest is kept; this one gets a number, and no
        // spectrum file takes that name.
        let taken = manifest && !overwrite ? existing.union([ExportManifest.fileName(avoiding: existing)]) : existing
        let options = SpectrumBatchExport.Options(
            format: format.format, nameTemplate: nameTemplate, yUnit: exportYUnit?.unit,
            nonPositiveTransmittance: .fail
        )
        let files: [String]
        do {
            files = try SpectrumBatchExport.writeFiles(items, options: options, into: folder, taken: taken, overwrite: overwrite)
        } catch {
            throw CLIError(ErrorMessages.describe(error))
        }
        var written = files.map { folder.appendingPathComponent($0).path }

        if manifest {
            let provenance = ManifestSupport.Snapshot(set, includingOperands: !original)
            let exported = zip(set.items, files).map { item, file in
                ExportManifest.SpectrumRecord(
                    name: item.name, entryID: item.entryID, sourceFile: item.source?.file,
                    // Spectra JSON holds processed values only, so --original cannot undo them.
                    data: original && (item.projectIndex != nil || item.history.isEmpty) ? "original" : "processed",
                    history: original && item.projectIndex != nil ? [] : item.history,
                    outputFile: file, exportYUnit: exportYUnit?.unit
                )
            }
            let records = provenance.linked(exported, items: set.items)
                + provenance.operandRecords
            let record = ExportManifest(
                tool: ManifestSupport.tool, exportedAt: Date(), kind: "spectra (\(format.rawValue))",
                inputs: provenance.inputs, spectra: records, outputs: files
            )
            if overwrite {
                let url = folder.appendingPathComponent(ExportManifest.fileName)
                try FileWriting.write(record.jsonData(), to: url)
                written.append(url.path)
            } else {
                let name = try NoOverwriteWriting.writeManifest(record.jsonData(), into: folder, taken: existing.union(files))
                written.append(folder.appendingPathComponent(name).path)
            }
        }
        context.write(written.joined(separator: "\n") + "\n")
    }
}

/// Folders given as inputs: the spectrum files under them, found recursively by
/// `ImportFolderWalker` (the app's open panel and drop target use the same walk),
/// sorted by path. Projects (.spectrumkit folders) are kept as they are.
enum FolderInputs {
    /// One pass over all inputs: a file reached through two folders (`runs` and
    /// `runs/day1`) or given directly is read once, and the folder cap counts every
    /// folder together, as in the app.
    static func expand(_ paths: [String], in context: CLIContext,
                       limit: Int = ImportFolderWalker.defaultLimit) throws -> [String] {
        var seen: Set<String> = []        // every file taken, named or found
        var fromFolders: Set<String> = [] // files found by walking a folder
        var remaining = limit
        var truncated = false
        var result: [String] = []
        for path in paths {
            guard path != "-" else { result.append(path); continue }
            let url = context.url(for: path)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  !ProjectStore.isProject(url) else {
                // A file a folder already gave is not read again; naming a file
                // twice on purpose (`similarity a.csv a.csv`) still works.
                let file = key(url)
                if !fromFolders.contains(file) { seen.insert(file); result.append(path) }
                continue
            }
            let expansion = ImportFolderWalker.expand([url], limit: .max, additionalExtensions: ["json"])
            // JSON found in a folder counts only when it is a spectra document, so an
            // export folder's manifest or a recipe run log is skipped, not decoded.
            let candidates = expansion.files.filter(isSpectrumFile)
            if candidates.isEmpty {
                throw CLIError("\(path) holds no spectrum files. \(ImportFolderExpansion(emptyFolders: [url], limit: limit).notices.joined(separator: " "))")
            }
            let fresh = candidates.filter { !seen.contains(key($0)) }
            let kept = fresh.prefix(remaining)
            if fresh.count > kept.count || expansion.truncated { truncated = true }
            remaining -= kept.count
            // Joined to the folder as given, so a manifest records "in/s1.csv" rather
            // than the full path of the working folder.
            let folder = key(url)
            let root = folder.hasSuffix("/") ? folder : folder + "/"
            for file in kept {
                let filePath = key(file)
                seen.insert(filePath)
                fromFolders.insert(filePath)
                result.append(filePath.hasPrefix(root)
                    ? (path as NSString).appendingPathComponent(String(filePath.dropFirst(root.count)))
                    : file.path)
            }
        }
        if truncated {
            context.warn(ImportFolderExpansion(truncated: true, limit: limit).notices.joined(separator: " "))
        }
        return result
    }

    private static func isSpectrumFile(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "json" else { return true }
        guard let data = try? Data(contentsOf: url) else { return false }
        return (try? SpectraDocument.decode(data)) != nil
    }

    /// One spelling per file: links resolved, so /var and /private/var agree.
    private static func key(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
