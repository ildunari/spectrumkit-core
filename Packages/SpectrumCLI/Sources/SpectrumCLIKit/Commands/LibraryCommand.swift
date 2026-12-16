import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit library …`: the reference library of known spectra, shared with
/// the app.
struct LibraryCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "library",
        abstract: "List, add and search reference spectra.",
        discussion: """
        The library is the spectra bundled with SpectrumKit (openly licensed, read-only) \
        plus your own, one JSON file per reference in a folder. On macOS the sandboxed \
        app keeps that folder in its container, ~/Library/Containers/com.ildunari.SpectrumKit/\
        Data/Library/Application Support/SpectrumKit/References, and this is used once the \
        app has run; before that, and on Linux, the default is SpectrumKit/References in \
        the user's Application Support folder (~/.local/share on Linux). `library list \
        --show-library` prints the folder in use. Use --library or SPECTRUMKIT_REFERENCES \
        to point at another folder.
        """,
        subcommands: [
            LibraryListCommand.self, LibraryShowCommand.self, LibraryAddCommand.self,
            LibraryRemoveCommand.self, LibrarySearchCommand.self, LibraryCompareCommand.self, LibraryCheckCommand.self,
        ]
    )
}

// MARK: - Location

struct ReferenceLibraryOptions: ParsableArguments {
    @Option(help: "Folder of your reference entries. Default: $SPECTRUMKIT_REFERENCES, else the app's References folder (see `library --help`).")
    var library: String?

    @Flag(name: .customLong("no-bundled"), help: "Leave out the references bundled with SpectrumKit.")
    var noBundled = false

    func folder(in context: CLIContext) throws -> URL {
        if let library { return context.url(for: library) }
        if let path = ProcessInfo.processInfo.environment["SPECTRUMKIT_REFERENCES"], !path.isEmpty {
            return context.url(for: path)
        }
        guard let url = ReferenceLibraryLocation.defaultURL() else {
            throw CLIError("No Application Support folder was found; give --library.")
        }
        return url
    }

    /// Bundled entries (unless `--no-bundled`) plus the user's folder. Files that
    /// could not be read are reported on stderr and left out.
    func load(in context: CLIContext) throws -> (folder: URL, library: ReferenceLibrary) {
        let folder = try folder(in: context)
        let user = ReferenceLibrary.load(folder: folder, origin: .user)
        let library = noBundled ? user : ReferenceLibrary.merged(try ReferenceLibrary.bundled(), user)
        for problem in library.problems {
            context.warn("\(problem.file): \(problem)")
        }
        return (folder, library)
    }

    func resolve(_ reference: String, in context: CLIContext) throws -> ReferenceEntry {
        let (folder, library) = try load(in: context)
        if let entry = library.resolve(reference) { return entry }
        throw CLIError("No reference \"\(reference)\" in the library (\(folder.path)\(noBundled ? "" : " and the bundled references")). `spectrumkit library list` shows them.")
    }
}

// MARK: - list, show

struct ReferenceSummary: Encodable {
    var id: String
    var name: String
    var category: ReferenceCategory
    var origin: ReferenceOrigin
    var smiles: String?
    var license: String?
    var source: String
    var points: Int
    var range: ClosedRange<Double>

    init(_ entry: ReferenceEntry) {
        id = entry.id
        name = entry.name
        category = entry.category
        origin = entry.provenance.origin
        smiles = entry.smiles
        license = entry.provenance.license
        source = entry.provenance.source
        points = entry.spectrum.pointCount
        range = entry.spectrum.xRange
    }

    static func table(_ rows: [ReferenceSummary]) -> TextTable {
        TextTable(
            header: ["Name", "Category", "Origin", "License", "Points", "Range", "ID"],
            numericColumns: [4], rows: rows.map {
                [$0.name, $0.category.rawValue, $0.origin.rawValue, $0.license ?? "", String($0.points), Format.range($0.range), $0.id]
            }
        )
    }
}

struct LibraryListCommand: ContextCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List the references in the library.")

    @OptionGroup var library: ReferenceLibraryOptions

    @Option(help: "Only references whose name, synonyms, category, CAS number or description contain these words.")
    var query: String = ""

    @Option(help: "Only this category: \(ReferenceCategory.allCases.map(\.rawValue).joined(separator: ", ")).")
    var category: String?

    @Flag(name: .customLong("show-library"), help: "Print only the path of the library folder in use.")
    var showLibrary = false

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        if showLibrary {
            try output.emit(try library.folder(in: context).path + "\n", in: context)
            return
        }
        var filter: ReferenceCategory?
        if let category {
            guard let parsed = ReferenceCategory(rawValue: category.lowercased()) else {
                throw CLIError("Unknown category \"\(category)\". Use one of: \(ReferenceCategory.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            filter = parsed
        }
        let (folder, loaded) = try library.load(in: context)
        let rows = loaded.filtered(query, category: filter).map(ReferenceSummary.init)
        var table = ReferenceSummary.table(rows)
        table.title = "Library: \(folder.path)" + (library.noBundled ? "" : " plus bundled references")
        try output.emit(rows, tables: [table], in: context)
    }
}

struct LibraryShowCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Print one reference: identity, provenance and license.",
        discussion: "JSON output is the full entry including its spectrum. --spectrum prints the spectrum in the spectra JSON other commands read, so a reference can be piped into `figure`, `peaks` and the rest."
    )

    @Argument(help: "Reference id, name or synonym.")
    var reference: String

    @Flag(help: "Print the spectrum (as spectra JSON, or values with -f csv/tsv) instead of the entry.")
    var spectrum = false

    @OptionGroup var library: ReferenceLibraryOptions
    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let entry = try library.resolve(reference, in: context)
        if spectrum {
            let source = SourceRecord(file: "\(entry.id).json", format: "SpectrumKit reference", metadata: ["reference": entry.id])
            try output.emitSpectra([LoadedSpectrum(spectrum: entry.spectrum, source: source)], in: context, baseName: entry.name)
            return
        }
        try output.emit(entry, tables: [Self.table(entry)], in: context)
    }

    static func table(_ entry: ReferenceEntry) -> TextTable {
        let p = entry.provenance
        let rows: [(String, String?)] = [
            ("Name", entry.name), ("ID", entry.id), ("Category", entry.category.displayName),
            ("Synonyms", entry.synonyms.isEmpty ? nil : entry.synonyms.joined(separator: "; ")),
            ("SMILES", entry.smiles), ("CAS", entry.casNumber), ("Origin", p.origin.rawValue),
            ("Source", p.source), ("Source URL", p.sourceURL), ("License", p.license), ("License URL", p.licenseURL),
            ("Attribution", p.attribution), ("Instrument", p.instrument), ("Technique", p.technique),
            ("Resolution", p.resolution.map { "\(Format.number($0)) cm-1" }), ("Sample", p.sampleDescription),
            ("Original file", p.originalFile), ("Changes", p.changes ?? "none"),
            ("Points", "\(entry.spectrum.pointCount), \(Format.range(entry.spectrum.xRange)) \(entry.spectrum.xUnit.symbol), \(entry.spectrum.yUnit.label)"),
            ("Content hash", entry.contentHash), ("Notes", entry.notes.isEmpty ? nil : entry.notes),
        ]
        return TextTable(title: entry.name, header: ["Field", "Value"], numericColumns: [], rows: rows.compactMap { key, value in value.map { [key, $0] } })
    }
}

// MARK: - remove, check

struct LibraryRemoveCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "remove",
        abstract: "Delete one of your references from the library folder.",
        discussion: "A file that `library check` reports as unreadable can be removed by its exact id (its file name without .json)."
    )

    @Argument(help: "Reference id, name or synonym.")
    var reference: String

    @OptionGroup var library: ReferenceLibraryOptions

    func execute(in context: CLIContext) throws {
        let folder = try library.folder(in: context)
        // A file `library check` reports as damaged is not loaded, so it cannot be
        // resolved by name; its exact id still removes it.
        if ReferenceEntry.isValidID(reference),
           FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(reference).json").path),
           ReferenceLibrary.load(folder: folder).entry(id: reference) == nil {
            if (try? ReferenceLibrary.bundled())?.entry(id: reference) != nil { throw ReferenceLibraryError.readOnly(reference) }
            try ReferenceLibrary.remove(id: reference, from: folder)
            context.write("Removed \(reference).json, which could not be read, from \(folder.path).\n")
            return
        }
        let entry = try library.resolve(reference, in: context)
        guard entry.provenance.origin == .user else { throw ReferenceLibraryError.readOnly(entry.id) }
        // Deleting by name needs the name to mean one reference.
        let (_, loaded) = try library.load(in: context)
        let matches = loaded.candidates(reference)
        if matches.count > 1 {
            throw CLIError("\"\(reference)\" matches \(matches.count) references (\(matches.map(\.id).joined(separator: ", "))). Remove one by its id.")
        }
        try ReferenceLibrary.remove(id: entry.id, from: folder)
        context.write("Removed \(entry.name) (\(entry.id)) from \(folder.path).\n")
    }
}

/// `library check`: every file readable, hashes intact, and published entries
/// carrying the source and license they need.
struct LibraryCheckCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "check",
        abstract: "Check every reference file: readable, unedited spectrum, complete provenance.",
        discussion: "Exits with an error when any problem is found, so scripts and CI can use it."
    )

    @OptionGroup var library: ReferenceLibraryOptions

    @Flag(name: .customLong("as-bundled"), help: "Check the folder's entries by the stricter rules for bundled references (used when building them).")
    var asBundled = false

    @OptionGroup var output: OutputOptions

    struct Row: Encodable {
        var file: String
        var problem: String
    }

    func execute(in context: CLIContext) throws {
        let folder = try library.folder(in: context)
        let user = ReferenceLibrary.load(folder: folder, origin: asBundled ? .bundled : .user)
        let all = library.noBundled ? user : ReferenceLibrary.merged(try ReferenceLibrary.bundled(), user)
        var rows = all.problems.map { Row(file: $0.file, problem: $0.description) }
        for entry in all.entries {
            for problem in ReferenceProvenanceCheck.problems(entry) {
                rows.append(Row(file: "\(entry.id).json", problem: problem))
            }
        }
        let table = TextTable(
            title: "\(all.entries.count) references checked, \(rows.count) problem(s)",
            header: ["File", "Problem"], numericColumns: [], rows: rows.map { [$0.file, $0.problem] }
        )
        try output.emit(rows, tables: [table], in: context)
        if !rows.isEmpty { throw ExitCode(1) }
    }
}
