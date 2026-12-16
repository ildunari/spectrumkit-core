import Foundation

/// What happened to one spectrum in a recipe run: each step with its time and
/// outcome, the time each measurement stage took, notes about the run, and the
/// result's flags. Written with the results as `run-log.json`
/// (``BatchRunLog``), and shown in the batch sheet's Log view.
public struct BatchItemLog: Sendable, Hashable, Codable, Identifiable {
    /// One recipe step, in the order the recipe lists them.
    public struct Step: Sendable, Hashable, Codable {
        public enum Outcome: String, Sendable, Hashable, Codable {
            /// The step ran.
            case ran
            /// The step threw; later steps and the measurements did not run.
            case failed
            /// The recipe has the step turned off.
            case disabled
            /// This spectrum's override skips the step.
            case skippedByOverride
            /// An earlier step failed, or the run was stopped, before this one.
            case notReached
        }

        /// Numbered from 1, as the recipe and `recipe show` list the steps.
        public var position: Int
        /// ``ProcessingKind`` raw value.
        public var kind: String
        public var outcome: Outcome
        /// Seconds the step took; nil when it did not run.
        public var seconds: Double?
        /// True when this spectrum's override changed the step's settings.
        public var overridden: Bool
        /// Why it failed.
        public var message: String?

        public init(position: Int, kind: String, outcome: Outcome, seconds: Double? = nil, overridden: Bool = false, message: String? = nil) {
            self.position = position
            self.kind = kind
            self.outcome = outcome
            self.seconds = seconds
            self.overridden = overridden
            self.message = message
        }
    }

    /// A measurement stage after the steps.
    public struct Stage: Sendable, Hashable, Codable {
        /// "quality", "peaks", "integrations", "fits", "bands" or "quantification".
        public var name: String
        public var seconds: Double

        public init(name: String, seconds: Double) {
            self.name = name
            self.seconds = seconds
        }
    }

    /// The result's id (``BatchItemResult/id``).
    public var id: UUID
    public var name: String
    /// The project entry the spectrum came from, when it did.
    public var entryID: UUID?
    /// The file the spectrum was read from, when known.
    public var sourceFile: String?
    /// ``BatchItemResult/Status`` raw value: ok, flagged or failed.
    public var status: String
    /// Wall-clock seconds for the whole spectrum.
    public var seconds: Double
    public var steps: [Step]
    public var stages: [Stage]
    /// Things worth knowing that are not flags: a skipped or overridden step, a
    /// stopped run.
    public var notes: [String]
    /// Flag messages that do not fail the result (flagged).
    public var warnings: [String]
    /// Every flag message, as the results table lists them.
    public var flags: [String]
    /// Which chunk ran the spectrum, from 1, in a run made in chunks.
    public var chunk: Int?
    /// True when the run was stopped while this spectrum was running, so its
    /// result is incomplete.
    public var stopped: Bool
    /// What identifies the input across runs when the caller knows better than
    /// ``resumeKey`` would guess (the command line's file path); nil otherwise.
    public var key: String?

    public init(
        id: UUID, name: String, entryID: UUID? = nil, sourceFile: String? = nil, status: String = BatchItemResult.Status.ok.rawValue,
        seconds: Double = 0, steps: [Step] = [], stages: [Stage] = [], notes: [String] = [], warnings: [String] = [],
        flags: [String] = [], chunk: Int? = nil, stopped: Bool = false
    ) {
        self.id = id
        self.name = name
        self.entryID = entryID
        self.sourceFile = sourceFile
        self.status = status
        self.seconds = seconds
        self.steps = steps
        self.stages = stages
        self.notes = notes
        self.warnings = warnings
        self.flags = flags
        self.chunk = chunk
        self.stopped = stopped
    }

    /// What identifies the spectrum across runs, for `recipe run --resume`: its
    /// project entry, else the file it came from and its name.
    public var resumeKey: String {
        if let key { return key }
        if let entryID { return "entry:" + entryID.uuidString.lowercased() }
        return "file:" + (sourceFile ?? "") + "|" + name
    }

