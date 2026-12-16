import Foundation

// A scientific evidence record for one project (`spectrumkit project evidence`):
// the inputs with their SHA-256, the software and the algorithm versions known,
// each spectrum's processing history, the saved fits with their solver
// diagnostics, the references and searches used, quantification methods,
// combined (replicate) entries, what was excluded or failed, an optional recipe
// run log, and a completeness check that gives every section an explicit state.
//
// It records what the project holds; it does not recompute or validate anything.
// A hash proves the files are the ones described, not that a measurement is
// valid, and it is not a trusted timestamp. The builder is in
// EvidenceReport+Project.swift, the bundle files and verification in
// EvidenceBundle.swift, the readable page in EvidenceHTMLWriter.swift.

/// The machine-readable evidence record, saved as `evidence.json`.
public struct EvidenceReport: Sendable, Hashable, Codable {
    public static let fileName = "evidence.json"
    /// Bump when the JSON's shape changes.
    public static let currentVersion = 1

    /// What the report can and cannot show. Written into every report.
    public static let limitations = [
        "A SHA-256 hash shows that a file is byte-for-byte the one described here. It does not show that a measurement, method or result is valid, and it is not a trusted timestamp: anyone can recompute the hashes after changing a file.",
        "This report lists what the project recorded. Nothing in it was recomputed, re-fitted or independently validated when it was written.",
        "No section is marked reviewed: SpectrumKit does not record review sign-off.",
        "Processing steps are versioned by their saved parameter format and by the software version; the numerical implementation of a step can change between builds without a separate algorithm version.",
        "Library match scores are similarities, not probabilities of identity. Fit standard errors are linearized estimates assuming independent, equal noise; they are not confidence intervals.",
        "This is not an RO-Crate package and makes no claim of regulatory audit-trail compliance."
    ]

    /// Who wrote the report.
    public struct Software: Sendable, Hashable, Codable {
        public var tool: ExportManifest.Tool
        /// The build identifier when the caller knows one; nil when unavailable.
        public var build: String?
        public var algorithms: [AlgorithmVersion]
    }

    /// A versioned part of the computation. `origin` is "recorded" when the
    /// version was saved with the result (a decoder, a fit solver) and "thisBuild"
    /// when it is what the build writing the report uses.
    public struct AlgorithmVersion: Sendable, Hashable, Codable, Comparable {
        public var component: String
        public var version: String
        public var origin: String

        public init(component: String, version: String, origin: String) {
            self.component = component
            self.version = version
            self.origin = origin
        }

        public static func < (a: AlgorithmVersion, b: AlgorithmVersion) -> Bool {
            (a.origin, a.component, a.version) < (b.origin, b.component, b.version)
        }
    }

    /// What was left out of a report meant for sharing.
    public struct Disclosure: Sendable, Hashable, Codable {
        /// "internal" (paths and originals included) or "shared".
        public var mode: String
        /// One line per kind of omission; empty for an internal report.
        public var omitted: [String]
    }

    public struct ProjectInfo: Sendable, Hashable, Codable {
        public var name: String
        /// Where the project was read from; absent in a shared report.
        public var path: String?
        /// The project format this build reads it as.
        public var formatVersion: Int
        public var spectrumCount: Int
    }

    /// One saved fit.
    public struct Fit: Sendable, Hashable, Codable {
        public var fitID: UUID
        public var entryID: UUID
        public var spectrum: String?
        public var range: ClosedRange<Double>
        public var xUnit: XUnit?
        public var yUnit: YUnit?
        public var baseline: FitBaselineResult?
        public var components: [FitComponent]
        public var rSquared: Double?
        public var residualPoints: Int
        /// Root mean square of the saved residual; nil without one.
        public var residualRMS: Double?
        /// False when the spectrum's processing changed after the fit.
        public var upToDate: Bool
        /// The saved solver diagnostics; nil when the fit has none.
        public var diagnostics: FitDiagnostics?
        /// ``FitResult/diagnosticsUnavailableMessage`` when `diagnostics` is nil.
        public var diagnosticsNote: String?
        public var state: EvidenceState
        public var notes: [String]
    }

