import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit project evidence`: writes a scientific evidence bundle for a
/// project (evidence.json, evidence.html, checksums.json and, unless --share,
/// copies of the inputs), or checks one again with --verify.
struct ProjectEvidenceCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "evidence",
        abstract: "Write an evidence bundle for a project (inputs, histories, fits, references, completeness), or verify one.",
        discussion: """
        Lists what the project records: every stored original with its SHA-256, the \
        software and algorithm versions known, each spectrum's processing history, the \
        saved fits with their solver diagnostics (or "diagnostics unavailable" for fits \
        saved before they were recorded), references and searches, quantification \
        methods, averaged entries, turned-off steps and flagged spectra, and with \
        --run-log a recipe run's failed and flagged spectra. A completeness check gives \
        each section one state: computed, outsideValidatedDomain, notAssessed or \
        unavailable. Nothing is marked reviewed, because SpectrumKit records no review. \
        Nothing is recomputed.

        --share leaves out absolute paths, the project file, the run log and the \
        original files, and says so in the report; the hashes stay. --verify re-reads a \
        bundle and checks every file against checksums.json and every bundled input \
        against the report; add --project to check a shared bundle's inputs against a \
        project's originals. It exits with status 1 when anything changed. A matching \
        hash shows the files are unchanged, not that a result is valid, and it is not a \
        trusted timestamp.
        """
    )

    @Argument(help: "The .spectrumkit project to report on (not with --verify).")
    var project: String?

    @Option(help: "The folder to write the bundle into. Required unless --verify.")
    var output: String?

    @Flag(help: "For sharing: leave out absolute paths, the project file, the run log and the original files.")
    var share = false

    @Option(name: .customLong("run-log"), help: "A recipe run's run-log.json to include.")
    var runLog: String?

    @Option(help: "A reference library folder, to name the references the project used and give their source and license (bundled references are included).")
    var library: String?

    @Option(help: "A build identifier to record, such as a commit.")
    var build: String?

    @Flag(help: "Replace an earlier evidence bundle in the output folder (its files and inputs/ folder are removed first).")
    var force = false

    @Option(help: "Check the bundle in this folder instead of writing one.")
    var verify: String?

    @Option(name: .shortAndLong, help: "Summary format: json or table.")
    var format: OutputFormat = .json

    @Flag(help: "Indent JSON output.")
    var pretty = false

    func validate() throws {
        if verify != nil {
            // A positional project would be ignored; --project is what verification reads.
            guard project == nil, output == nil, !share, runLog == nil, library == nil, build == nil, !force else {
                throw ValidationError("--verify takes only the bundle folder, and --project to check inputs against a project.")
            }
        } else {
            guard project != nil else { throw ValidationError("Give the project, or --verify with a bundle folder.") }
            guard output != nil else { throw ValidationError("Give --output, the folder to write the bundle into.") }
            guard verifyProject == nil else { throw ValidationError("--project only applies with --verify.") }
        }
        guard format == .json || format == .table else { throw ValidationError("-f takes json or table.") }
    }

    private var summaryOutput: OutputOptions {
        var options = OutputOptions()
        options.format = format
        options.pretty = pretty
        // Set every field: an unset one cannot be read outside parsing.
        options.output = nil
        return options
    }

    func execute(in context: CLIContext) throws {
        if let verify { return try runVerify(context.url(for: verify), in: context) }
        guard let project, let output else { return }
        let url = context.url(for: project)
        let loaded = try ProjectStore.read(url)
        let json = FileManager.default.contents(atPath: url.appendingPathComponent(ProjectArchive.projectFileName).path)
        var run: EvidenceRunLogInput?
        if let runLog {
            let logURL = context.url(for: runLog)
            guard let data = FileManager.default.contents(atPath: logURL.path) else { throw CLIError("Cannot read \(logURL.path).") }
            let log: BatchRunLog
            do { log = try BatchRunLog.decode(data) } catch { throw CLIError("\(logURL.lastPathComponent) is not a run log: \(error)") }
            run = EvidenceRunLogInput(log: log, data: data, fileName: logURL.lastPathComponent, path: logURL.path)
        }
        var references: [ReferenceEntry]?
        if let library {
            let user = ReferenceLibrary.load(folder: context.url(for: library), origin: .user)
            for problem in user.problems { context.warn("\(problem.file): \(problem)") }
            references = ReferenceLibrary.merged(try ReferenceLibrary.bundled(), user).entries
        }
        let options = EvidenceOptions(
            tool: ManifestSupport.tool, build: build, disclosure: share ? .shared : .internalUse,
            projectName: url.lastPathComponent, projectPath: url.standardizedFileURL.path, projectJSON: json,
            runLog: run, library: references
        )
        let (report, files) = try EvidenceBundle.make(project: loaded, options: options)

        let folder = context.url(for: output)
        // An earlier bundle's files (its inputs/ copies above all) must not survive
        // under a new report: a shared bundle would still hold the raw data it omits.
        let fileManager = FileManager.default
        // Any other file would fail the bundle's own verification (it is not listed),
        // and --force never deletes what the bundle did not write. Finder's .DS_Store
        // is ignored here as verification ignores it.
        let ours = Self.bundlePaths(in: folder).union(files.keys.map { String($0.split(separator: "/")[0]) })
        let others = ((try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !ours.contains($0) && $0 != ".DS_Store" }.sorted()
        guard others.isEmpty else {
            throw CLIError("\(folder.path) holds files that are not part of an evidence bundle (\(others.joined(separator: ", "))). Choose an empty folder for --output.")
        }
        let previous = (Set(files.keys).union(Self.bundlePaths(in: folder)))
            .sorted().filter { fileManager.fileExists(atPath: folder.appendingPathComponent($0).path) }
        if !previous.isEmpty {
            guard force else {
                throw CLIError("\(folder.path) already holds \(previous.joined(separator: ", ")). Choose another --output, or pass --force to replace the earlier bundle.")
            }
            for path in previous {
                // Removing inputs/ also removes the copies checksums.json listed inside it.
                let url = folder.appendingPathComponent(path)
                if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
            }
        }
        for path in files.keys.sorted() {
            try FileWriting.write(files[path]!, to: folder.appendingPathComponent(path))
        }
        let summary = Summary(output: folder.path, files: files.keys.sorted(), disclosure: report.disclosure.mode, completeness: report.completeness)
        try summaryOutput.emit(summary, tables: [Self.table(report.completeness)], in: context)
    }

    /// The paths a bundle can write in `folder`: the fixed file names and the
    /// inputs folder, which holds every input copy. An old checksums.json is not
    /// trusted as a list of files to delete, so other files in the folder stay.
    static func bundlePaths(in folder: URL) -> Set<String> {
        [EvidenceReport.fileName, EvidenceBundle.htmlFileName, EvidenceBundle.checksumsFileName, EvidenceBundle.inputsDirectoryName]
    }

    struct Summary: Encodable {
        var output: String
        var files: [String]
        var disclosure: String
        var completeness: [EvidenceSection]
    }

    static func table(_ sections: [EvidenceSection]) -> TextTable {
        TextTable(header: ["Section", "State", "Notes"], numericColumns: [], rows: sections.map {
            [$0.section, $0.state.rawValue, $0.notes.joined(separator: " ")]
        })
    }

    @Option(name: .customLong("project"), help: "With --verify: a project to check the report's inputs against.")
    var verifyProject: String?

    private func runVerify(_ folder: URL, in context: CLIContext) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CLIError("\(folder.path) is not a folder.")
        }
        let files = try Self.readBundle(folder)
        let against = try verifyProject.map { try ProjectStore.read(context.url(for: $0)) }
        let result = EvidenceBundle.verify(files: files, project: against)
        let rows = result.files.map { ["file", $0.path, $0.status.rawValue] }
            + result.inputs.map { ["input (\($0.against))", $0.fileName, $0.status.rawValue] }
        try summaryOutput.emit(result, tables: [TextTable(header: ["Kind", "Name", "Status"], numericColumns: [], rows: rows)], in: context)
        for note in result.notes { context.note(note) }
        if !result.verified { throw ExitCode(1) }
    }

    /// Every regular file under `folder`, by path relative to it with "/" between
    /// components. Finder's .DS_Store files are skipped.
    static func readBundle(_ folder: URL) throws -> [String: Data] {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath().path
        var files: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(atPath: root)
        while let relative = enumerator?.nextObject() as? String {
            let full = (root as NSString).appendingPathComponent(relative)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory), !isDirectory.boolValue,
                  (relative as NSString).lastPathComponent != ".DS_Store",
                  let data = FileManager.default.contents(atPath: full) else { continue }
            files[relative] = data
        }
        return files
    }
}