    public static func resumeKey(name: String, entryID: UUID?, sourceFile: String?) -> String {
        BatchItemLog(id: UUID(), name: name, entryID: entryID, sourceFile: sourceFile).resumeKey
    }

    /// Seconds spent in steps that ran.
    public var stepSeconds: Double { steps.compactMap(\.seconds).reduce(0, +) }

    /// The step or stage that took longest: "step 1 (baselineAsLS)" or "fit C=O".
    public var slowest: (label: String, seconds: Double)? {
        let candidates = steps.compactMap { step in step.seconds.map { ("step \(step.position) (\(step.kind))", $0) } }
            + stages.map { ($0.name, $0.seconds) }
        return candidates.max { $0.1 < $1.1 }.map { (label: $0.0, seconds: $0.1) }
    }
}

/// Times parts of a recipe run. A plain value so ``RecipeRunner`` stays a pure
/// function; the clock is the monotonic one, so a change of wall-clock time
/// during a run does not distort the timings.
struct BatchLogRecorder {
    var log: BatchItemLog
    private let clock = ContinuousClock()
    private let start: ContinuousClock.Instant

    init(id: UUID, name: String) {
        log = BatchItemLog(id: id, name: name)
        start = clock.now
    }

    /// Runs `body` and returns its value with the seconds it took.
    func timed<T>(_ body: () throws -> T) rethrows -> (T, Double) {
        let begin = clock.now
        let value = try body()
        return (value, Self.seconds(clock.now - begin))
    }

    /// Runs a throwing `body` and returns its outcome with the seconds it took,
    /// whether it threw or not.
    func timedResult<T>(_ body: () throws -> T) -> (Result<T, any Error>, Double) {
        timed { Result { try body() } }
    }

    /// Runs `body` and logs it as stage `name`.
    mutating func stage<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        let (value, seconds) = try timed(body)
        log.stages.append(BatchItemLog.Stage(name: name, seconds: seconds))
        return value
    }

    /// The log for `result`, with the total time and its flags.
    mutating func finish(_ result: BatchItemResult, stopped: Bool) -> BatchItemLog {
        log.seconds = Self.seconds(clock.now - start)
        log.status = result.status.rawValue
        log.flags = result.flags.map(\.message)
        log.warnings = result.flags.filter { !$0.failsResult }.map(\.message)
        log.stopped = stopped
        if stopped { log.notes.append("The run was stopped while this spectrum was running; its result is incomplete.") }
        return log
    }

    static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

extension BatchFlag {
    /// True for flags that fail the result rather than flag it.
    public var failsResult: Bool {
        switch self {
        case .stepFailed, .newerRecipeSchema, .invalidOverride, .groupFailed: true
        default: false
        }
    }
}

/// A whole recipe run's log, saved as `run-log.json` beside the results. In a run
/// made in chunks (`recipe run --chunk`) it is rewritten after every chunk and is
/// what `--resume` continues from.
public struct BatchRunLog: Sendable, Hashable, Codable {
    public static let fileName = "run-log.json"
    /// Bump when the JSON's shape changes.
    public static let currentVersion = 1

    public struct RecipeID: Sendable, Hashable, Codable {
        public var id: UUID
        public var name: String
        public var version: Int

        public init(id: UUID, name: String, version: Int) {
            self.id = id
            self.name = name
            self.version = version
        }
    }

    /// One chunk of a run made in chunks.
    public struct Chunk: Sendable, Hashable, Codable {
        /// From 1.
        public var number: Int
        public var spectra: Int
        /// The files this chunk wrote, by name, in the results' folder.
        public var outputs: [String]
        public var finishedAt: Date

        public init(number: Int, spectra: Int, outputs: [String], finishedAt: Date) {
            self.number = number
            self.spectra = spectra
            self.outputs = outputs
            self.finishedAt = finishedAt
        }
    }

