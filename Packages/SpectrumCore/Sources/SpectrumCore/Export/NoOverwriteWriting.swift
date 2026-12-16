import Foundation

/// Writing new files into a folder that may already hold files, without ever
/// replacing one: what Export Each Spectrum (app and `spectrumkit export`) promises.
/// Choosing free names from a listing of the folder is not enough on its own,
/// since two exports into one folder can both choose "Sample.csv"; each file is
/// therefore created only if its name is still free, in one step with the check.
public enum NoOverwriteWriting {
    /// The names in `folder`, or none when it does not exist yet (the export will
    /// create it). Throws when it exists but cannot be listed, rather than taking
    /// an unreadable folder for an empty one and choosing names already in it.
    public static func existingNames(in folder: URL) throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    /// Creates `url` holding `data` and returns true, or returns false, writing
    /// nothing, when something already has that name. The check and the create are
    /// one step (`O_CREAT | O_EXCL`, through `.withoutOverwriting`, on macOS and
    /// Linux alike), so two writers never both get the name. The bytes are not
    /// written atomically (`.withoutOverwriting` cannot be combined with `.atomic`;
    /// swift-foundation stops the program if asked to), so a write that fails part
    /// way removes the file it created.
    public static func create(_ data: Data, at url: URL) throws -> Bool {
        do {
            try data.write(to: url, options: .withoutOverwriting)
            return true
        } catch CocoaError.fileWriteFileExists {
            return false
        } catch {
            // Only a file this call created can be part-written: an existing one
            // fails as fileWriteFileExists above.
            if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    /// Writes a manifest into `folder` as "manifest.json", or "manifest 2.json"
    /// and so on when that name is in `taken` or appears before it is written, and
    /// returns the name used. An earlier export's manifest is never replaced.
    public static func writeManifest(_ data: Data, into folder: URL, taken: Set<String>) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var taken = taken
        while true {
            let name = ExportManifest.fileName(avoiding: taken)
            if try create(data, at: folder.appendingPathComponent(name)) { return name }
            taken.insert(name)
        }
    }
}

/// Hands out "Sample.csv", "Sample 2.csv", "Sample 3.csv"… so that no two names
/// match, ignoring case, and none matches a name it was given as taken. It keeps
/// the last number each base reached, so a run of identical names costs about one
/// probe each instead of a scan from 1 every time (10,000 identical names took
/// some 50 million probes). The names are the ones such a scan picks: names are
/// only ever added, so every number below the kept one is still in use.
struct UniqueFileNamer {
    /// Every name in use, lowercased.
    private var used: Set<String>
    /// The number last handed out for each lowercased base and extension; 1 is the
    /// bare name.
    private var next: [String: Int] = [:]

    init(taken: Set<String>) {
        used = Set(taken.map { $0.lowercased() })
    }

    /// The first of `base + ext`, `"base 2" + ext`… that is not in use and that
    /// `claim` accepts; it is then in use. `claim` returning false (the name was
    /// taken after all, by a file that appeared on disk) moves on to the next number.
    mutating func name(base: String, extension ext: String, claim: (String) throws -> Bool) rethrows -> String {
        let key = (base + ext).lowercased()
        var number = next[key, default: 1]
        while true {
            let candidate = number == 1 ? base + ext : "\(base) \(number)\(ext)"
            if used.insert(candidate.lowercased()).inserted, try claim(candidate) {
                next[key] = number
                return candidate
            }
            number += 1
        }
    }
}
