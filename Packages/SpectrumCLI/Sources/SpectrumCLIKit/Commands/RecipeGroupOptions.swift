import ArgumentParser
import Foundation
import SpectrumCore

/// The group steps and library search of a recipe, for `recipe create` and
/// `recipe edit`: work the batch does across spectra (average replicates,
/// subtract the batch's own blank) and the reference library search.
struct RecipeGroupOptions: ParsableArguments {
    @Option(name: .customLong("group-replicates"), help: ArgumentHelp(
        "Average the replicates of each sample into one spectrum before the steps run.",
        discussion: "`auto` finds replicates by a trailing replicate number (PLGA_1, PLGA_2, PLGA rep3). A regular expression groups names whose capture groups match the same text: '(.+)-scan\\d+'. Replicates group within one folder.",
        valueName: "auto|regex"
    ))
    var groupReplicates: String?

    @Option(name: .customLong("replicate-method"), help: "How replicates are combined: mean or median. Default: mean.")
    var replicateMethod: AveragingMethod?

    @Option(name: .customLong("subtract-blank"), help: ArgumentHelp(
        "Subtract the batch's own blank from every other spectrum before the steps run.",
        discussion: "`auto` takes spectra named blank, background, bkg or bg as blanks. A regular expression takes names it matches. A sample uses the blanks of its own folder, or every blank of the batch when its folder has none; several blanks are averaged. Blanks get no result row.",
        valueName: "auto|regex"
    ))
    var subtractBlank: String?

    @Option(name: .customLong("blank-factor"), help: "Multiply the blank by this before subtracting it. Default: 1.")
    var blankFactor: Double?

    @Flag(name: .customLong("library-search"), help: "Rank the reference library against each processed spectrum and report the best matches.")
    var librarySearch = false

    @Option(name: .customLong("search-hits"), help: "Best matches kept per spectrum. Default: 3.")
    var searchHits: Int?

    @Option(name: .customLong("search-method"), help: "How spectra are compared: first-derivative or absorbance. Default: first-derivative.")
    var searchMethod: String?

    @Option(name: .customLong("search-weak"), help: "Flag a best match scoring below this (0 to 1). Default: 0.8.")
    var searchWeak: Double?

    func validate() throws {
        if replicateMethod != nil && groupReplicates == nil { throw ValidationError("--replicate-method goes with --group-replicates.") }
        if let blankFactor {
            guard subtractBlank != nil else { throw ValidationError("--blank-factor goes with --subtract-blank.") }
            guard blankFactor.isFinite else { throw ValidationError("--blank-factor must be a number.") }
        }
        if !librarySearch, searchHits != nil || searchMethod != nil || searchWeak != nil {
            throw ValidationError("--search-hits, --search-method and --search-weak go with --library-search.")
        }
        if let searchHits, !(1...50).contains(searchHits) { throw ValidationError("--search-hits must be from 1 to 50.") }
        if let searchWeak, !(0...1).contains(searchWeak) { throw ValidationError("--search-weak must be from 0 to 1.") }
        if let searchMethod, ReferenceMatchMethod(identifier: searchMethod) == nil {
            throw ValidationError("--search-method must be first-derivative or absorbance.")
        }
    }

    /// Whether any option here was given.
    var isSet: Bool { groupReplicates != nil || subtractBlank != nil || librarySearch }

    private static func pattern(_ text: String) -> String? {
        text.lowercased() == "auto" ? nil : text
    }

    /// The replicate rule asked for, or nil without --group-replicates.
    var replicateRule: RecipeGrouping.ReplicateRule? {
        groupReplicates.map { .init(pattern: Self.pattern($0), method: replicateMethod ?? .mean) }
    }

    /// The blank rule asked for, or nil without --subtract-blank.
    var blankRule: RecipeGrouping.BlankRule? {
        subtractBlank.map { .init(pattern: Self.pattern($0), factor: blankFactor ?? 1) }
    }

    /// The grouping asked for, checked: nil when neither rule was given.
    func grouping() throws -> RecipeGrouping? {
        let grouping = RecipeGrouping(replicates: replicateRule, blank: blankRule)
        guard !grouping.isEmpty else { return nil }
        try Self.check(grouping)
        return grouping
    }

    /// Fails on a pattern that is not a regular expression, before anything is saved.
    static func check(_ grouping: RecipeGrouping) throws {
        do {
            _ = try BatchGroupPlan.make(grouping, members: [])
        } catch {
            throw CLIError(ErrorMessages.describe(error))
        }
    }

    /// The library search asked for, or nil without --library-search.
    var search: RecipeLibrarySearch? {
        guard librarySearch else { return nil }
        var options = ReferenceSearchOptions()
        if let searchMethod, let method = ReferenceMatchMethod(identifier: searchMethod) { options.method = method }
        return RecipeLibrarySearch(options: options, hitCount: searchHits ?? 3, weakScore: searchWeak ?? 0.8)
    }
}

extension AveragingMethod: ExpressibleByArgument {}

/// Where `recipe run` finds the reference library for a recipe's library search.
/// `--library` already names the recipe library there, so this one is `--references`.
struct BatchReferenceOptions: ParsableArguments {
    @Option(help: "Folder of your reference entries, for a recipe's library search. Default: $SPECTRUMKIT_REFERENCES, else the app's References folder.")
    var references: String?

    @Flag(name: .customLong("no-bundled"), help: "Leave the references bundled with SpectrumKit out of a recipe's library search.")
    var noBundled = false

    func folder(in context: CLIContext) throws -> URL {
        if let references { return context.url(for: references) }
        if let path = ProcessInfo.processInfo.environment["SPECTRUMKIT_REFERENCES"], !path.isEmpty {
            return context.url(for: path)
        }
        guard let url = ReferenceLibraryLocation.defaultURL() else {
            throw CLIError("No Application Support folder was found; give --references.")
        }
        return url
    }
}
