import Foundation
import SpectrumCore

/// The JSON the CLI writes for spectra, and reads back from a file or stdin, so
/// commands chain with pipes:
///
/// ```sh
/// spectrumkit import sample.csv | spectrumkit process baseline-asls - | spectrumkit peaks -
/// ```
///
/// ```json
/// { "kind": "spectrumkit.spectra", "version": 1,
///   "spectra": [ { "name": "Sample", "xUnit": "wavenumber", "yUnit": "absorbance",
///                  "pointCount": 3, "x": [4000, 3998, 3996], "y": [0.1, 0.11, 0.12],
///                  "source": { "file": "sample.csv", "format": "csv", "metadata": {} },
///                  "history": [ … processing steps applied so far … ],
///                  "references": [ … spectra the history's arithmetic used … ] } ] }
/// ```
///
/// `references` is written only when the history subtracts or adds a recipe's
/// reference spectrum (`recipe run --spectra`), so `recipe create --from` can keep
/// that step. Readers that do not know the field skip it, so the version stays 1.
struct SpectraDocument: Codable {
    static let kindName = "spectrumkit.spectra"
    static let currentVersion = 1

    var kind: String = SpectraDocument.kindName
    var version: Int = SpectraDocument.currentVersion
    var spectra: [SpectrumRecord]

    init(spectra: [SpectrumRecord]) {
        self.spectra = spectra
    }

    private enum CodingKeys: String, CodingKey {
        case kind, version, spectra
    }

    /// `kind` and `version` may be left out by scripts that write the JSON by hand.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? Self.kindName
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        spectra = try c.decode([SpectrumRecord].self, forKey: .spectra)
    }

    /// Whether `data` looks like this document (a JSON object), checked before
    /// trying any other reader.
    static func looksLikeDocument(_ data: Data) -> Bool {
        for byte in data.prefix(64) {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D, 0xEF, 0xBB, 0xBF: continue  // whitespace and a UTF-8 BOM
            case UInt8(ascii: "{"): return true
            default: return false
            }
        }
        return false
    }

    static func decode(_ data: Data) throws -> SpectraDocument {
        let document: SpectraDocument
        do {
            document = try JSONOutput.decoder().decode(SpectraDocument.self, from: data)
        } catch {
            throw CLIError("The JSON input is not a SpectrumKit spectra document (\(error)).")
        }
        guard document.kind == kindName else {
            throw CLIError("The JSON input is a \"\(document.kind)\" document, not \"\(kindName)\".")
        }
        guard document.version <= currentVersion else {
            throw CLIError("The spectra document is version \(document.version); this spectrumkit reads up to version \(currentVersion).")
        }
        return document
    }
}

/// One spectrum in a `SpectraDocument`.
struct SpectrumRecord: Codable {
    var name: String
    var xUnit: XUnit
    var yUnit: YUnit
    var pointCount: Int
    var x: [Double]
    var y: [Double]
    var source: SourceRecord?
    /// The project entry this spectrum came from, when it was read from a project.
    var entryID: UUID?
    /// Processing steps already applied to these values, oldest first.
    var history: [ProcessingStep]
    /// Algorithm revisions recorded for each enabled step in `history`, written only
    /// when any enabled step uses a revision above 1. Absent in legacy documents means 1.
    var stepAlgorithmVersions: [Int]?
    /// Optional x unit before step 0, written only when an x-unit-changing step follows
    /// an x-unit-sensitive step so piped and `--in-place` pipelines infer identical revisions.
    var inputXUnit: XUnit?
    /// Optional y unit before step 0, written only when a unit-erasing step follows a
    /// unit-sensitive step so piped and combined pipelines infer identical revisions.
    var inputYUnit: YUnit?
    /// Recipe references the history's arithmetic names by id.
    var references: [RecipeReference]?
    /// The spread of the replicates this spectrum is the mean of, when it still is.
    var replicates: ReplicateRecord?

