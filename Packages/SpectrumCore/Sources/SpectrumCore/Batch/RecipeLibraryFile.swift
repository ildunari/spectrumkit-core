import Foundation

/// The JSON file that holds the recipe library (the app's `Recipes.json`): reading
/// it, saving it, and keeping a copy of an unreadable one before it is replaced.
/// The app and `spectrumkit recipe` share one file, so every change goes through
/// ``modify(decoding:_:)``: under a lock, re-read, edit, save.
public struct RecipeLibraryFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// The saved recipes, or none when there is no file yet. A recipe this build
    /// cannot decode (saved by a newer SpectrumKit, or damaged) does not stop the
    /// others from loading: it is returned in ``RecipeLibraryContents/unreadable``,
    /// to be passed back to ``save(_:keeping:)`` so it is not lost. Throws when the
    /// file is there but is not a JSON list; the file is not touched.
    public func load() throws -> RecipeLibraryContents {
        guard FileManager.default.fileExists(atPath: url.path) else { return RecipeLibraryContents() }
        return try RecipeLibraryContents(decoding: Data(contentsOf: url))
    }

    /// Writes `recipes`, then the `unreadable` ones exactly as they were read, in
    /// one step, pretty-printed with sorted keys. This replaces whatever the file
    /// holds; to change the library, use ``modify(decoding:_:)``, which does not
    /// lose another writer's changes.
    public func save(_ recipes: [Recipe], keeping unreadable: [UnreadableRecipe] = []) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try RecipeLibraryContents.encode(recipes, keeping: unreadable).write(to: url, options: .atomic)
    }

    /// The sidecar file whose lock every writer of the library holds while it
    /// reads, changes and saves it: `Recipes.json.lock` beside `Recipes.json`.
    public var lockURL: URL { url.appendingPathExtension("lock") }

    /// Runs `body` holding the library's lock, so no other writer that takes it
    /// (the app, `spectrumkit recipe`) changes the file meanwhile. For work on the
    /// file that is not one ``modify(decoding:_:)``, such as a backup then a reset.
    public func withLock<T>(_ body: () throws -> T) throws -> T {
        try AdvisoryFileLock(url: lockURL).withLock(body)
    }

    /// Changes the library as one transaction. Holding the lock, it reads the file
    /// as it is now (`decode` turns its bytes into contents), lets `change` edit
    /// those contents, and saves them atomically, unless `change` left them as they
    /// were. So an edit lands on what other writers saved since this one last read
    /// the file, rather than writing an older copy of the whole library over it:
    /// the app and `spectrumkit recipe` share the file, and each keeps the other's
    /// recipes. `change` should make its edit by recipe id (add, replace or remove
    /// one recipe) and keep the unreadable ones. Nothing is written when `decode`
    /// or `change` throws. Returns the contents as saved, and `change`'s result.
    @discardableResult
    public func modify<T>(
        decoding decode: (Data) throws -> RecipeLibraryContents = { try RecipeLibraryContents(decoding: $0) },
        _ change: (inout RecipeLibraryContents) throws -> T
    ) throws -> (contents: RecipeLibraryContents, result: T) {
        try withLock {
            let current = FileManager.default.fileExists(atPath: url.path) ? try decode(Data(contentsOf: url)) : RecipeLibraryContents()
            var contents = current
            let result = try change(&contents)
            if contents != current {
                try save(contents.recipes, keeping: contents.unreadable)
            }
            return (contents, result)
        }
    }

    /// Copies the file, byte for byte, to `<name>-backup-<yyyyMMdd-HHmmss>.json`
    /// beside it (with a number added if that name is taken) and returns the copy.
    /// Nil when there is no file to copy.
    public func backUp(date: Date = Date()) throws -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stem = url.deletingPathExtension().lastPathComponent + "-backup-" + formatter.string(from: date)
        let folder = url.deletingLastPathComponent()
        var backup = folder.appendingPathComponent(stem + ".json")
        var number = 2
        while FileManager.default.fileExists(atPath: backup.path) {
            backup = folder.appendingPathComponent("\(stem)-\(number).json")
            number += 1
        }
        try FileManager.default.copyItem(at: url, to: backup)
        return backup
    }
}

/// What a recipe library file holds: the recipes this build reads, and the ones it
/// cannot, kept as they are.
public struct RecipeLibraryContents: Sendable, Hashable {
    public var recipes: [Recipe]
    public var unreadable: [UnreadableRecipe]

    public init(recipes: [Recipe] = [], unreadable: [UnreadableRecipe] = []) {
        self.recipes = recipes
        self.unreadable = unreadable
    }

    /// Decodes a JSON list of recipes one by one, so one recipe that does not decode
    /// (a step kind from a newer SpectrumKit, say) fails alone rather than taking
    /// the whole library with it. Throws only when `data` is not a JSON list.
    public init(decoding data: Data, using decoder: JSONDecoder = JSONDecoder()) throws {
        let elements = try decoder.decode([RawJSON].self, from: data)
        let encoder = JSONEncoder()
        var recipes: [Recipe] = []
        var unreadable: [UnreadableRecipe] = []
        for element in elements {
            do {
                recipes.append(try decoder.decode(Recipe.self, from: encoder.encode(element)))
            } catch {
                unreadable.append(UnreadableRecipe(json: element, error: error))
            }
        }
        self.init(recipes: recipes, unreadable: unreadable)
    }

    /// The library as JSON: the recipes, then the unreadable ones unchanged.
    public static func encode(_ recipes: [Recipe], keeping unreadable: [UnreadableRecipe] = [], using encoder: JSONEncoder = JSONEncoder()) throws -> Data {
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let decoder = JSONDecoder()
        var elements = try recipes.map { try decoder.decode(RawJSON.self, from: encoder.encode($0)) }
        elements += unreadable.map(\.json)
        return try encoder.encode(elements)
    }

    /// One line naming the recipes that were not read and why, for a warning, or
    /// nil when every recipe was read.
    public var unreadableSummary: String? {
        guard !unreadable.isEmpty else { return nil }
        let names = unreadable.map { $0.name.map { "\"\($0)\"" } ?? "an unnamed recipe" }.joined(separator: ", ")
        let newest = unreadable.compactMap(\.newerSchemaVersion).max()
        let reason = newest.map { "saved by a newer SpectrumKit (recipe schema \($0); this version reads up to \(RecipeSnapshot.currentSchemaVersion)) or damaged" }
            ?? "damaged or saved by a newer SpectrumKit"
        let count = unreadable.count == 1 ? "1 saved recipe" : "\(unreadable.count) saved recipes"
        return "\(count) could not be read (\(names)): \(reason). They are kept in the library file unchanged but cannot be used here."
    }
}

/// A recipe in the library file this build could not decode, kept as its JSON so
/// saving the library writes it back unchanged.
public struct UnreadableRecipe: Sendable, Hashable {
    public let json: RawJSON
    /// Why it did not decode.
    public let reason: String

    public init(json: RawJSON, error: any Error) {
        self.json = json
        self.reason = String(describing: error)
    }

    public var id: UUID? { json["id"]?.stringValue.flatMap(UUID.init(uuidString:)) }
    public var name: String? { json["name"]?.stringValue }

    /// The newest snapshot schema among its versions, when it is newer than this
    /// build reads: a sign the recipe comes from a newer SpectrumKit, not damage.
    public var newerSchemaVersion: Int? {
        let schemas = (json["revisions"]?.arrayValue ?? []).compactMap { $0["snapshot"]?["schemaVersion"]?.intValue }
        return schemas.filter { $0 > RecipeSnapshot.currentSchemaVersion }.max()
    }
}
