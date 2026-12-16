import Foundation

// What an evidence report (EvidenceReport.swift) is built with.

/// Who the report is for.
public enum EvidenceDisclosure: String, Sendable, Hashable, Codable, CaseIterable {
    /// For the lab's own records: paths, the project file and the original files
    /// are included, so the bundle can be replayed.
    case internalUse = "internal"
    /// For sending to someone else: absolute paths and raw spectra are left out,
    /// and the report says so. The hashes stay, so a holder of the files can check them.
    case shared
}

/// A recipe run log to include with the project.
public struct EvidenceRunLogInput: Sendable {
    public var log: BatchRunLog
    /// The file's bytes as read, for its hash and the bundle copy.
    public var data: Data
    public var fileName: String
    public var path: String?

    public init(log: BatchRunLog, data: Data, fileName: String = BatchRunLog.fileName, path: String? = nil) {
        self.log = log
        self.data = data
        self.fileName = fileName
        self.path = path
    }
}

public struct EvidenceOptions: Sendable {
    public var tool: ExportManifest.Tool
    /// A build identifier (a commit, a build number) when the caller knows one.
    public var build: String?
    public var generatedAt: Date
    public var disclosure: EvidenceDisclosure
    /// The project's name, such as "Study.spectrumkit".
    public var projectName: String
    /// Where the project was read from. Left out of a shared report.
    public var projectPath: String?
    /// `project.json` as read from disk, to hash and (internal reports) copy.
    public var projectJSON: Data?
    public var runLog: EvidenceRunLogInput?
    /// The reference library, to name the references the project used and give
    /// their source and license. nil leaves those not assessed.
    public var library: [ReferenceEntry]?

    public init(
        tool: ExportManifest.Tool, build: String? = nil, generatedAt: Date = Date(), disclosure: EvidenceDisclosure = .internalUse,
        projectName: String, projectPath: String? = nil, projectJSON: Data? = nil, runLog: EvidenceRunLogInput? = nil,
        library: [ReferenceEntry]? = nil
    ) {
        self.tool = tool
        self.build = build
        self.generatedAt = generatedAt
        self.disclosure = disclosure
        self.projectName = projectName
        self.projectPath = projectPath
        self.projectJSON = projectJSON
        self.runLog = runLog
        self.library = library
    }
}