    /// A library reference the project used (`Project.referencesUsed`).
    public struct Reference: Sendable, Hashable, Codable {
        public var referenceID: UUID
        /// The content hash recorded when it was used.
        public var recordedHash: String
        /// From the reference library, when one was given and holds the reference.
        public var name: String?
        public var source: String?
        public var license: String?
        public var attribution: String?
        /// The library copy's hash equals `recordedHash`; nil when not checked.
        public var libraryHashMatches: Bool?
        public var state: EvidenceState
        public var notes: [String]
    }

    /// A saved library search (`IdentificationRecord`).
    public struct Identification: Sendable, Hashable, Codable {
        public var entryID: UUID
        public var spectrum: String?
        public var date: Date
        public var methods: [IdentificationRecord.Method]
        /// Best first. Scores are similarities from 0 to 1, not probabilities.
        public var hits: [IdentificationRecord.Hit]
        public var state: EvidenceState
    }

    /// A saved quantification method (every version the project keeps).
    public struct QuantificationMethod: Sendable, Hashable, Codable {
        public var methodID: UUID
        public var name: String
        public var version: Int
        public var analyte: String
        public var concentrationUnit: String
        /// "calibration" or "pls".
        public var model: String
        /// The concentrations the model was built from: predictions outside it are
        /// outside the validated domain.
        public var calibratedRange: ClosedRange<Double>?
        public var standards: Int
        public var limitOfDetection: Double?
        public var limitOfQuantitation: Double?
        /// PLS only.
        public var components: Int?
        /// PLS only: the T² and Q limits predictions are checked against.
        public var hotellingLimit: Double?
        public var residualLimit: Double?
        public var preprocessingRecorded: Bool
        public var state: EvidenceState
        public var notes: [String]
    }

    /// A combined entry (an average or median of other entries).
    public struct ReplicateGroup: Sendable, Hashable, Codable {
        public var entryID: UUID
        public var name: String
        public var operation: String
        public var memberIDs: [UUID]
        public var memberNames: [String?]
        public var state: EvidenceState
        public var notes: [String]
    }

    /// Something left out, switched off or failed.
    public struct Exclusion: Sendable, Hashable, Codable {
        /// "disabledStep", "flaggedSpectrum", "runFailed", "runStopped",
        /// "runSkippedStep" or "runFlagged".
        public var kind: String
        public var subject: String
        public var entryID: UUID?
        public var detail: String
    }

    /// A recipe run log given with the project.
    public struct RunLog: Sendable, Hashable, Codable {
        public var inputID: String?
        public var tool: ExportManifest.Tool
        public var recipe: BatchRunLog.RecipeID
        public var startedAt: Date
        public var finishedAt: Date?
        public var planned: Int
        public var stopped: Bool
        public var counts: Counts
        public var items: [Item]

        public struct Counts: Sendable, Hashable, Codable {
            public var ok: Int
            public var flagged: Int
            public var failed: Int
        }

        public struct Item: Sendable, Hashable, Codable {
            public var name: String
            public var entryID: UUID?
            /// The file name only in a shared report.
            public var sourceFile: String?
            public var status: String
            public var flags: [String]
            public var notes: [String]
            public var stopped: Bool
            public var state: EvidenceState
        }
    }

    public var evidenceVersion: Int
    /// ISO 8601 in UTC.
    public var generatedAt: String
    public var software: Software
    public var disclosure: Disclosure
    public var project: ProjectInfo
    /// The stored originals (and the project file and run log when given), with SHA-256.
    public var inputs: [ExportManifest.Input]
    /// Bundle paths of input copies by ``ExportManifest/Input/id``; empty when the
    /// bundle carries none (a shared report).
    public var bundledInputs: [String: String]
    /// Each spectrum's processing history, linked to its input or members.
    public var spectra: [ExportManifest.SpectrumRecord]
    public var fits: [Fit]
    public var references: [Reference]
    public var identifications: [Identification]
    public var quantification: [QuantificationMethod]
    public var replicateGroups: [ReplicateGroup]
    public var exclusions: [Exclusion]
    public var runLog: RunLog?
    public var completeness: [EvidenceSection]
    public var limitations: [String]

    /// Pretty-printed JSON with sorted keys and a final newline. Dates inside
    /// records (processing steps, searches, the run log) are seconds since
    /// 2001-01-01 as `project.json` and the export manifest store them, so they
    /// read back exactly; `generatedAt` is ISO 8601 text.
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .deferredToDate
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }

    public static func decode(_ data: Data) throws -> EvidenceReport {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        return try decoder.decode(EvidenceReport.self, from: data)
    }
}
