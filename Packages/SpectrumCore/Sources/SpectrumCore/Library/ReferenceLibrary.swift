import Foundation

/// The reference spectra a sample is searched against: the entries bundled with
/// SpectrumKit plus the user's own, each kept as one JSON file per entry.
///
/// The user's library is a folder in Application Support (the app chooses it; the
/// CLI's `--library` names one). One file per entry means adding a reference never
/// rewrites the others, and a damaged file costs one entry, not the library.
public struct ReferenceLibrary: Sendable, Hashable {
    public private(set) var entries: [ReferenceEntry]
    /// Files that could not be read, with the reason. Their entries are left out.
    public private(set) var problems: [ReferenceLibraryProblem]

    public init(entries: [ReferenceEntry] = [], problems: [ReferenceLibraryProblem] = []) {
        self.entries = entries
        self.problems = problems
    }

    /// Bundled entries first, then the user's; a user entry with a bundled id is
    /// reported instead of hiding the bundled one.
    public static func merged(_ bundled: ReferenceLibrary, _ user: ReferenceLibrary) -> ReferenceLibrary {
        let bundledIDs = Set(bundled.entries.map(\.id))
        var problems = bundled.problems + user.problems
        var entries = bundled.entries
        for entry in user.entries {
            if bundledIDs.contains(entry.id) {
                problems.append(ReferenceLibraryProblem(file: "\(entry.id).json", error: .duplicateID(entry.id)))
            } else {
                entries.append(entry)
            }
        }
        return ReferenceLibrary(entries: entries, problems: problems)
    }

    public func entry(id: String) -> ReferenceEntry? {
        entries.first { $0.id == id }
    }

    /// Finds an entry by id, exact name, case-insensitive name, then synonym.
    public func resolve(_ reference: String) -> ReferenceEntry? {
        let lowered = reference.lowercased()
        return entry(id: reference)
            ?? entries.first { $0.name == reference }
            ?? entries.first { $0.name.lowercased() == lowered }
            ?? entries.first { $0.synonyms.contains { $0.lowercased() == lowered } }
    }

    /// Every entry `reference` could mean: the one with that id, or else every
    /// entry with that name or synonym, ignoring case. Deleting needs exactly one.
    public func candidates(_ reference: String) -> [ReferenceEntry] {
        if let exact = entry(id: reference) { return [exact] }
        let lowered = reference.lowercased()
        return entries.filter { $0.name.lowercased() == lowered || $0.synonyms.contains { $0.lowercased() == lowered } }
    }

    /// Entries whose name, synonyms, category, CAS number or description contain
    /// every word of `query`. An empty query returns everything.
    public func filtered(_ query: String, category: ReferenceCategory? = nil) -> [ReferenceEntry] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return entries.filter { entry in
            if let category, entry.category != category { return false }
            let text = entry.searchableText
            return words.allSatisfy { text.contains($0) }
        }
    }
}

/// One library file that could not be used.
public struct ReferenceLibraryProblem: Sendable, Hashable, CustomStringConvertible {
    public var file: String
    public var error: ReferenceLibraryError

    public init(file: String, error: ReferenceLibraryError) {
        self.file = file
        self.error = error
    }

    public var description: String { error.description }
}

// MARK: - Folders

extension ReferenceLibrary {
    /// Name of the bundled folder in SpectrumCore's resources.
    static let bundledFolderName = "ReferenceSeed"

    /// The entries that ship with SpectrumKit (openly licensed spectra; see
    /// `Library/ReferenceSeed/README.md`).
    public static func bundled() throws(ReferenceLibraryError) -> ReferenceLibrary {
        guard let folder = CoreResources.bundle.url(forResource: bundledFolderName, withExtension: nil) else {
            throw .resourceMissing
        }
        return load(folder: folder, origin: .bundled)
    }

