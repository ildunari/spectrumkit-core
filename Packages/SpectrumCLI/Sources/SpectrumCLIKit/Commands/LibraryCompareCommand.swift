import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit library compare`: a library search with the evidence behind each
/// hit and an (uncalibrated) outcome for the top of the list.
struct LibraryCompareCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "compare",
        abstract: "Compare each sample with the library and report the evidence behind the best hits.",
        discussion: """
        Ranks references as `library search` does (same --method, range and exclusion \
        flags), then reports for the best hits: shared coverage and excluded regions, \
        each method's score, technique and resolution compatibility, the residual after \
        scaling the reference to the sample, with the regions where the sample has bands \
        the reference lacks and the other way round, and the reference's own sample \
        description and license.

        The outcome is candidate (the top eligible hit beats the next by --margin and \
        scores at least --floor), ambiguous (others score within the margin; all are \
        listed), noConfidentMatch (below the floor) or notAssessed (nothing covers enough \
        of the sample, or only references of another technique do). The default \
        thresholds are UNCALIBRATED: no out-of-library or independent-instrument data was \
        used to set them. Scores are not probabilities, and a best match can be the \
        closest wrong material when the library lacks the right one.

          spectrumkit library compare unknown.csv --technique atr --resolution 4 -f table
        """
    )

    @OptionGroup var input: InputOptions

    @Option(help: "absorbance or first-derivative, optionally with a weight as method:weight (repeatable). Default: first-derivative.")
    var method: [MethodWeightArgument] = []

    @Option(help: "How the sample was measured: atr, transmission, raman or unknown. References are read from their technique text; unclear text stays unknown.")
    var technique: TechniqueFamilyArgument = .unknown

    @Option(name: .customLong("technique-policy"), help: "report (list every reference, flag other techniques), exclude-different (leave out references of another known technique) or require-same (keep only the sample's technique; unknown references are left out too).")
    var techniquePolicy: TechniquePolicyArgument = .report

    @Option(help: "The sample's nominal resolution in cm-1, compared with each reference's stated resolution.")
    var resolution: Double?

    @Option(help: "Score lead the top eligible hit needs over the next to be a candidate. Default 0.05 (UNCALIBRATED).")
    var margin: Double = ComparisonPolicy.uncalibratedDefault.margin

    @Option(help: "Lowest top score that can be a candidate or ambiguous. Default 0.80 (UNCALIBRATED).")
    var floor: Double = ComparisonPolicy.uncalibratedDefault.floor

    @Option(name: .customLong("min-coverage"), help: "Fraction of the sample's compared range a reference must cover to count. Default 0.5 (UNCALIBRATED).")
    var minCoverage: Double = ComparisonPolicy.uncalibratedDefault.minimumCoverage

    @Option(help: "How many of the best hits carry full evidence.")
    var evidence: Int = 5

    @Option(help: "Hits to list per sample in table output; JSON keeps every candidate. The outcome always considers every reference.")
    var top: Int = 10

    @OptionGroup var region: LibrarySearchRegionOptions
    @OptionGroup var library: ReferenceLibraryOptions
    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        guard top > 0 else { throw CLIError("--top must be at least 1.") }
        guard evidence >= 0 else { throw CLIError("--evidence must be 0 or more.") }
        for (name, value) in [("--margin", margin), ("--floor", floor), ("--min-coverage", minCoverage)] {
            guard value.isFinite, (0...1).contains(value) else { throw CLIError("\(name) must be between 0 and 1.") }
        }
        if let resolution, !(resolution.isFinite && resolution > 0) {
            throw CLIError("--resolution must be a positive number of cm-1.")
        }
        try region.check()
        let set = try input.load(in: context)
        let (_, loaded) = try library.load(in: context)
        guard !loaded.entries.isEmpty else {
            throw CLIError("The library is empty. Add references with `spectrumkit library add`.")
        }
        let methods = try MethodWeightArgument.resolve(method)
        // Each sample gets the region defaults of its own axis (infrared or Raman shift).
        func options(ramanShift: Bool) throws -> ReferenceComparisonOptions { ReferenceComparisonOptions(
            search: try region.searchOptions(method: methods[0].method, ramanShift: ramanShift),
            methods: methods.map { ($0.method, $0.weight) },
            queryTechnique: technique.family, techniquePolicy: techniquePolicy.policy, queryResolution: resolution,
            policy: ComparisonPolicy(margin: margin, floor: floor, minimumCoverage: minCoverage),
            evidenceCount: evidence
        ) }
        let infraredOptions = try options(ramanShift: false), ramanOptions = try options(ramanShift: true)
        let software = "spectrumkit \(SpectrumKitCommand.version)"
        let results = set.items.map { item in
            let chosen = item.spectrum.xUnit == .ramanShift ? ramanOptions : infraredOptions
            var result = ReferenceComparison.compare(item.spectrum, against: loaded.entries, options: chosen, software: software)
            result.queryName = item.name
            return result
        }
        // Only the printed table is trimmed, so saved JSON still lists every
        // reference an ambiguous outcome names and reruns from its options.
        let listed = results.map { result in
            var trimmed = result
            trimmed.candidates = Array(result.candidates.prefix(top))
            return trimmed
        }
        try output.emit(results, tables: Self.tables(listed), in: context)
    }

    static func tables(_ results: [ReferenceComparisonResult]) -> [TextTable] {
        let outcome = TextTable(
            title: "Outcome", header: ["Sample", "Outcome", "References", "Top margin", "Cross-method", "Calibrated", "Reason"],
            numericColumns: [3], rows: results.map { result in
                [result.queryName, result.outcome.kind.rawValue, result.outcome.entryIDs.joined(separator: ", "),
                 Format.optional(result.outcome.topMargin, digits: 4), result.crossMethod.status.rawValue,
                 result.outcome.calibrated ? "yes" : "no (UNCALIBRATED)", result.outcome.reason]
            }
        )
        func regions(_ list: [ResidualRegion]?) -> String {
            (list ?? []).map { "\(Format.number($0.range.lowerBound, digits: 4))–\(Format.number($0.range.upperBound, digits: 4))" }.joined(separator: "; ")
        }
        let candidates = TextTable(
            title: "Candidates",
            header: ["Sample", "Rank", "Reference", "Score", "First derivative", "Absorbance", "Coverage", "Technique",
                     "Eligible", "Resolution", "Rel. RMS", "Sample excess (cm-1)", "Reference excess (cm-1)", "Sample description", "License"],
            numericColumns: [1, 3, 4, 5, 6, 10], rows: results.flatMap { result in
                result.candidates.map { candidate in
                    let evidence = candidate.evidence
                    return [
                        result.queryName, String(candidate.rank), candidate.name, Format.number(candidate.score, digits: 4),
                        Format.optional(evidence?.methodScores["first-derivative"], digits: 4),
                        Format.optional(evidence?.methodScores["absorbance"], digits: 4),
                        Format.number(candidate.coverage.fractionOfQuery, digits: 3),
                        "\(candidate.techniqueFamily.rawValue) (\(candidate.techniqueCompatibility.rawValue))",
                        candidate.eligible ? "yes" : "no: " + candidate.ineligibleReasons.joined(separator: "; "),
                        evidence?.resolution.status.rawValue ?? "",
                        Format.optional(evidence?.residual?.relativeRMS, digits: 3),
                        regions(evidence?.residual?.queryExcess), regions(evidence?.residual?.referenceExcess),
                        evidence?.provenance.sampleDescription ?? "", evidence?.provenance.license ?? "",
                    ]
                }
            }
        )
        let notes = TextTable(title: "Notes", header: ["Note"], numericColumns: [], rows: ReferenceComparisonResult.standardNotes.map { [$0] })
        return [outcome, candidates, notes]
    }
}

enum TechniqueFamilyArgument: String, ExpressibleByArgument, CaseIterable, Sendable {
    case atr, transmission, raman, unknown

    var family: TechniqueFamily {
        switch self {
        case .atr: .atr
        case .transmission: .transmission
        case .raman: .raman
        case .unknown: .unknown
        }
    }
}

enum TechniquePolicyArgument: String, ExpressibleByArgument, CaseIterable, Sendable {
    case report
    case excludeDifferent = "exclude-different"
    case requireSame = "require-same"

    var policy: TechniquePolicy {
        switch self {
        case .report: .report
        case .excludeDifferent: .excludeDifferent
        case .requireSame: .requireSame
        }
    }
}