    public var formatVersion: Int
    public var tool: ExportManifest.Tool
    public var recipe: RecipeID
    public var startedAt: Date
    /// When the last spectrum finished; nil while a run in chunks is unfinished.
    public var finishedAt: Date?
    /// Spectra per chunk, in a run made in chunks.
    public var chunkSize: Int?
    /// How many spectra the run covers, including any not reached yet.
    public var planned: Int
    public var chunks: [Chunk]
    public var items: [BatchItemLog]
    /// True when the run was stopped before every spectrum ran.
    public var stopped: Bool
    /// The resume key of every input the run covers, in order, so a resumed run
    /// can check that it was given the same inputs. Nil when not recorded.
    public var inputKeys: [String]?
    /// The run's other settings that change results (the command line's
    /// overrides file, by hash), so a resume with different ones is refused.
    public var settings: String?
    /// The results' file name as given to `--output` (without its folder), so a
    /// resume under another name, which would split the part files, is refused.
    public var outputName: String?
    /// The `--format` the results were written in, so a resume cannot mix formats under one extension.
    public var outputFormat: String?
    /// A hash of the recipe's full contents, since a recipe file can be edited in place
    /// without changing its id or version.
    public var recipeFingerprint: String?
    /// A hash of what the inputs contain (file bytes and import options, project
    /// contents), so inputs edited in place between a run and its resume are refused.
    public var inputFingerprint: String?

    public init(
        tool: ExportManifest.Tool, recipe: Recipe, startedAt: Date, finishedAt: Date? = nil, chunkSize: Int? = nil,
        planned: Int, chunks: [Chunk] = [], items: [BatchItemLog] = [], stopped: Bool = false
    ) {
        formatVersion = Self.currentVersion
        self.tool = tool
        self.recipe = RecipeID(id: recipe.id, name: recipe.name, version: recipe.version)
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.chunkSize = chunkSize
        self.planned = planned
        self.chunks = chunks
        self.items = items
        self.stopped = stopped
    }

    /// Counts of ok, flagged and failed spectra.
    public var counts: (ok: Int, flagged: Int, failed: Int) {
        items.reduce(into: (0, 0, 0)) { totals, item in
            switch BatchItemResult.Status(rawValue: item.status) {
            case .ok: totals.0 += 1
            case .flagged: totals.1 += 1
            case .failed, nil: totals.2 += 1
            }
        }
    }

    /// Seconds spent on spectra, added up.
    public var totalSeconds: Double { items.map(\.seconds).reduce(0, +) }

    /// The resume keys of the spectra already logged.
    public var doneKeys: Set<String> { Set(items.filter { !$0.stopped }.map(\.resumeKey)) }

    /// Pretty-printed JSON with sorted keys, ISO 8601 dates and a final newline.
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }

    /// Reads a log; one from a newer SpectrumKit is refused, since resuming from
    /// fields this build cannot read could run spectra twice or skip some.
    public static func decode(_ data: Data) throws -> BatchRunLog {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let log = try decoder.decode(BatchRunLog.self, from: data)
        guard log.formatVersion <= currentVersion else { throw BatchRunLogError.newerFormat(log.formatVersion) }
        return log
    }

    /// "run-log.json", or "run-log 2.json" and so on when the folder already holds
    /// that name, ignoring case. An earlier run's log is never replaced.
    public static func fileName(avoiding taken: Set<String>) -> String {
        let taken = Set(taken.map { $0.lowercased() })
        var name = fileName
        var number = 1
        while taken.contains(name.lowercased()) {
            number += 1
            name = "run-log \(number).json"
        }
        return name
    }

    /// Writes the log into `folder` under a free name (``fileName(avoiding:)``),
    /// never replacing a file, and returns the name used.
    public func write(into folder: URL) throws -> String {
        let data = try jsonData()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var taken = try NoOverwriteWriting.existingNames(in: folder)
        while true {
            let name = Self.fileName(avoiding: taken)
            if try NoOverwriteWriting.create(data, at: folder.appendingPathComponent(name)) { return name }
            taken.insert(name)
        }
    }
}

public enum BatchRunLogError: Error, Equatable, CustomStringConvertible {
    case newerFormat(Int)

    public var description: String {
        switch self {
        case let .newerFormat(version):
            "The run log was written by a newer SpectrumKit (log format \(version); this build reads up to \(BatchRunLog.currentVersion))"
        }
    }
}
