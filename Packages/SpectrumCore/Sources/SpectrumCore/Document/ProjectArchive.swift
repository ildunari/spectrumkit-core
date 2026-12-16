import Foundation

/// The contents of a project document package, as plain data.
///
/// The package on disk looks like this (docs/data-model.md, "Project document"):
///
/// ```text
/// Project.spectrumkit/
///   project.json      everything in `Project` except the original bytes
///   originals/        one file per SourceFile, named by its id
/// ```
///
/// This type only converts between a `Project` and those bytes. Reading and writing
/// the folder (`FileWrapper`, `ReferenceFileDocument`) is the app's job, which keeps
/// this code free of Apple-only APIs so it builds and tests on Linux.
public struct ProjectArchive: Sendable, Hashable {
    public static let projectFileName = "project.json"
    public static let originalsDirectoryName = "originals"

    /// Contents of `project.json`.
    public var projectJSON: Data
    /// Original file bytes by `SourceFile.id`; each goes to
    /// `originals/<originalFileName(for:)>`.
    public var originals: [UUID: Data]

    public init(projectJSON: Data, originals: [UUID: Data]) {
        self.projectJSON = projectJSON
        self.originals = originals
    }

    /// File name of an original inside `originals/`.
    public static func originalFileName(for id: UUID) -> String {
        id.uuidString
    }

    /// Reads a name from `originals/` back into an id; nil for stray files such as
    /// `.DS_Store`.
    public static func sourceFileID(forOriginalFileName name: String) -> UUID? {
        UUID(uuidString: name)
    }

    // MARK: Encode

    public init(project: Project) throws(ProjectArchiveError) {
        guard project.formatVersion <= Project.currentFormatVersion else {
            throw .newerFormatVersion(found: project.formatVersion, supported: Project.currentFormatVersion)
        }
        guard project.formatVersion >= 1 else { throw .invalidFormatVersion(project.formatVersion) }
        let encoder = JSONEncoder()
        // Sorted keys keep saves of an unchanged project byte-identical, which
        // keeps Versions and Git diffs quiet. Not pretty-printed: a 3 600-point
        // spectrum would become 7 200 lines.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // The default date encoding stores the exact Double, so dates round-trip
        // without losing sub-second precision.
        encoder.dateEncodingStrategy = .deferredToDate

        var project = project
        project.formatVersion = Project.currentFormatVersion
        do {
            projectJSON = try encoder.encode(project)
        } catch {
            throw .encodingFailed(String(describing: error))
        }
        originals = project.originals
    }

    // MARK: Decode

    public func decodeProject() throws(ProjectArchiveError) -> Project {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate

        // Read the version on its own first, so a newer file gets a clear message
        // instead of whatever decoding error its new layout happens to cause.
        let probe: VersionProbe
        do {
            probe = try decoder.decode(VersionProbe.self, from: projectJSON)
        } catch {
            throw .unreadableProjectJSON(String(describing: error))
        }
        guard let version = probe.formatVersion else { throw .missingFormatVersion }
        guard version <= Project.currentFormatVersion else {
            throw .newerFormatVersion(found: version, supported: Project.currentFormatVersion)
        }
        guard version >= 1 else { throw .invalidFormatVersion(version) }
        // Format 1 uses the same known field representation and defaulted additions.
        // Version 2 is a writer-safety boundary: format-1 apps must refuse a new
        // save instead of discarding annotations, styles and later metadata.
        // Version 3 similarly protects editable fit drafts from format-2 writers,
        // and version 4 labelling and view control from format-3 writers. Saves
        // without format-4 fields still write 3 (`Project.writtenFormatVersion`).

        var project: Project
        do {
            project = try decoder.decode(Project.self, from: projectJSON)
        } catch {
            throw .unreadableProjectJSON(String(describing: error))
        }

        for source in project.sourceFiles {
            guard let bytes = originals[source.id] else { throw .missingOriginal(source.id) }
            guard bytes.count == source.byteCount else {
                throw .originalSizeMismatch(source.id, expected: source.byteCount, found: bytes.count)
            }
        }
        try ProjectIntegrity.check(project)
        // A damaged file can give two entries one spectrum id; split them so the
        // window does not treat them as one spectrum.
        project.repairSharedSpectrumIDs()
        // Older saves keyed the app's band labels by spectrum id; bring them to the
        // entry id everything else uses (`BandAssignmentOwner.swift`).
        project.normalizeAssignmentEntryIDs()

        project.formatVersion = Project.currentFormatVersion
        project.originals = originals
        return project
    }

    private struct VersionProbe: Decodable {
        var formatVersion: Int?
    }
}

public enum ProjectArchiveError: Error, Hashable, Sendable {
    /// The file was saved by a newer app. Opening it could lose data, so the app
    /// refuses and asks the user to update.
    case newerFormatVersion(found: Int, supported: Int)
    case invalidFormatVersion(Int)
    case missingFormatVersion
    case unreadableProjectJSON(String)
    case missingOriginal(UUID)
    case originalSizeMismatch(UUID, expected: Int, found: Int)
    case missingSourceFile(entryID: UUID, sourceFileID: UUID)
    case duplicateEntryID(UUID)
    case duplicateSourceFileID(UUID)
    case duplicateFitDraftEntryID(UUID)
    /// A peak list, fit or assignment names a spectrum that is not in the project.
    case missingEntry(UUID, referencedBy: EntryReference)
    case encodingFailed(String)
}

extension ProjectArchiveError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .newerFormatVersion(let found, let supported):
            "This project was saved by a newer version of SpectrumKit (format \(found); this version reads up to format \(supported)). Update SpectrumKit to open it."
        case .invalidFormatVersion(let version):
            "This project file has an invalid format version (\(version))."
        case .missingFormatVersion:
            "This project file has no format version, so it is not a SpectrumKit project or it is damaged."
        case .unreadableProjectJSON(let detail):
            "The project file is damaged and could not be read. \(detail)"
        case .missingOriginal(let id):
            "The original data file \(id.uuidString) is missing from the project."
        case .originalSizeMismatch(let id, let expected, let found):
            "The original data file \(id.uuidString) is damaged (expected \(expected) bytes, found \(found))."
        case .missingSourceFile(let entryID, let sourceFileID):
            "Spectrum \(entryID.uuidString) refers to a source file \(sourceFileID.uuidString) that is not in the project."
        case .duplicateEntryID(let id):
            "The project file is damaged: spectrum \(id.uuidString) appears more than once."
        case .duplicateSourceFileID(let id):
            "The project file is damaged: source file \(id.uuidString) appears more than once."
        case .duplicateFitDraftEntryID(let id):
            "The project file is damaged: spectrum \(id.uuidString) has more than one fit draft."
        case .missingEntry(let id, let reference):
            "The project file is damaged: \(reference.phrase) spectrum \(id.uuidString), which is not in the project."
        case .encodingFailed(let detail):
            "The project could not be saved. \(detail)"
        }
    }
}
