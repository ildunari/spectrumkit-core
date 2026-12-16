import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit library add`: import spectra into the reference library with their
/// identity and provenance.
struct LibraryAddCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Add a spectrum to your reference library.",
        discussion: """
        Reads spectra (any format `import` reads; pick a column with --y-column or \
        a project entry with --entry) and saves each with its name, structure and \
        provenance. For published data give --source-url, --license and --attribution, \
        so the match can be traced and the data credited:

          spectrumkit library add plga.dx --name "PLGA 50:50" --category polymer \\
            --technique ATR --instrument "Nicolet iS50" --source "Own measurement"

        Give several files, or a folder (searched recursively for the formats `import` \
        reads), to add many at once. Each file must hold one spectrum, named after \
        itself; --id, --name, --smiles, --cas and --original-file name a single \
        reference, so they need a single spectrum. Every file is read before any is \
        saved, so one that cannot be read adds nothing:

          spectrumkit library add refs/ --category drug --source "Own measurement" --technique ATR
        """
    )

    @OptionGroup var input: InputOptions

    @Option(help: "What the sample is. Default: the spectrum's name.")
    var name: String?

    @Option(help: "Id, which is also the file name (lowercase letters, digits, dots, hyphens). Default: a new user id.")
    var id: String?

    @Option(help: "Category: \(ReferenceCategory.allCases.map(\.rawValue).joined(separator: ", ")).")
    var category: String = ReferenceCategory.other.rawValue

    @Option(help: "Another name to find it by (repeatable).")
    var synonym: [String] = []

    @Option(help: "SMILES of the compound, or of a polymer's repeat unit with * at the ends.")
    var smiles: String?

    @Option(help: "CAS registry number.")
    var cas: String?

    @OptionGroup(title: "Provenance") var provenance: ProvenanceOptions

    @Option(help: "Free-text notes.")
    var notes: String = ""

    @Flag(help: "Replace an existing entry with the same id.")
    var replace = false

    @OptionGroup var library: ReferenceLibraryOptions
    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        guard let category = ReferenceCategory(rawValue: category.lowercased()) else {
            throw CLIError("Unknown category \"\(category)\". Use one of: \(ReferenceCategory.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        let paths = try LibraryAddInputs.expand(input.paths(in: context), in: context)
        // Each file on its own, so one that holds several spectra is named in the error.
        var spectra: [LoadedSpectrum] = []
        for path in paths {
            let set = try InputSet.load([path], entries: input.entries, options: input.importOptions, context: context)
            spectra.append(try set.single(paths.count > 1 ? "\(path): a reference" : "the spectrum to add"))
        }
        if spectra.count > 1 {
            for (option, given) in [("--id", id != nil), ("--name", name != nil), ("--smiles", smiles != nil), ("--cas", cas != nil), ("--synonym", !synonym.isEmpty), ("--original-file", provenance.originalFile != nil)] where given {
                throw CLIError("\(option) names one reference, but \(spectra.count) spectra were given. Add them one at a time to use it.")
            }
        }
        let folder = try library.folder(in: context)
        let bundled = try ReferenceLibrary.bundled()
        var entries: [ReferenceEntry] = []
        var usedIDs: Set<String> = []
        for loaded in spectra {
            let id = id ?? ReferenceEntry.newUserID()
            // Only the seed build (--bundled) may reuse a bundled id; --no-bundled just
            // leaves the bundled set out of listings and searches.
            if !provenance.bundled, bundled.entry(id: id) != nil { throw ReferenceLibraryError.duplicateID(id) }
            guard usedIDs.insert(id).inserted else { throw ReferenceLibraryError.duplicateID(id) }
            entries.append(try ReferenceEntry(
                id: id, name: name ?? loaded.name, synonyms: synonym, category: category,
                smiles: smiles, casNumber: cas, spectrum: loaded.spectrum,
                provenance: try provenance.make(defaultFile: loaded.source?.file),
                notes: notes
            ))
        }
        for entry in entries {
            try ReferenceLibrary.save(entry, in: folder, replacing: replace)
            for problem in ReferenceProvenanceCheck.problems(entry) {
                context.warn("\(entry.name): \(problem)")
            }
        }
        let summaries = entries.map(ReferenceSummary.init)
        // One spectrum prints the reference itself, as it always has; several print a list.
        if summaries.count == 1 {
            try output.emit(summaries[0], tables: [ReferenceSummary.table(summaries)], in: context)
        } else {
            try output.emit(summaries, tables: [ReferenceSummary.table(summaries)], in: context)
        }
    }
}

/// The files `library add` reads: each argument as given, a folder replaced by the
/// readable spectrum files under it.
enum LibraryAddInputs {
    /// Extensions `import` reads, lowercase, without the dot; OPUS files end in a number.
    static var spectrumExtensions: Set<String> {
        Set(CLIImporter.allCases.flatMap { $0.importFormat?.fileExtensions ?? [] }.map { $0.lowercased() }).union(["json"])
    }

    static func isSpectrumFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "json" {
            guard let data = try? Data(contentsOf: url) else { return false }
            return (try? SpectraDocument.decode(data)) != nil
        }
        return spectrumExtensions.contains(ext) || BrukerOPUSReader.isOPUSExtension(ext)
    }

    /// Folders are searched recursively in path order; hidden files and project
    /// packages inside them are skipped. A folder with nothing readable is an error.
    static func expand(_ paths: [String], in context: CLIContext) throws -> [String] {
        var expanded: [String] = []
        for path in paths {
            let url = context.url(for: path)
            var isDirectory: ObjCBool = false
            guard path != "-", FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue, !ProjectStore.isProject(url) else {
                expanded.append(path)
                continue
            }
            let files = walk(url, context: context)
            guard !files.isEmpty else { throw CLIError("\(path) holds no spectrum files `library add` can read.") }
            expanded += files.map(\.path)
        }
        // The same file named twice (once through a folder, once directly, or through a
        // symbolic link) is one input; "-" (standard input) has no file to compare.
        var seen: Set<String> = []
        return expanded.filter { path in
            guard path != "-" else { return true }
            return seen.insert(context.url(for: path).standardizedFileURL.resolvingSymlinksInPath().path).inserted
        }
    }

    private static func walk(_ folder: URL, context: CLIContext) -> [URL] {
        guard let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        var files: [URL] = []
        for case let url as URL in walker {
            if ProjectStore.isProject(url) {
                walker.skipDescendants()
                context.warn("\(url.lastPathComponent) is a project and is skipped; name it directly with --entry to add its spectra.")
            } else if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true, isSpectrumFile(url) {
                files.append(url)
            }
        }
        return files.sorted { $0.path < $1.path }
    }
}

struct ProvenanceOptions: ParsableArguments {
    @Option(help: "Dataset, paper or \"Own measurement\".")
    var source: String = "Own measurement"

    @Option(name: .customLong("source-url"), help: "Where the data can be found (DOI or record URL).")
    var sourceURL: String?

    @Option(help: "SPDX license id, for example CC-BY-4.0 or CC0-1.0. Leave out for your own data.")
    var license: String?

    @Option(name: .customLong("license-url"), help: "Link to the license text.")
    var licenseURL: String?

    @Option(help: "Credit the license asks for.")
    var attribution: String?

    @Option(help: "Instrument model.")
    var instrument: String?

    @Option(help: "Sampling technique: ATR, transmission (KBr), and so on.")
    var technique: String?

    @Option(help: "Spectral resolution in cm-1.")
    var resolution: Double?

    @Option(help: "What was measured, in the source's words.")
    var description: String?

    @Option(name: .customLong("original-file"), help: "File (and column or row) in the source. Default: the input file name.")
    var originalFile: String?

    @Option(help: "How the values differ from the source. Leave out when unchanged.")
    var changes: String?

    @Option(help: "Date added, ISO 8601 (2026-10-10 or 2026-10-10T12:00:00Z). Default: now.")
    var added: String?

    @Flag(help: "Mark the entry as bundled with SpectrumKit (for building the bundled set).")
    var bundled = false

    func make(defaultFile: String?) throws -> ReferenceProvenance {
        if let resolution, !(resolution.isFinite && resolution > 0) {
            throw CLIError("--resolution must be a positive number of cm-1.")
        }
        var date = Date()
        if let added {
            let full = ISO8601DateFormatter()
            let day = ISO8601DateFormatter()
            day.formatOptions = [.withFullDate]
            guard let parsed = full.date(from: added) ?? day.date(from: added) else {
                throw CLIError("--added \"\(added)\" is not an ISO 8601 date such as 2026-10-10.")
            }
            date = parsed
        }
        return ReferenceProvenance(
            origin: bundled ? .bundled : .user, source: source, sourceURL: sourceURL,
            license: license, licenseURL: licenseURL, attribution: attribution,
            instrument: instrument, technique: technique, resolution: resolution,
            sampleDescription: description, originalFile: originalFile ?? defaultFile,
            changes: changes, addedDate: date
        )
    }
}