    init(_ item: LoadedSpectrum) {
        name = item.spectrum.name
        xUnit = item.spectrum.xUnit
        yUnit = item.spectrum.yUnit
        pointCount = item.spectrum.pointCount
        x = item.spectrum.xValues
        y = item.spectrum.yValues
        source = item.source
        entryID = item.entryID
        history = item.history
        let contract = QuantifyPreprocessing.contract(item)
        let versions = contract.stepAlgorithmVersions
        stepAlgorithmVersions = versions.contains(where: { $0 > 1 }) ? versions : nil
        let referenceXUnits = Dictionary(
            item.references.map { ($0.id, $0.spectrum.xUnit) },
            uniquingKeysWith: { first, _ in first }
        )
        if let initialX = item.initialXUnit,
           ProcessingStep.inferredInputXUnits(
               for: item.history, finalXUnit: item.spectrum.xUnit, referenceXUnits: referenceXUnits
           ).contains(nil) {
            inputXUnit = initialX
        } else {
            inputXUnit = nil
        }
        if let initial = item.initialYUnit,
           ProcessingStep.inferredInputYUnits(for: item.history, finalYUnit: item.spectrum.yUnit).contains(nil) {
            inputYUnit = initial
        } else {
            inputYUnit = nil
        }
        references = item.references.isEmpty ? nil : item.references
        // Written only when reading it back succeeds: a spread that overflowed (replicates
        // with huge opposite values) would otherwise make the file unreadable.
        replicates = item.currentReplicates.flatMap { statistics in
            (try? ReplicateSpectrumStatistics(mean: statistics.mean, count: statistics.count, standardDeviation: statistics.standardDeviation, confidenceLevel: statistics.confidenceLevel)) == nil ? nil : ReplicateRecord(statistics)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case name, xUnit, yUnit, pointCount, x, y, source, entryID, history, stepAlgorithmVersions, inputXUnit, inputYUnit, references, replicates
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        xUnit = try c.decodeIfPresent(XUnit.self, forKey: .xUnit) ?? .wavenumber
        yUnit = try c.decodeIfPresent(YUnit.self, forKey: .yUnit) ?? .absorbance
        x = try c.decode([Double].self, forKey: .x)
        y = try c.decode([Double].self, forKey: .y)
        pointCount = x.count
        source = try c.decodeIfPresent(SourceRecord.self, forKey: .source)
        entryID = try c.decodeIfPresent(UUID.self, forKey: .entryID)
        history = try c.decodeIfPresent([ProcessingStep].self, forKey: .history) ?? []
        stepAlgorithmVersions = try c.decodeIfPresent([Int].self, forKey: .stepAlgorithmVersions)
        inputXUnit = try c.decodeIfPresent(XUnit.self, forKey: .inputXUnit)
        inputYUnit = try c.decodeIfPresent(YUnit.self, forKey: .inputYUnit)
        references = try c.decodeIfPresent([RecipeReference].self, forKey: .references)
        replicates = try c.decodeIfPresent(ReplicateRecord.self, forKey: .replicates)
    }

    func loaded() throws -> LoadedSpectrum {
        let spectrum: Spectrum
        do {
            spectrum = try Spectrum(name: name, xValues: x, yValues: y, xUnit: xUnit, yUnit: yUnit)
        } catch {
            throw CLIError("Spectrum \"\(name)\" in the JSON input is not valid: \(ErrorMessages.spectrum(error))")
        }
        let referenceXUnits = Dictionary(
            (references ?? []).map { ($0.id, $0.spectrum.xUnit) },
            uniquingKeysWith: { first, _ in first }
        )
        let resolvedInitialXUnit: XUnit?
        if let inputXUnit {
            resolvedInitialXUnit = inputXUnit
        } else if history.isEmpty {
            resolvedInitialXUnit = spectrum.xUnit
        } else {
            resolvedInitialXUnit = ProcessingStep.inferredInputXUnits(
                for: history, finalXUnit: spectrum.xUnit, referenceXUnits: referenceXUnits
            ).first ?? nil
        }
        let resolvedInitialYUnit: YUnit?
        if let inputYUnit {
            resolvedInitialYUnit = inputYUnit
        } else if history.isEmpty {
            resolvedInitialYUnit = spectrum.yUnit
        } else {
            resolvedInitialYUnit = ProcessingStep.inferredInputYUnits(
                for: history, finalYUnit: spectrum.yUnit
            ).first ?? nil
        }
        var item = LoadedSpectrum(
            spectrum: spectrum, source: source, history: history, entryID: entryID,
            references: references ?? [], initialXUnit: resolvedInitialXUnit, initialYUnit: resolvedInitialYUnit
        )
        let enabledCount = history.filter(\.isEnabled).count
        if let versions = stepAlgorithmVersions {
            guard versions.count == enabledCount, versions.allSatisfy({ $0 >= 1 }) else {
                throw CLIError("Spectrum \"\(name)\" in the JSON input has invalid stepAlgorithmVersions (expected \(enabledCount) positive integers).")
            }
            item.recordedAlgorithmVersions = versions
        } else if enabledCount > 0 {
            item.recordedAlgorithmVersions = Array(repeating: 1, count: enabledCount)
        }
        if let replicates {
            do {
                item.replicates = try ReplicateSpectrumStatistics(
                    mean: spectrum, count: replicates.count, standardDeviation: replicates.standardDeviation, confidenceLevel: replicates.confidenceLevel
                )
            } catch {
                throw CLIError("Spectrum \"\(name)\" in the JSON input has invalid replicates: \(ErrorMessages.describe(error))")
            }
        }
        return item
    }
}

/// The spread of the replicates a mean spectrum was averaged from: enough to draw its
/// SD or confidence band (`ReplicateSpectrumStatistics`).
struct ReplicateRecord: Codable {
    var count: Int
    var confidenceLevel: Double
    /// Sample standard deviation at each point of the spectrum.
    var standardDeviation: [Double]