    /// Reads every `*.json` entry in `folder` (the lowercase suffix only, the one
    /// `save` and `remove` use). A missing folder is an empty library;
    /// a folder that exists but cannot be listed (a file, or no permission) is an
    /// empty library with a problem, so `library check` does not pass it.
    /// Entries whose `provenance.origin` differs from `origin` are read as `origin`,
    /// so a bundled file copied into a user folder becomes editable there.
    public static func load(folder: URL, origin: ReferenceOrigin = .user) -> ReferenceLibrary {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder) else { return ReferenceLibrary() }
        func unreadable(_ detail: String) -> ReferenceLibrary {
            ReferenceLibrary(problems: [ReferenceLibraryProblem(file: folder.lastPathComponent, error: .cannotRead(detail))])
        }
        guard isFolder.boolValue else { return unreadable("\(folder.path) is a file, not a folder") }
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        } catch {
            return unreadable("\(folder.path) could not be listed (\(error.localizedDescription))")
        }
        var entries: [ReferenceEntry] = []
        var problems: [ReferenceLibraryProblem] = []
        for file in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            do {
                var entry = try readEntry(at: file)
                entry.provenance.origin = origin
                entries.append(entry)
            } catch {
                problems.append(ReferenceLibraryProblem(file: file.lastPathComponent, error: error))
            }
        }
        return ReferenceLibrary(entries: entries.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }, problems: problems)
    }

    /// Reads and checks one entry file: format version, id against file name, and
    /// the content hash.
    public static func readEntry(at file: URL) throws(ReferenceLibraryError) -> ReferenceEntry {
        let name = file.lastPathComponent
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            throw .malformed(file: name, detail: "it could not be read")
        }
        let entry = try decodeEntry(data, fileName: name)
        let expectedID = file.deletingPathExtension().lastPathComponent
        guard entry.id == expectedID else { throw .idMismatch(file: name, id: entry.id) }
        return entry
    }

    /// Decodes one entry from JSON and checks its format, id and hash.
    public static func decodeEntry(_ data: Data, fileName: String) throws(ReferenceLibraryError) -> ReferenceEntry {
        struct VersionProbe: Decodable { var formatVersion: Int }
        let version: Int
        do {
            version = try JSONDecoder().decode(VersionProbe.self, from: data).formatVersion
        } catch {
            throw .malformed(file: fileName, detail: "no formatVersion")
        }
        guard version <= ReferenceEntry.currentFormatVersion else {
            throw .newerFormat(file: fileName, found: version, supported: ReferenceEntry.currentFormatVersion)
        }
        let entry: ReferenceEntry
        do {
            entry = try JSONDecoder.referenceLibrary.decode(ReferenceEntry.self, from: data)
        } catch {
            throw .malformed(file: fileName, detail: "\(error)")
        }
        guard ReferenceEntry.isValidID(entry.id) else { throw .invalidID(entry.id) }
        guard entry.hashMatches else { throw .hashMismatch(id: entry.id) }
        // Decoding skips the initializer; rebuilding restores its checks and the
        // spectrum id and name derived from the entry.
        return try entry.normalized()
    }

    /// Writes `entry` as `<id>.json` in `folder`, creating the folder. Refuses to
    /// replace an existing entry unless `replacing` is true.
    public static func save(_ entry: ReferenceEntry, in folder: URL, replacing: Bool = false) throws(ReferenceLibraryError) {
        // The properties are mutable after the initializer checked them, and the
        // id becomes a path: check again and re-derive the spectrum's id and name.
        guard ReferenceEntry.isValidID(entry.id) else { throw .invalidID(entry.id) }
        guard entry.hashMatches else { throw .hashMismatch(id: entry.id) }
        let entry = try entry.normalized()
        let file = folder.appendingPathComponent("\(entry.id).json")
        if !replacing, FileManager.default.fileExists(atPath: file.path) {
            throw .duplicateID(entry.id)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encode(entry).write(to: file, options: .atomic)
        } catch {
            throw .cannotWrite("\(file.path): \(error.localizedDescription)")
        }
    }

    /// Deletes the entry's file from `folder`.
    public static func remove(id: String, from folder: URL) throws(ReferenceLibraryError) {
        guard ReferenceEntry.isValidID(id) else { throw .invalidID(id) }
        let file = folder.appendingPathComponent("\(id).json")
        // Only a regular file: a folder that happens to end in .json is never removed.
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue else { throw .notFound(id) }
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            throw .cannotWrite("\(file.path): \(error.localizedDescription)")
        }
    }

    /// Compact JSON with sorted keys and ISO 8601 dates, so the same entry always
    /// writes the same bytes. Not pretty-printed: thousands of values one per line
    /// would triple the file size.
    public static func encode(_ entry: ReferenceEntry) throws -> Data {
        try JSONEncoder.referenceLibrary.encode(entry)
    }
}

extension JSONEncoder {
    static var referenceLibrary: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var referenceLibrary: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
