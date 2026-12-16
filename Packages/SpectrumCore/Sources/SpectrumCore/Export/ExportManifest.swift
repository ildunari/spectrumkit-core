import Foundation

// A reproducibility record written next to batch outputs (manifest.json): which
// program wrote them and when, the inputs with their SHA-256 and how each was
// decoded, each spectrum's processing steps as the project stores them and the
// input it came from, the recipe and its settings when one ran, and the files
// written. The JSON has sorted keys and sorted inputs and outputs, so the same
// export gives the same file apart from `exportedAt`. The project links
// (input ids, combined origins) are in ExportManifest+Project.swift.

/// What a batch export or recipe run wrote and how, saved as `manifest.json`.
public struct ExportManifest: Sendable, Hashable, Codable {
    public static let fileName = "manifest.json"

    /// "manifest.json", or "manifest 2.json", "manifest 3.json"… when the folder
    /// already holds that name, so an earlier export keeps its record. Names are
    /// compared ignoring case, as macOS folders do.
    public static func fileName(avoiding taken: Set<String>) -> String {
        let taken = Set(taken.map { $0.lowercased() })
        var name = fileName
        var number = 1
        while taken.contains(name.lowercased()) {
            number += 1
            name = "manifest \(number).json"
        }
        return name
    }
    /// Bump when the JSON's shape changes. Version 2 added each input's id and how
    /// it was decoded, each spectrum's `inputID` and `combinedFrom`, and the
    /// references a recipe run renamed (`remappedReferences`). They are all optional,
    /// so a version 1 manifest still decodes, with them absent.
    public static let currentVersion = 2

    public struct Tool: Sendable, Hashable, Codable {
        /// "SpectrumKit" for the app, "spectrumkit" for the command line.
        public var name: String
        public var version: String

        public init(name: String, version: String) {
            self.name = name
            self.version = version
        }
    }

    /// A file read to make the outputs: a spectrum file, or a project's stored
    /// original, with how it was decoded.
    public struct Input: Sendable, Hashable, Codable, Comparable {
        /// A stable id the spectrum records point at (``SpectrumRecord/inputID``):
        /// "input-" and 16 hex characters of a hash of everything else recorded here
        /// (name, path, project source id, bytes, reader, options and metadata). The
        /// same file read the same way always gets the same id; two files with one
        /// name (two sample.csv from different folders) get different ones. Absent in
        /// version 1 manifests.
        public var id: String?
        public var fileName: String
        /// The path as given on the command line ("-" for standard input). Absent
        /// for a project's stored original, which has no path.
        public var path: String?
        /// The project's `SourceFile` id, for a stored original.
        public var sourceFileID: UUID?
        public var byteCount: Int
        /// SHA-256 of the file's bytes, 64 lowercase hex characters.
        public var sha256: String
        /// The format it was decoded as (`SourceFormat`: "csv", "tsv", "brukerOPUS"…).
        public var format: String?
        /// The reader that decoded it, with its version ("CSVImporter 1"), as the
        /// project stores it (`SourceFile.decoderVersion`).
        public var decoder: String?
        /// The import options asked for that bear on this reader: the command line's
        /// `--input-format`, `--all-blocks`, `--delimiter`, `--decimal`,
        /// `--header-line`, `--no-header`, `--x-column`, `--y-column`, `--x-unit`,
        /// `--y-unit` and `--skip-missing`, by option name without the dashes. Absent
        /// when none were given, and for a project's stored original (its
        /// `metadata` records what the import used).
        public var importOptions: [String: String]?
        /// What the import recorded (`SourceFile.metadata`): for delimited text the
        /// delimiter, decimal mark, header and first data lines, x and y columns, x
        /// unit and missing-value rule it used; for binary files the instrument
        /// metadata read from the file. Absent when empty.
        public var metadata: [String: String]?

        public init(
            fileName: String, data: Data, path: String? = nil, sourceFileID: UUID? = nil, format: String? = nil,
            decoder: String? = nil, importOptions: [String: String]? = nil, metadata: [String: String]? = nil
        ) {
            self.fileName = fileName
            self.path = path
            self.sourceFileID = sourceFileID
            self.byteCount = data.count
            self.sha256 = SHA256Digest.hex(data)
            self.format = format
            self.decoder = decoder
            self.importOptions = importOptions?.isEmpty == false ? importOptions : nil
            self.metadata = metadata?.isEmpty == false ? metadata : nil
            self.id = Self.stableID(
                fileName: fileName, path: path, sourceFileID: sourceFileID, sha256: sha256, format: format,
                decoder: decoder, importOptions: self.importOptions ?? [:], metadata: self.metadata ?? [:]
            )
        }

