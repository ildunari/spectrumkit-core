import Foundation

// The library search stage of a recipe (schema 8): every processed spectrum is
// ranked against the reference library, and the best matches go in its result.

/// A recipe's library search: how references are compared and how many are kept.
public struct RecipeLibrarySearch: Sendable, Hashable, Codable {
    /// How a spectrum is compared with each reference. Its `limit` is not used;
    /// ``hitCount`` decides how many matches are kept.
    public var options: ReferenceSearchOptions
    /// How many of the best matches each result keeps.
    public var hitCount: Int
    /// A best match scoring below this is flagged as weak, so a spectrum the
    /// library does not really hold is not read as identified. 0 flags nothing.
    public var weakScore: Double

    public init(options: ReferenceSearchOptions = ReferenceSearchOptions(), hitCount: Int = 3, weakScore: Double = 0.8) {
        self.options = options
        self.hitCount = hitCount
        self.weakScore = weakScore
    }
}

/// The reference library a batch searches, loaded once for the whole run.
public struct BatchLibrary: Sendable {
    public var entries: [ReferenceEntry]
    /// Why the library could not be loaded; every spectrum is then flagged instead
    /// of reading as "no match".
    public var problem: String?

    public init(entries: [ReferenceEntry], problem: String? = nil) {
        self.entries = entries
        self.problem = problem
    }
}

extension RecipeRunner {
    /// Ranks `library` against `spectrum`: the best ``RecipeLibrarySearch/hitCount``
    /// matches, and the flags that say when there is nothing to trust.
    static func searchLibrary(_ settings: RecipeLibrarySearch, on spectrum: Spectrum, library: BatchLibrary?) -> (hits: [ReferenceHit]?, flags: [BatchFlag]) {
        guard let library else {
            return (nil, [.libraryUnavailable(message: "no reference library was given to this run")])
        }
        if let problem = library.problem { return (nil, [.libraryUnavailable(message: problem)]) }
        guard !library.entries.isEmpty else { return (nil, [.libraryUnavailable(message: "the reference library is empty")]) }
        var options = settings.options
        options.limit = max(settings.hitCount, 1)
        let hits = ReferenceSearch.rank(spectrum, against: library.entries, options: options)
        guard let best = hits.first else { return ([], [.noLibraryMatch]) }
        if best.score < settings.weakScore {
            return (hits, [.weakLibraryMatch(name: best.name, score: best.score)])
        }
        return (hits, [])
    }
}
