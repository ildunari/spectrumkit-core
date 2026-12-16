import ArgumentParser
import Foundation
import SpectrumCore

/// The spectra a command works on: files, `-` for standard input, or project
/// packages (their entries, processed).
struct InputOptions: ParsableArguments {
    @Argument(help: "Spectrum files, `-` for standard input, or .spectrumkit projects.")
    var inputs: [String] = []

    @Option(name: .customLong("entry"), help: "Project spectrum to use, by name or id (repeatable). Default: all.")
    var entries: [String] = []

    @OptionGroup(title: "Reading files")
    var importOptions: ImportOptions

    /// With no arguments and data waiting on a pipe, read standard input.
    func paths(in context: CLIContext) -> [String] {
        inputs.isEmpty ? ["-"] : inputs
    }

    func load(in context: CLIContext) throws -> InputSet {
        try InputSet.load(paths(in: context), entries: entries, options: importOptions, context: context)
    }
}

/// A project given as input, kept so a command can save changes back to it.
struct LoadedProject {
    var url: URL
    var project: Project
    var name: String { url.lastPathComponent }
}

struct InputSet {
    var items: [LoadedSpectrum] = []
    var files: [DecodedFile] = []
    var projects: [LoadedProject] = []

    /// `item` as measured: a project spectrum as imported, before its history; a
    /// file spectrum as read. The quality checks run on this.
    func measured(_ item: LoadedSpectrum) -> Spectrum {
        guard let projectIndex = item.projectIndex, let entryID = item.entryID,
              let entry = projects[projectIndex].project.entries.first(where: { $0.id == entryID }) else { return item.spectrum }
        return entry.spectrum
    }

    enum LoadMode {
        case processed
        /// Read measured project arrays without replaying histories or operands.
        case original
    }

    /// `view` draws each project input as its plot view of that place, id or name
    /// shows it (`Project.showingPlotView`): without --entry, only the spectra shown there.
    static func load(
        _ paths: [String], entries: [String], options: ImportOptions,
        context: CLIContext, mode: LoadMode = .processed, view: String? = nil
    ) throws -> InputSet {
        var set = InputSet()
        // Folders become the spectrum files under them (recursively), in path order.
        let expanded = try FolderInputs.expand(paths, in: context)
        // Spectrum files are read and decoded side by side, one per core; they are
        // added below in the order given, and the first one that fails, in that
        // order, is the error reported.
        let decodedFiles = BatchParallel.map(expanded) { path -> Result<DecodedFile, any Error>? in
            let url = context.url(for: path)
            guard path != "-", !ProjectStore.isProject(url) else { return nil }
            guard let data = FileManager.default.contents(atPath: url.path) else {
                return .failure(CLIError("Cannot read \(path): no such file, or it is not readable."))
            }
            return Result { try decode(data, fileName: url.lastPathComponent, options: options) }
        }
        for (index, path) in expanded.enumerated() {
            if path == "-" {
                let data = context.standardInput()
                guard !data.isEmpty else {
                    throw CLIError("No input: give a file, a project, or pipe data into standard input.")
                }
                set.add(try decode(data, fileName: "stdin", options: options), path: path, options: options)
                continue
            }
            let url = context.url(for: path)
            if ProjectStore.isProject(url) {
                var project = try ProjectStore.read(url)
                if let view {
                    project = project.showingPlotView(try PlotViewListing.viewID(view, in: project, projectName: url.lastPathComponent))
                }
                let loaded = LoadedProject(url: url, project: project)
                var selected = try ProjectStore.select(entries, in: project, projectName: loaded.name)
                if view != nil, entries.isEmpty {
                    selected = selected.filter(\.isVisible)
                    guard !selected.isEmpty else {
                        throw CLIError("Plot view \"\(view ?? "")\" of \(loaded.name) shows no spectra. Give them with --entry.")
                    }
                }
                // Only the selected entries (and those they use) are replayed, so a
                // broken entry elsewhere in the project does not stop the command.
                let replay: ProjectReplay?
                switch mode {
                case .processed: replay = try ProjectReplay(project, entries: selected.map(\.id))
                case .original: replay = nil
                }
                replay?.warn(in: context)
                let sources = Dictionary(project.sourceFiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for entry in selected {
                    let source = entry.sourceFileID.flatMap { sources[$0] }.map {
                        SourceRecord(file: $0.fileName, format: $0.format.rawValue, metadata: $0.metadata)
                    }
                    set.items.append(LoadedSpectrum(
                        spectrum: replay?.spectra[entry.id] ?? entry.spectrum,
                        source: source,
                        history: replay?.appliedHistory(of: entry) ?? [],
                        entryID: entry.id,
                        references: replay?.carriedReferences(of: entry, in: project) ?? [],
                        projectIndex: set.projects.count,
                        replicates: replay?.replicates(of: entry),
                        annotationXTransform: replay?.xTransforms[entry.id],
                        initialXUnit: entry.spectrum.xUnit,
                        initialYUnit: entry.spectrum.yUnit
                    ))
                }
                set.projects.append(loaded)
                continue
            }
            guard let decoded = decodedFiles[index] ?? nil else {
                throw CLIError("Cannot read \(path): no such file, or it is not readable.")
            }
            set.add(try decoded.get(), path: path, options: options)
        }
        if view != nil && set.projects.isEmpty {
            throw CLIError("--view only applies to .spectrumkit project inputs.")
        }
        if !entries.isEmpty && set.projects.isEmpty {
            throw CLIError("--entry only applies to .spectrumkit project inputs.")
        }
        guard !set.items.isEmpty else { throw CLIError("The inputs hold no spectra.") }
        return set
    }

    /// Adds a file read from `path` and its spectra, each knowing which file it came
    /// from (``LoadedSpectrum/fileIndex``), so the manifest can link them.
    private mutating func add(_ decoded: DecodedFile, path: String, options: ImportOptions) {
        var file = decoded
        file.path = path
        file.importOptions = options.requested(for: file.importer)
        let index = files.count
        files.append(file)
        items += file.items.map { item in
            var item = item
            item.fileIndex = index
            return item
        }
    }

    private static func decode(_ data: Data, fileName: String, options: ImportOptions) throws -> DecodedFile {
        do {
            return try options.decode(data, fileName: fileName)
        } catch {
            throw CLIError("\(fileName): \(ErrorMessages.describe(error))")
        }
    }

    /// The single spectrum a command needs, or an error naming how many there were.
    func single(_ what: String) throws -> LoadedSpectrum {
        guard items.count == 1 else {
            let hint: String
            if !projects.isEmpty {
                hint = "Use --entry to pick one from the project."
            } else if files.count == 1, files[0].importer == .csv {
                hint = "Use --y-column to pick one column."
            } else {
                hint = "Pass a single spectrum input."
            }
            throw CLIError("\(what) takes one spectrum; the inputs hold \(items.count). \(hint)")
        }
        return items[0]
    }
}