        static func stableID(
            fileName: String, path: String?, sourceFileID: UUID?, sha256: String, format: String?, decoder: String?,
            importOptions: [String: String], metadata: [String: String]
        ) -> String {
            var parts = ["sha256", sha256, "fileName", fileName]
            if let path { parts += ["path", path] }
            if let sourceFileID { parts += ["sourceFileID", sourceFileID.uuidString] }
            if let format { parts += ["format", format] }
            if let decoder { parts += ["decoder", decoder] }
            for key in importOptions.keys.sorted() { parts += ["option", key, importOptions[key] ?? ""] }
            for key in metadata.keys.sorted() { parts += ["metadata", key, metadata[key] ?? ""] }
            // Each part with its length first, so no value can pass for two.
            let key = parts.map { "\($0.utf8.count):\($0)" }.joined()
            return "input-" + SHA256Digest.hex(Array(key.utf8)).prefix(16)
        }

        public static func < (a: Input, b: Input) -> Bool {
            (a.fileName, a.path ?? "", a.sha256, a.id ?? "") < (b.fileName, b.path ?? "", b.sha256, b.id ?? "")
        }
    }

    /// What a combined entry (an Average or Median of other entries, origin
    /// `.combined`) was made from. Its stored spectrum is the result when it was
    /// made, so it has no source file and does not follow later edits of the members.
    public struct CombinedOrigin: Sendable, Hashable, Codable {
        public struct Member: Sendable, Hashable, Codable {
            public var entryID: UUID
            /// The member's name; absent when it is no longer in the project.
            public var name: String?
            /// The input the member was imported from (``Input/id``).
            public var inputID: String?
            /// What the member was made from, when it is itself a combined entry.
            public var combinedFrom: CombinedOrigin?
            /// The member's processing steps as `project.json` stores them: the
            /// average is taken of the members as processed. The entries those steps
            /// combine with are listed among the manifest's spectra, with their own
            /// steps, and their originals among the inputs. Absent when it has none.
            /// These are the member's steps at export time; an average keeps the values
            /// it was made with, so a member edited since then no longer matches it.
            public var history: [ProcessingStep]?

            public init(
                entryID: UUID, name: String? = nil, inputID: String? = nil, combinedFrom: CombinedOrigin? = nil,
                history: [ProcessingStep]? = nil
            ) {
                self.entryID = entryID
                self.name = name
                self.inputID = inputID
                self.combinedFrom = combinedFrom
                self.history = history?.isEmpty == false ? history : nil
            }
        }

        /// How the members were combined: "average", "median", "subtract"…
        public var operation: ArithmeticParameters.Operation
        public var factor: Double
        public var grid: ArithmeticParameters.Grid
        /// The entries combined, in order; the first one's x values are the grid.
        public var members: [Member]

        public init(operation: ArithmeticParameters.Operation, factor: Double = 1, grid: ArithmeticParameters.Grid = .interpolateToFirst, members: [Member]) {
            self.operation = operation
            self.factor = factor
            self.grid = grid
            self.members = members
        }
    }

    /// One spectrum written, and the steps that made it.
    public struct SpectrumRecord: Sendable, Hashable, Codable {
        public var name: String
        /// The project entry, for spectra from a project.
        public var entryID: UUID?
        /// The file it was imported from.
        public var sourceFile: String?
        /// The input it was read from (``Input/id``). Absent for a combined entry,
        /// which has no file (see `combinedFrom`).
        public var inputID: String?
        /// For a combined entry (an Average or Median made in the project): the
        /// entries and the operation that made its stored spectrum.
        public var combinedFrom: CombinedOrigin?
        /// "processed" (after `history`) or "original" (as imported).
        public var data: String
        /// The processing steps as `project.json` stores them (dates as seconds since
        /// 2001-01-01, as the project encoder writes them). Empty for original data.
        public var history: [ProcessingStep]
        /// The file it was written to, when it has one of its own. Absent for an entry
        /// listed only because an exported spectrum's Combine steps use it.
        public var outputFile: String?
        /// The y unit the export converted the values to (`--export-y-unit`, the
        /// sheet's Y values), where the spectrum's unit allows. Absent when none was asked.
        public var exportYUnit: YUnit?
        /// A recipe run's per-spectrum override (`recipe run --overrides`): skipped or
        /// changed steps, integration ranges and the note. Absent when there was none.
        public var override: RecipeOverride?
        /// Recipe references this spectrum's steps use under a new id and name,
        /// because the spectrum already carried an older copy with the recipe's id
        /// (`recipe run --spectra`). Each has its new id and name, its data, and the
        /// recipe reference's id as `originalID`. The steps in `history` name the new id.
        public var remappedReferences: [RecipeRecord.Reference]?

