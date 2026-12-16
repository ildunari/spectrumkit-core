import Foundation

// The evidence bundle: a folder holding evidence.json, evidence.html, for an
// internal report copies of the inputs under inputs/, and checksums.json with the
// SHA-256 of every other file. This type only turns a project into those bytes
// and checks them again; reading and writing the folder is the caller's job, so
// it stays free of file-system code. Verification results are in
// EvidenceVerification.swift.

public enum EvidenceBundle {
    public static let htmlFileName = "evidence.html"
    public static let checksumsFileName = "checksums.json"
    public static let inputsDirectoryName = "inputs"

    /// Where an internal bundle keeps its copy of `input`: the input id keeps two
    /// files with one name apart.
    public static func inputPath(for input: ExportManifest.Input) -> String {
        inputsDirectoryName + "/" + (input.id ?? "input") + "-" + ExportFileName.sanitized(input.fileName, fallback: "input")
    }

    /// The report and every file of its bundle, by path inside the bundle.
    public static func make(project: Project, options: EvidenceOptions) throws -> (report: EvidenceReport, files: [String: Data]) {
        var report = EvidenceReport(project: project, options: options)
        if options.disclosure == .shared { report = try report.sweptForSharing() }
        var files: [String: Data] = [:]
        // The bytes behind each bundled input: originals by source id, then the
        // project file and run log by the formats the builder gave them.
        for input in report.inputs {
            guard let id = input.id, let path = report.bundledInputs[id] else { continue }
            let bytes: Data?
            if let source = input.sourceFileID {
                bytes = project.originals[source]
            } else if input.format == "spectrumkitProject" {
                bytes = options.projectJSON
            } else if input.format == "batchRunLog" {
                bytes = options.runLog?.data
            } else {
                bytes = nil
            }
            if let bytes { files[path] = bytes }
        }
        files[EvidenceReport.fileName] = try report.jsonData()
        files[htmlFileName] = Data(EvidenceHTMLWriter.html(report).utf8)
        files[checksumsFileName] = try EvidenceChecksums(files: files).jsonData()
        return (report, files)
    }

    /// Checks a bundle read back from disk (`files` by path inside the bundle):
    /// every file against checksums.json, every bundled input against the hash the
    /// report lists, and with `project`, the report's inputs against that
    /// project's stored originals. Detects a changed, missing or added file; it
    /// cannot detect a bundle whose checksums were recomputed after a change.
    public static func verify(files: [String: Data], project: Project? = nil) -> EvidenceVerification {
        var result = EvidenceVerification()
        guard let checksumData = files[checksumsFileName], let checksums = try? EvidenceChecksums.decode(checksumData) else {
            result.notes.append("\(checksumsFileName) is missing or unreadable, so no file could be checked.")
            result.verified = false
            return result
        }
        let listed = Set(checksums.files.map(\.path))
        for file in checksums.files {
            guard let data = files[file.path] else {
                result.files.append(.init(path: file.path, status: .missing, expected: file.sha256, found: nil))
                continue
            }
            let found = SHA256Digest.hex(data)
            result.files.append(.init(path: file.path, status: found == file.sha256 ? .match : .mismatch, expected: file.sha256, found: found))
        }
        for path in files.keys.sorted() where path != checksumsFileName && !listed.contains(path) {
            result.files.append(.init(path: path, status: .notListed, expected: nil, found: SHA256Digest.hex(files[path]!)))
        }

        guard let reportData = files[EvidenceReport.fileName], let report = try? EvidenceReport.decode(reportData) else {
            result.notes.append("\(EvidenceReport.fileName) is missing or unreadable, so the inputs could not be checked.")
            result.verified = false
            return result
        }
        guard report.evidenceVersion <= EvidenceReport.currentVersion else {
            result.notes.append("The report was written by a newer SpectrumKit (evidence version \(report.evidenceVersion)).")
            result.verified = false
            return result
        }
        for input in report.inputs {
            let id = input.id ?? ""
            if let path = report.bundledInputs[id] {
                let found = files[path].map(SHA256Digest.hex)
                result.inputs.append(.init(
                    inputID: id, fileName: input.fileName, against: "bundle",
                    status: found == nil ? .missing : (found == input.sha256 ? .match : .mismatch), expected: input.sha256, found: found
                ))
            }
            if let project, let source = input.sourceFileID {
                let found = project.originals[source].map(SHA256Digest.hex)
                result.inputs.append(.init(
                    inputID: id, fileName: input.fileName, against: "project",
                    status: found == nil ? .missing : (found == input.sha256 ? .match : .mismatch), expected: input.sha256, found: found
                ))
            }
            if report.bundledInputs[id] == nil, project == nil || input.sourceFileID == nil {
                result.inputs.append(.init(inputID: id, fileName: input.fileName, against: "none", status: .notIncluded, expected: input.sha256, found: nil))
            }
        }
        if result.inputs.contains(where: { $0.status == .notIncluded }) {
            result.notes.append("Some inputs are not in the bundle (a shared report); their hashes were not re-checked. Give --project to check originals against a project.")
        }
        if result.files.contains(where: { $0.status == .notListed }) {
            result.notes.append("The folder holds files checksums.json does not list, so verification fails: they are not part of the evidence and may be left over from an earlier bundle.")
        }
        let failed: Set<EvidenceVerification.Status> = [.mismatch, .missing, .notListed]
        result.verified = !result.files.contains { failed.contains($0.status) } && !result.inputs.contains { failed.contains($0.status) }
        result.notes.append("A match shows the files are unchanged since checksums.json was written; it does not show the results are valid.")
        return result
    }
}

/// `checksums.json`: the SHA-256 of every other file in an evidence bundle.
public struct EvidenceChecksums: Sendable, Hashable, Codable {
    public static let currentVersion = 1

    public struct File: Sendable, Hashable, Codable {
        public var path: String
        public var sha256: String
        public var byteCount: Int
    }

    public var checksumsVersion: Int
    public var algorithm: String
    public var note: String
    public var files: [File]

    public init(files: [String: Data]) {
        checksumsVersion = Self.currentVersion
        algorithm = "SHA-256"
        note = "Hashes show the files are unchanged since this list was written. They are not a signature or a trusted timestamp, and they do not show that any result is valid."
        self.files = files.keys.sorted().map { File(path: $0, sha256: SHA256Digest.hex(files[$0]!), byteCount: files[$0]!.count) }
    }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }

    public static func decode(_ data: Data) throws -> EvidenceChecksums {
        try JSONDecoder().decode(EvidenceChecksums.self, from: data)
    }
}
