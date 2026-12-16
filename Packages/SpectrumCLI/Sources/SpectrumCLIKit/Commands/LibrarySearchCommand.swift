import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit library search`: rank the library's references against samples.
struct LibrarySearchCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "search",
        abstract: "Rank reference spectra against each sample, best match first.",
        discussion: """
        Scores run from 0 to 1 (squared correlation over the shared wavenumber range). \
        The default method compares first derivatives, which ignores sloping \
        baselines; --method absorbance compares the spectra themselves, like \
        `similarity`. Give --method more than once, with weights, to rank by their \
        weighted mean: --method first-derivative:0.7 --method absorbance:0.3. By default the comparison covers 650 to 4000 cm-1 (below 650 \
        most detectors are noisy) and leaves out atmospheric CO2 at 2280 to 2400 cm-1; \
        change that with --range, --full-range, --exclude and --include-co2:

          spectrumkit library search sample.spa --exclude 1640:1660 --top 5 -f table

        With --save-to PROJECT the top hits are also recorded in that project as an \
        identification (the app lists them in the Labels inspector). The samples must \
        be spectra of that project, picked with --entry:

          spectrumkit library search Lab.spectrumkit --entry "unknown film" --save-to Lab.spectrumkit
        """
    )

    @OptionGroup var input: InputOptions

    @Option(help: "absorbance or first-derivative, optionally with a weight as method:weight (repeatable; weights are relative). Default: first-derivative.")
    var method: [MethodWeightArgument] = []

    @Option(name: .customLong("save-to"), help: "Record the top hits as an identification in this project. The samples must be its spectra (give the project as input and pick with --entry).")
    var saveTo: String?

    @Option(help: "Hits to keep per sample.")
    var top: Int = 10

    @Option(name: .customLong("min-score"), help: "Drop hits scoring below this (0 to 1).")
    var minScore: Double = 0

    @OptionGroup var region: LibrarySearchRegionOptions

    @Flag(name: .customLong("with-project"), help: "For samples from a project, also rank the project's other spectra, as the app's Likely Molecules list does.")
    var withProject = false

    @OptionGroup var library: ReferenceLibraryOptions
    @OptionGroup var output: OutputOptions

    struct Result: Encodable {
        var sample: String
        /// The methods and relative weights used (first-derivative alone by default).
        var methods: [MethodUse]
        var hits: [Hit]
        /// The id of the identification written by --save-to.
        var identification: UUID?
    }

    struct MethodUse: Encodable {
        var name: String
        var weight: Double
    }

    struct Hit: Encodable {
        var rank: Int
        /// The reference's id, or the project entry's id when `source` is "project".
        var id: String
        var name: String
        /// "library" or "project".
        var source: String = "library"
        var score: Double
        var overlap: ClosedRange<Double>
        var smiles: String?
        var license: String?
        var contentHash: String?
    }

    func execute(in context: CLIContext) throws {
        guard top > 0 else { throw CLIError("--top must be at least 1.") }
        try region.check()
        guard minScore.isFinite, (0...1).contains(minScore) else { throw CLIError("--min-score must be between 0 and 1.") }
        let set = try input.load(in: context)
        let (_, loaded) = try library.load(in: context)
        // With --with-project the project's own spectra are candidates too.
        guard !loaded.entries.isEmpty || withProject else {
            throw CLIError("The library is empty. Add references with `spectrumkit library add`.")
        }
        let methods = try MethodWeightArgument.resolve(method)
        let saveURL = saveTo.map { context.url(for: $0) }
        // The same package through a symbolic link or a relative spelling is one project.
        func canonical(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        if let saveURL {
            guard set.projects.contains(where: { canonical($0.url) == canonical(saveURL) }) else {
                throw CLIError("--save-to \(saveTo ?? "") must also be an input: give the project and pick the spectrum with --entry.")
            }
            // Refuse before searching: a sample from anywhere else has no entry to record on.
            for item in set.items where item.projectIndex.map({ canonical(set.projects[$0].url) != canonical(saveURL) }) ?? true {
                throw CLIError("\(item.name) is not a spectrum of \(saveTo ?? ""); --save-to records identifications only for that project's spectra.")
            }
        }
        // Each sample gets the region defaults of its own axis (infrared or Raman shift).
        let infraredOptions = try region.searchOptions(method: methods[0].method, minimumScore: minScore, limit: top)
        let ramanOptions = try region.searchOptions(method: methods[0].method, minimumScore: minScore, limit: top, ramanShift: true)
        let others = withProject ? try projectSpectra(set, in: context) : [:]
        var records: [(projectIndex: Int, record: IdentificationRecord)] = []
        let results = set.items.map { item in
            let options = item.spectrum.xUnit == .ramanShift ? ramanOptions : infraredOptions
            let libraryHits = ReferenceSearch.rank(item.spectrum, against: loaded.entries, methods: methods.map { ($0.method, $0.weight) }, options: options)
            var hits = libraryHits.map { hit in
                let entry = loaded.entry(id: hit.entryID)
                return Hit(
                    rank: 0, id: hit.entryID, name: hit.name, score: hit.score, overlap: hit.overlap,
                    smiles: entry?.smiles, license: entry?.provenance.license, contentHash: hit.contentHash
                )
            }
            if let projectIndex = item.projectIndex {
                for (id, other) in others[projectIndex] ?? [] where id != item.entryID {
                    guard let match = ReferenceSearch.match(item.spectrum, other.spectrum, methods: methods.map { ($0.method, $0.weight) }, options: options) else { continue }
                    hits.append(Hit(rank: 0, id: id.uuidString, name: other.name, source: "project", score: match.score, overlap: match.overlap))
                }
                // Best first; equal scores keep library hits ahead, in their order.
                hits = hits.enumerated().sorted { ($0.element.score, -$0.offset) > ($1.element.score, -$1.offset) }.map(\.element)
            }
            var identification: UUID?
            if saveURL != nil, let projectIndex = item.projectIndex, let entryID = item.entryID {
                if libraryHits.isEmpty {
                    context.warn("\(item.name): no reference overlaps enough, so no identification was saved.")
                } else {
                    let record = IdentificationRecord(entryID: entryID, methods: methods.map { ($0.method, $0.weight) }, hits: libraryHits)
                    records.append((projectIndex, record))
                    identification = record.id
                }
            }
            return Result(
                sample: item.name, methods: methods.map { MethodUse(name: $0.method.identifier, weight: $0.weight) },
                hits: hits.prefix(top).enumerated().map { index, hit in
                    var hit = hit
                    hit.rank = index + 1
                    return hit
                },
                identification: identification
            )
        }
        // A project named twice is loaded twice; its records go into one snapshot so the
        // second write cannot drop the first's.
        func writeTarget(_ index: Int) -> Int {
            let key = canonical(set.projects[index].url)
            return set.projects.indices.first { canonical(set.projects[$0].url) == key } ?? index
        }
        for index in Set(records.map { writeTarget($0.projectIndex) }).sorted() {
            var project = set.projects[index].project
            for entry in records where writeTarget(entry.projectIndex) == index { project.addIdentification(entry.record) }
            // Written to the real package, so a symbolic link to it is left in place.
            try ProjectStore.write(project, to: set.projects[index].url.standardizedFileURL.resolvingSymlinksInPath())
        }
        let table = TextTable(
            header: ["Sample", "Rank", "Reference", "Score", "Overlap", "ID"],
            numericColumns: [1, 3], rows: results.flatMap { result in
                result.hits.isEmpty
                    ? [[result.sample, "", "(no reference overlaps enough)", "", "", ""]]
                    : result.hits.map {
                        [result.sample, String($0.rank), $0.source == "project" ? "\($0.name) (project)" : $0.name,
                         Format.number($0.score, digits: 4), Format.range($0.overlap), $0.id]
                    }
            }
        )
        try output.emit(results, tables: [table], in: context)
    }
}

extension LibrarySearchCommand {
    /// Every processed spectrum of each input project, by project index. Entries
    /// that cannot be fully processed are left out with a warning.
    func projectSpectra(_ set: InputSet, in context: CLIContext) throws -> [Int: [(UUID, (name: String, spectrum: Spectrum))]] {
        var result: [Int: [(UUID, (name: String, spectrum: Spectrum))]] = [:]
        for index in Set(set.items.compactMap(\.projectIndex)).sorted() {
            let project = set.projects[index].project
            var spectra: [(UUID, (name: String, spectrum: Spectrum))] = []
            for entry in project.entries {
                do {
                    let replay = try ProjectReplay(project, entries: [entry.id])
                    guard let spectrum = replay.spectra[entry.id], !replay.incomplete.contains(entry.id) else {
                        context.warn("\(entry.name) has a step that cannot run; it is left out of --with-project.")
                        continue
                    }
                    spectra.append((entry.id, (entry.name, spectrum)))
                } catch {
                    context.warn("\(entry.name) could not be processed (\(ErrorMessages.describe(error))); it is left out of --with-project.")
                }
            }
            result[index] = spectra
        }
        return result
    }
}

/// `--method first-derivative` or `--method absorbance:0.3`: a method and its relative weight.
struct MethodWeightArgument: ExpressibleByArgument, Sendable {
    var method: ReferenceMatchMethod
    var weight: Double

    init?(argument: String) {
        var name = argument
        var weight = 1.0
        if let colon = argument.lastIndex(of: ":") {
            name = String(argument[..<colon])
            guard let value = Double(argument[argument.index(after: colon)...]), value.isFinite, value >= 0 else { return nil }
            weight = value
        }
        guard let method = MatchMethodArgument(argument: name)?.method else { return nil }
        self.method = method
        self.weight = weight
    }

    /// The methods to search with: first derivative alone when none are given. A
    /// method listed twice is an error, and so is a mix whose weights are all 0.
    static func resolve(_ arguments: [MethodWeightArgument]) throws -> [MethodWeightArgument] {
        guard !arguments.isEmpty else { return [MethodWeightArgument(method: .firstDerivative, weight: 1)] }
        var seen: Set<ReferenceMatchMethod> = []
        for argument in arguments where !seen.insert(argument.method).inserted {
            throw CLIError("--method \(argument.method.identifier) is given twice; give each method once with one weight.")
        }
        guard arguments.contains(where: { $0.weight > 0 }) else {
            throw CLIError("Every --method weight is 0; give at least one a weight above 0.")
        }
        return arguments.filter { $0.weight > 0 }
    }

    private init(method: ReferenceMatchMethod, weight: Double) {
        self.method = method
        self.weight = weight
    }
}

enum MatchMethodArgument: String, ExpressibleByArgument, CaseIterable, Sendable {
    case absorbance
    case firstDerivative = "first-derivative"

    var method: ReferenceMatchMethod {
        switch self {
        case .absorbance: .absorbance
        case .firstDerivative: .firstDerivative
        }
    }

    init?(argument: String) {
        switch argument.lowercased() {
        case "absorbance", "abs": self = .absorbance
        case "first-derivative", "derivative", "deriv", "d1": self = .firstDerivative
        default: return nil
        }
    }
}