        public init(
            name: String, entryID: UUID? = nil, sourceFile: String? = nil, data: String = "processed", history: [ProcessingStep] = [],
            outputFile: String? = nil, exportYUnit: YUnit? = nil, override: RecipeOverride? = nil,
            inputID: String? = nil, combinedFrom: CombinedOrigin? = nil, remappedReferences: [RecipeRecord.Reference]? = nil
        ) {
            self.name = name
            self.entryID = entryID
            self.sourceFile = sourceFile
            self.inputID = inputID
            self.combinedFrom = combinedFrom
            self.data = data
            self.history = history
            self.outputFile = outputFile
            self.exportYUnit = exportYUnit
            self.override = override
            self.remappedReferences = remappedReferences?.isEmpty == false ? remappedReferences : nil
        }
    }

    /// The recipe that produced the outputs, with every setting it ran with.
    public struct RecipeRecord: Sendable, Hashable, Codable {
        public struct Reference: Sendable, Hashable, Codable {
            public var id: UUID
            public var name: String
            /// Hash of the reference's data (``RecipeReference/fingerprint``).
            public var fingerprint: String
            /// The reference's data, so the run can be repeated without the recipe library.
            public var spectrum: Spectrum
            /// For a remapped copy (``SpectrumRecord/remappedReferences``): the id the
            /// recipe gives this reference. Absent for the recipe's own references.
            public var originalID: UUID?

            public init(_ reference: RecipeReference, originalID: UUID? = nil) {
                id = reference.id
                name = reference.name
                fingerprint = reference.fingerprint
                spectrum = reference.spectrum
                self.originalID = originalID
            }
        }

        public var id: UUID
        public var name: String
        public var version: Int
        public var steps: [ProcessingStep]
        public var analysis: RecipeAnalysis
        /// The reference spectra the steps use, by name and data hash, with their data.
        public var references: [Reference]

        public init(_ recipe: Recipe) {
            id = recipe.id
            name = recipe.name
            version = recipe.version
            steps = recipe.steps
            analysis = recipe.analysis
            references = recipe.references.map { Reference($0) }
        }
    }

    public var manifestVersion: Int
    public var tool: Tool
    /// When the export ran, ISO 8601 in UTC.
    public var exportedAt: String
    /// What was exported, for example "spectra (csv)" or "recipe results (xlsx)".
    public var kind: String
    public var inputs: [Input]
    public var spectra: [SpectrumRecord]
    public var recipe: RecipeRecord?
    /// The files written next to the manifest, by name.
    public var outputs: [String]

    public init(
        tool: Tool,
        exportedAt: Date,
        kind: String,
        inputs: [Input],
        spectra: [SpectrumRecord],
        recipe: Recipe? = nil,
        outputs: [String]
    ) {
        manifestVersion = Self.currentVersion
        self.tool = tool
        self.exportedAt = Self.timestamp(exportedAt)
        self.kind = kind
        // The same input read twice (two entries of one file) is listed once.
        self.inputs = Array(Set(inputs)).sorted()
        self.spectra = spectra
        self.recipe = recipe.map(RecipeRecord.init)
        self.outputs = outputs.sorted()
    }

    /// ISO 8601 to the second, in UTC: "2026-10-11T09:30:00Z".
    public static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// Pretty-printed JSON with sorted keys and a final newline.
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        // As `project.json` stores dates (ProjectArchive), so the steps decode with
        // the project decoder.
        encoder.dateEncodingStrategy = .deferredToDate
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }

    public static func decode(_ data: Data) throws -> ExportManifest {
        try JSONDecoder().decode(ExportManifest.self, from: data)
    }
}