    init(_ statistics: ReplicateSpectrumStatistics) {
        count = statistics.count
        confidenceLevel = statistics.confidenceLevel
        standardDeviation = statistics.standardDeviation
    }
}

/// Where a spectrum was read from.
struct SourceRecord: Codable, Hashable {
    var file: String
    var format: String
    var metadata: [String: String]
}

/// A spectrum ready for a command, with where it came from.
struct LoadedSpectrum {
    var spectrum: Spectrum
    var source: SourceRecord?
    var history: [ProcessingStep] = []
    /// Recorded algorithm revisions for the enabled-step prefix loaded from a
    /// `SpectraDocument`; nil for freshly imported or project-replayed spectra.
    var recordedAlgorithmVersions: [Int]? = nil
    /// Known x unit before step 0 of `history` (for raw imports, project entries,
    /// and spectra documents carrying `inputXUnit`).
    var initialXUnit: XUnit? = nil
    /// Known y unit before step 0 of `history` (for raw imports, project entries,
    /// and spectra documents carrying `inputYUnit`).
    var initialYUnit: YUnit? = nil
    /// Ordered coordinate changes for project annotations.
    var annotationXTransform: XCoordinateTransform
    /// Set when the spectrum is an entry of a project given as input.
    var entryID: UUID?
    /// Recipe references `history` combines with, carried for spectra outside a
    /// project, whose arithmetic has no entries to name.
    var references: [RecipeReference] = []
    /// Index into `InputSet.projects` for project entries.
    var projectIndex: Int?
    /// Index into `InputSet.files` for spectra read from a file, so a manifest can
    /// name the input each came from.
    var fileIndex: Int? = nil
    /// For a sample a recipe's group steps made: indexes into `InputSet.files` of
    /// the other replicates and the blanks, so a manifest hashes every file the
    /// sample was made from, not only the first.
    var groupFileIndexes: [Int] = []
    /// The replicates `spectrum` is the mean of, from a project's Average step or a
    /// spectra file. Read it through ``currentReplicates``.
    var replicates: ReplicateSpectrumStatistics? {
        didSet { replicatesHistoryCount = history.count }
    }
    /// How many steps `history` had when ``replicates`` was set: a later step, even
    /// one that leaves the mean unchanged, means the spread no longer applies.
    private var replicatesHistoryCount: Int

    init(
        spectrum: Spectrum, source: SourceRecord?, history: [ProcessingStep] = [], entryID: UUID? = nil,
        references: [RecipeReference] = [], projectIndex: Int? = nil, replicates: ReplicateSpectrumStatistics? = nil,
        annotationXTransform: XCoordinateTransform? = nil, initialXUnit: XUnit? = nil, initialYUnit: YUnit? = nil
    ) {
        self.spectrum = spectrum
        self.source = source
        self.history = history
        self.initialXUnit = initialXUnit ?? (history.isEmpty ? spectrum.xUnit : nil)
        self.initialYUnit = initialYUnit ?? (history.isEmpty ? spectrum.yUnit : nil)
        self.annotationXTransform = annotationXTransform ?? XCoordinateTransform(sourceUnit: spectrum.xUnit)
        self.entryID = entryID
        self.references = references
        self.projectIndex = projectIndex
        self.replicates = replicates
        self.replicatesHistoryCount = history.count
    }

    var name: String { spectrum.name }

    /// ``replicates`` while `spectrum` is still their mean: no step was added since
    /// and the values match. A command that processes the spectrum keeps the field but
    /// not the match, so a stale band is never written or drawn.
    var currentReplicates: ReplicateSpectrumStatistics? {
        guard let replicates, history.count == replicatesHistoryCount,
              replicates.mean.xValues == spectrum.xValues, replicates.mean.yValues == spectrum.yValues,
              replicates.mean.xUnit == spectrum.xUnit, replicates.mean.yUnit == spectrum.yUnit else { return nil }
        return replicates
    }
}

extension [RecipeReference] {
    /// `name`, or "name (2)", "name (3)" and so on when these references already use
    /// it: a recipe's references must have distinct names.
    func freeName(_ name: String) -> String {
        let names = Set(map(\.name))
        guard names.contains(name) else { return name }
        return (2...).lazy.map { "\(name) (\($0))" }.first { !names.contains($0) } ?? name
    }
}
