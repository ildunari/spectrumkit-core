import Foundation
import SpectrumCore

/// Reads and writes `.spectrumkit` project packages: a folder holding
/// `project.json` and `originals/<source file id>` (docs/data-model.md). The app
/// writes the same layout through `FileWrapper`; this uses plain file calls so it
/// works on Linux too.
enum ProjectStore {
    static let fileExtension = "spectrumkit"

    /// A folder with a `project.json` inside, or any path ending in `.spectrumkit`.
    static func isProject(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return url.pathExtension.lowercased() == fileExtension
        }
        guard isDirectory.boolValue else { return false }
        return url.pathExtension.lowercased() == fileExtension
            || FileManager.default.fileExists(atPath: url.appendingPathComponent(ProjectArchive.projectFileName).path)
    }

    static func read(_ url: URL) throws -> Project {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            if let backup = interruptedSaveBackup(for: url) {
                throw CLIError("\(url.path) is missing, but a save that was interrupted left the project at \(backup.path). Rename that folder back to \(url.lastPathComponent) to recover it.")
            }
            throw CLIError("\(url.path) is not a SpectrumKit project folder.")
        }
        let jsonURL = url.appendingPathComponent(ProjectArchive.projectFileName)
        guard let json = manager.contents(atPath: jsonURL.path) else {
            throw CLIError("The project \(url.lastPathComponent) is missing its project.json file.")
        }
        var originals: [UUID: Data] = [:]
        let originalsURL = url.appendingPathComponent(ProjectArchive.originalsDirectoryName)
        for name in (try? manager.contentsOfDirectory(atPath: originalsURL.path)) ?? [] {
            // Stray files such as .DS_Store have no id and are skipped.
            guard let id = ProjectArchive.sourceFileID(forOriginalFileName: name),
                  let bytes = manager.contents(atPath: originalsURL.appendingPathComponent(name).path)
            else { continue }
            originals[id] = bytes
        }
        return try ProjectArchive(projectJSON: json, originals: originals).decodeProject()
    }

    /// Writes the whole package into a new folder next to `url`, then swaps it in,
    /// so a failure halfway never leaves a half-written project.
    ///
    /// The swap is two renames: the old package to a hidden `.<name>.previous-<id>`
    /// folder, then the new one into place. A crash between them leaves no project at
    /// `url` but the old one intact under the backup name; `read` finds it and says
    /// how to recover. If putting the backup back fails, the error names it too.
    /// `moveIntoPlace` is the second rename; tests replace it to fail on purpose.
    static func write(
        _ project: Project,
        to url: URL,
        moveIntoPlace: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
    ) throws {
        let archive = try ProjectArchive(project: project)
        let manager = FileManager.default
        let target = resolvedTarget(url)
        let parent = target.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".\(target.lastPathComponent).saving-\(UUID().uuidString)")
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try archive.projectJSON.write(to: staging.appendingPathComponent(ProjectArchive.projectFileName))
            let originalsURL = staging.appendingPathComponent(ProjectArchive.originalsDirectoryName)
            try manager.createDirectory(at: originalsURL, withIntermediateDirectories: true)
            for (id, bytes) in archive.originals {
                try bytes.write(to: originalsURL.appendingPathComponent(ProjectArchive.originalFileName(for: id)))
            }
            if manager.fileExists(atPath: target.path) {
                let previous = parent.appendingPathComponent(".\(target.lastPathComponent).previous-\(UUID().uuidString)")
                try manager.moveItem(at: target, to: previous)
                do {
                    try moveIntoPlace(staging, target)
                } catch {
                    do {
                        try manager.moveItem(at: previous, to: target)
                    } catch {
                        throw CLIError("Saving \(target.lastPathComponent) failed, and the previous version could not be put back. It is intact at \(previous.path); rename it to \(target.lastPathComponent).")
                    }
                    throw error
                }
                try? manager.removeItem(at: previous)
            } else {
                try manager.moveItem(at: staging, to: target)
            }
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    /// Follows symbolic links at `url` (including relative, chained and dangling
    /// links) so an atomic swap updates the target package without replacing the link.
    static func resolvedTarget(_ url: URL) -> URL {
        let manager = FileManager.default
        var current = url.standardizedFileURL
        for _ in 0..<40 {
            guard let destination = try? manager.destinationOfSymbolicLink(atPath: current.path) else {
                break
            }
            if destination.hasPrefix("/") {
                current = URL(fileURLWithPath: destination).standardizedFileURL
            } else {
                current = current.deletingLastPathComponent().appendingPathComponent(destination).standardizedFileURL
            }
        }
        return current
    }

    /// The newest `.<name>.previous-<id>` backup next to a missing project, left by
    /// a save interrupted between its two renames.
    static func interruptedSaveBackup(for url: URL) -> URL? {
        let target = resolvedTarget(url)
        let parent = target.deletingLastPathComponent()
        let prefix = ".\(target.lastPathComponent).previous-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) }
            .map { parent.appendingPathComponent($0) }
            .max { modificationDate($0) < modificationDate($1) }
    }

    private static func modificationDate(_ url: URL) -> Date {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.modificationDate] as? Date ?? .distantPast
    }

    /// Entries named by `--entry` (name or id, case-insensitive name match), or
    /// every entry when none are given.
    static func select(_ references: [String], in project: Project, projectName: String) throws -> [SpectrumEntry] {
        guard !references.isEmpty else { return project.entries }
        return try references.map { try entry($0, in: project, projectName: projectName) }
    }

    /// Looks up an entry by id or name, returning `nil` when no entry matches.
    /// Still throws when more than one entry shares `reference`, so callers that
    /// fall back to file paths never hide a duplicate-name ambiguity.
    static func findEntry(_ reference: String, in project: Project, projectName: String) throws -> SpectrumEntry? {
        if let id = UUID(uuidString: reference), let entry = project.entries.first(where: { $0.id == id }) {
            return entry
        }
        let matches = project.entries.filter { $0.name == reference }
        let found = matches.isEmpty
            ? project.entries.filter { $0.name.caseInsensitiveCompare(reference) == .orderedSame }
            : matches
        guard let entry = found.first else { return nil }
        guard found.count == 1 else {
            throw CLIError("\(projectName) has \(found.count) spectra named \"\(reference)\"; use the entry id instead.")
        }
        return entry
    }

    static func entry(_ reference: String, in project: Project, projectName: String) throws -> SpectrumEntry {
        guard let entry = try findEntry(reference, in: project, projectName: projectName) else {
            throw CLIError("\(projectName) has no spectrum named \"\(reference)\". Run `spectrumkit project list \(projectName)` to see them.")
        }
        return entry
    }

    /// Adds decoded files to a project the way the app's import does: one source file
    /// record and stored original per file, one entry per spectrum. `keep` limits the
    /// spectra added (by spectrum id); a file with none of them is left out.
    @discardableResult
    static func add(_ files: [DecodedFile], to project: inout Project, folderID: UUID? = nil, keep: Set<UUID>? = nil) -> [SpectrumEntry] {
        var added: [SpectrumEntry] = []
        for file in files {
            let items = file.items.filter { keep?.contains($0.spectrum.id) ?? true }
            guard !items.isEmpty else { continue }
            project.sourceFiles.append(file.sourceFile)
            project.originals[file.sourceFile.id] = file.data
            for item in items {
                let entry = SpectrumEntry(
                    spectrum: item.spectrum,
                    origin: .imported(sourceFileID: file.sourceFile.id),
                    folderID: folderID,
                    color: .series(project.entries.count)
                )
                project.entries.append(entry)
                added.append(entry)
            }
        }
        return added
    }
}
