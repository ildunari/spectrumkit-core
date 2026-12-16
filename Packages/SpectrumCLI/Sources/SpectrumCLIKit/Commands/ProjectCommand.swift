import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit project`: create and edit `.spectrumkit` project documents.
struct ProjectCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "project",
        abstract: "Create, inspect and edit SpectrumKit project documents (.spectrumkit).",
        discussion: """
        Every other command also reads projects: give the .spectrumkit folder as an \
        input and pick spectra with --entry. `process … --in-place` adds steps to a \
        project's history; `peaks`, `fit` and `bands` take --save.
        """,
        subcommands: [
            ProjectCreateCommand.self,
            ProjectAddCommand.self,
            ProjectListCommand.self,
            ProjectRemoveStepCommand.self,
            ProjectStepOffCommand.self,
            ProjectStepOnCommand.self,
            ProjectEditStepCommand.self,
            ProjectRenameCommand.self,
            ProjectRemoveCommand.self,
            ProjectSortCommand.self,
            ProjectReverseCommand.self,
            ProjectMoveCommand.self,
            ProjectFlagCommand.self,
            ProjectAverageCommand.self,
            ProjectTagCommand.self,
            ProjectStyleCommand.self,
            ProjectPlotShapeCommand.self,
            ProjectOffsetsCommand.self,
            ProjectViewsCommand.self,
            ProjectExportCommand.self,
            ProjectStructureCommand.self,
            ProjectExportOriginalCommand.self,
            ProjectEvidenceCommand.self,
        ]
    )
}

struct ProjectCreateCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Create a project from spectrum files, storing the original files inside it."
    )

    @Argument(help: "The .spectrumkit project to create.")
    var project: String

    @Argument(help: "Spectrum files to import (or `-`). May be empty.")
    var files: [String] = []

    @Flag(help: "Replace the project if it already exists.")
    var force = false

    @OptionGroup(title: "Reading files")
    var importOptions: ImportOptions

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let url = Self.projectURL(context.url(for: project))
        if FileManager.default.fileExists(atPath: url.path) && !force {
            throw CLIError("\(url.lastPathComponent) already exists. Use `project add` to add spectra, or --force to replace it.")
        }
        var newProject = Project()
        let decoded = files.isEmpty ? [] : try Self.loadSpectrumFiles(files, options: importOptions, context: context)
        ProjectStore.add(decoded, to: &newProject)
        try ProjectStore.write(newProject, to: url)
        try ProjectListCommand.emit(newProject, url: url, entry: nil, output: output, context: context)
    }

    /// Loads spectrum files for `project create` / `project add`, refusing any
    /// `.spectrumkit` project bundle instead of silently dropping it.
    static func loadSpectrumFiles(_ files: [String], options: ImportOptions, context: CLIContext) throws -> [DecodedFile] {
        for path in files where path != "-" {
            let url = context.url(for: path)
            if ProjectStore.isProject(url) {
                throw CLIError("\(url.lastPathComponent) is a .spectrumkit project, not a spectrum file. Export its spectra first (for example with `spectrumkit export --original`) to add them to another project.")
            }
        }
        let loaded = try InputSet.load(files, entries: [], options: options, context: context)
        if let bundled = loaded.projects.first {
            throw CLIError("\(bundled.name) is a .spectrumkit project, not a spectrum file. Export its spectra first (for example with `spectrumkit export --original`) to add them to another project.")
        }
        return loaded.files
    }

    /// Adds the `.spectrumkit` extension when the name has none, as the app would.
    static func projectURL(_ url: URL) -> URL {
        url.pathExtension.isEmpty ? url.appendingPathExtension(ProjectStore.fileExtension) : url
    }
}

struct ProjectAddCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Import spectrum files into an existing project."
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Argument(help: "Spectrum files to import (or `-`).")
    var files: [String]

    @OptionGroup(title: "Reading files")
    var importOptions: ImportOptions

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        var existing = try ProjectStore.read(url)
        let decoded = try ProjectCreateCommand.loadSpectrumFiles(files, options: importOptions, context: context)
        ProjectStore.add(decoded, to: &existing)
        try ProjectStore.write(existing, to: url)
        try ProjectListCommand.emit(existing, url: url, entry: nil, output: output, context: context)
    }
}

struct ProjectListCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List a project's spectra, or one spectrum's history and results with --entry."
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "Show this spectrum in detail (name or id).")
    var entry: String?

    @OptionGroup var output: OutputOptions

    struct EntryRow: Encodable {
        var id: UUID
        var name: String
        var file: String?
        /// The sidebar folder the spectrum is filed in, if any.
        var folder: String?
        var pointCount: Int
        var xUnit: XUnit
        var yUnit: YUnit
        var steps: Int
        var historyRevision: Int
        var isVisible: Bool
        var isFlagged: Bool
        var tags: [String]
        var peakLists: Int
        var fits: Int
        var assignments: Int
    }

    struct Summary: Encodable {
        var project: String
        var formatVersion: Int
        var entries: [EntryRow]
        var sourceFiles: [SourceFile]
        var structures: Int
    }

    struct Detail: Encodable {
        var entry: EntryRow
        var history: [ProcessingStep]
        var peakLists: [PeakList]
        var fitResults: [FitResult]
        var assignments: [BandAssignment]
    }

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        try Self.emit(try ProjectStore.read(url), url: url, entry: entry, output: output, context: context)
    }

    static func row(_ entry: SpectrumEntry, in project: Project) -> EntryRow {
        let file = entry.sourceFileID.flatMap { id in project.sourceFiles.first { $0.id == id }?.fileName }
        let folder = entry.folderID.flatMap { id in project.folders.first { $0.id == id }?.name }
        return EntryRow(
            id: entry.id, name: entry.name, file: file, folder: folder, pointCount: entry.spectrum.pointCount,
            xUnit: entry.spectrum.xUnit, yUnit: entry.spectrum.yUnit, steps: entry.history.count,
            historyRevision: entry.historyRevision, isVisible: entry.isVisible, isFlagged: entry.isFlagged,
            tags: entry.tags, peakLists: project.peakLists.filter { $0.entryID == entry.id }.count,
            fits: project.fitResults.filter { $0.entryID == entry.id }.count,
            assignments: project.assignments.filter(entry.owns).count
        )
    }

    static func emit(_ project: Project, url: URL, entry reference: String?, output: OutputOptions, context: CLIContext) throws {
        if let reference {
            let entry = try ProjectStore.entry(reference, in: project, projectName: url.lastPathComponent)
            let detail = Detail(
                entry: row(entry, in: project),
                history: entry.history,
                peakLists: project.peakLists.filter { $0.entryID == entry.id },
                fitResults: project.fitResults.filter { $0.entryID == entry.id },
                assignments: project.assignments.filter(entry.owns)
            )
            let table = TextTable(
                title: "\(entry.name) (\(entry.id.uuidString)), \(entry.spectrum.pointCount) points",
                header: ["Step", "Kind", "Enabled"],
                numericColumns: [0], rows: entry.history.enumerated().map { ["\($0 + 1)", $1.kind.rawValue, $1.isEnabled ? "yes" : "no"] }
            )
            try output.emit(detail, tables: [table], in: context)
            return
        }
        let summary = Summary(
            project: url.lastPathComponent, formatVersion: project.formatVersion,
            entries: project.entries.map { row($0, in: project) },
            sourceFiles: project.sourceFiles, structures: project.structures.count
        )
        let table = TextTable(
            title: url.lastPathComponent,
            header: ["Spectrum", "Id", "File", "Folder", "Points", "Steps", "Peak lists", "Fits", "Labels", "Flagged", "Tags"],
            numericColumns: [4, 5, 6, 7, 8], rows: summary.entries.map {
                [
                    $0.name, String($0.id.uuidString.prefix(8)), $0.file ?? "", $0.folder ?? "", "\($0.pointCount)", "\($0.steps)",
                    "\($0.peakLists)", "\($0.fits)", "\($0.assignments)", $0.isFlagged ? "yes" : "",
                    $0.tags.joined(separator: ", "),
                ]
            }
        )
        try output.emit(summary, tables: [table], in: context)
    }
}

struct ProjectRemoveStepCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "remove-step",
        abstract: "Remove a processing step from a spectrum's history (the last one by default)."
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The spectrum, by name or id.")
    var entry: String

    @Option(help: "1-based step number. Default: the last step.")
    var step: Int?

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let target = try ProjectStore.entry(entry, in: loaded, projectName: url.lastPathComponent)
        guard let index = loaded.entries.firstIndex(where: { $0.id == target.id }) else { return }
        let history = loaded.entries[index].history
        guard !history.isEmpty else { throw CLIError("\(target.name) has no processing steps.") }
        let number = step ?? history.count
        guard (1...history.count).contains(number) else {
            throw CLIError("\(target.name) has \(history.count) step(s); there is no step \(number).")
        }
        loaded.entries[index].removeStep(id: history[number - 1].id)
        try ProjectStore.write(loaded, to: url)
        try ProjectListCommand.emit(loaded, url: url, entry: target.id.uuidString, output: output, context: context)
    }
}

struct ProjectRenameCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "rename",
        abstract: "Rename a spectrum in a project."
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The spectrum, by name or id.")
    var entry: String

    @Option(help: "The new name.")
    var to: String

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let target = try ProjectStore.entry(entry, in: loaded, projectName: url.lastPathComponent)
        guard let index = loaded.entries.firstIndex(where: { $0.id == target.id }) else { return }
        loaded.entries[index].rename(to: to)
        try ProjectStore.write(loaded, to: url)
        try ProjectListCommand.emit(loaded, url: url, entry: nil, output: output, context: context)
    }
}
