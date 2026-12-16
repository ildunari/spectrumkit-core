import Foundation

/// What choosing or dropping files and folders for import comes to: the files to
/// read, in order, and what to tell the user about the folders.
public struct ImportFolderExpansion: Sendable, Equatable {
    /// Files to import. A file given directly stays where it was given and is never
    /// filtered; a folder contributes the importable files under it, sorted by path.
    public var files: [URL]
    /// Folders that held no file any reader imports.
    public var emptyFolders: [URL]
    /// True when a folder held more importable files than the cap, and the rest
    /// were left out.
    public var truncated: Bool
    /// The cap that applied.
    public var limit: Int

    public init(files: [URL] = [], emptyFolders: [URL] = [], truncated: Bool = false, limit: Int) {
        self.files = files
        self.emptyFolders = emptyFolders
        self.truncated = truncated
        self.limit = limit
    }

    /// Plain-language notes for the user, one per condition; empty when all is well.
    public var notices: [String] {
        var notes: [String] = []
        if !emptyFolders.isEmpty {
            let names = emptyFolders.map { "“\($0.lastPathComponent)”" }.joined(separator: ", ")
            let place = emptyFolders.count == 1 ? "the folder \(names)" : "these folders: \(names)"
            notes.append("No spectrum files were found in \(place). SpectrumKit reads \(ImportFolderWalker.formatSummary).")
        }
        if truncated {
            notes.append("The folders hold more than \(limit.formatted()) spectrum files, so only the first \(limit.formatted()) (by path) were imported.")
        }
        return notes
    }
}

/// Expands folders into the files an import reads. Used by the app's open panel and
/// drop target and by `spectrumkit import`, so both see the same files.
///
/// A folder is walked recursively. Files and folders whose names start with a dot,
/// and anything the system marks hidden, are skipped; so are packages (a
/// `.spectrumkit` project, an app bundle) and symbolic links to folders, which could
/// loop. A file is picked up when its extension belongs to an ``ImportFormat``
/// (the same list the open panel offers, in any case), or is named in
/// `additionalExtensions`; the contents still decide which reader runs.
public enum ImportFolderWalker {
    /// The most files a folder import takes. Importing is not instant; a folder
    /// of tens of thousands of files is more likely a wrong choice than a wish.
    public static let defaultLimit = 2000

    /// What the readers accept, for messages.
    public static let formatSummary =
        "CSV, TSV and text tables, PerkinElmer .sp, Galactic .spc, Bruker OPUS, Thermo OMNIC .spa/.spg, JCAMP-DX, Renishaw .wdf, Princeton .spe and Andor .sif files"

    /// Expands `urls`, keeping their order. A path given twice, directly or through a
    /// folder, is read once.
    public static func expand(
        _ urls: [URL], limit: Int = defaultLimit, additionalExtensions: Set<String> = []
    ) -> ImportFolderExpansion {
        var result = ImportFolderExpansion(limit: limit)
        var seen: Set<String> = []
        var remaining = limit
        for url in urls {
            guard isFolder(url) else {
                if seen.insert(url.standardizedFileURL.path).inserted { result.files.append(url) }
                continue
            }
            let walk = importableFiles(under: url, additionalExtensions: additionalExtensions)
            // Drop paths already taken before capping, so a duplicate never hides a
            // cut and the kept files are the first unseen ones by path.
            let fresh = walk.files.filter { !seen.contains($0.standardizedFileURL.path) }
            if walk.files.isEmpty { result.emptyFolders.append(url) }
            let kept = fresh.prefix(remaining)
            if fresh.count > kept.count || walk.stoppedEarly { result.truncated = true }
            for file in kept {
                seen.insert(file.standardizedFileURL.path)
                result.files.append(file)
            }
            remaining -= kept.count
        }
        return result
    }

    /// The most importable files one folder walk collects before it stops. The walk
    /// order is arbitrary, so the whole folder is read before sorting; this bound only
    /// guards against a runaway tree, far above any cap the importer applies.
    static let walkBound = 200_000

    /// Folder extensions treated as packages even where the system does not say so
    /// (Linux has no package flag): projects and common bundles.
    static let packageExtensions: Set<String> = ["spectrumkit", "app", "bundle", "framework", "plugin", "pkg"]

    /// The importable files under `folder`, sorted by path. `stoppedEarly` is true
    /// when the walk hit ``walkBound`` and the order may then miss files.
    static func importableFiles(
        under folder: URL, additionalExtensions: Set<String> = []
    ) -> (files: [URL], stoppedEarly: Bool) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        guard let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return ([], false) }
        var stoppedEarly = false
        var files: [URL] = []
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                // A linked folder could point back up the tree. Packages are skipped
                // here too, because Linux's enumerator ignores `.skipsPackageDescendants`
                // (a `.spectrumkit` project would otherwise give up its originals).
                if values?.isSymbolicLink == true || values?.isPackage == true
                    || packageExtensions.contains(url.pathExtension.lowercased()) {
                    walker.skipDescendants()
                }
                continue
            }
            guard values?.isPackage != true else { continue }
            let ext = url.pathExtension
            guard ImportFormat.isImportable(fileExtension: ext) || additionalExtensions.contains(ext.lowercased()) else { continue }
            files.append(url)
            if files.count >= walkBound { stoppedEarly = true; break }
        }
        let relative = { (url: URL) in String(url.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count)) }
        let sorted = files.sorted { lhs, rhs in
            let order = relative(lhs).compare(relative(rhs), options: [.numeric, .caseInsensitive])
            return order == .orderedSame ? lhs.path < rhs.path : order == .orderedAscending
        }
        return (sorted, stoppedEarly)
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        // A package given directly (a project) is a file to its owner, not a folder.
        return (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage != true
    }
}
