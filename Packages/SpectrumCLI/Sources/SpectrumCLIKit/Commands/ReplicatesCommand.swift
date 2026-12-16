import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit replicates …`: mean spectra with their spread, and the spread of
/// a recipe's measurements across replicate groups.
struct ReplicatesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "replicates",
        abstract: "Mean and variability of replicate spectra and of their measured results.",
        discussion: """
        Replicates are grouped by name: files that differ only in a trailing replicate \
        number (PLGA_1.csv, PLGA_2.csv; BSA rep1, BSA rep2) form one group. A bare \
        number groups only when the numbers look like a replicate count, so a series \
        such as BSA 10, BSA 20, BSA 40 stays apart. Give --group to set groups by hand, \
        or --all to treat every input as one group. Groups of one are skipped: one \
        spectrum has no spread. `design` reads a sample sheet instead of names and \
        counts n at the declared specimen or batch level.
        """,
        subcommands: [ReplicateSpectraCommand.self, ReplicateResultsCommand.self, ReplicateDesignCommand.self]
    )
}

/// How the inputs are split into replicate groups.
struct ReplicateGroupOptions: ParsableArguments {
    @Option(name: .customLong("group"), help: "A group by hand, as name=member,member,… (repeatable). Members are spectrum names, file names or project entry ids.")
    var groups: [String] = []

    @Flag(help: "Treat every input as one replicate group.")
    var all = false

    @Option(help: "Confidence level of the interval for the mean, from 0 to 1.")
    var level: Double = 0.95

    func validate() throws {
        // 0.5 + level / 2 must stay below 1 in floating point, or the t quantile is infinite.
        guard level > 0, level < 1, 0.5 + level / 2 < 1 else { throw ValidationError("--level must be between 0 and 1, such as 0.95.") }
        guard groups.isEmpty || !all else { throw ValidationError("Give --group or --all, not both.") }
    }

    /// Groups of `items` (id, spectrum name, file name, project entry id), dropping groups of one.
    func resolve(_ items: [(id: UUID, name: String, file: String?, entry: UUID?)]) throws -> [ReplicateGroup] {
        if all {
            guard items.count >= 2 else { throw CLIError("--all needs at least two input spectra.") }
            return [ReplicateGroup(name: "All", memberIDs: items.map(\.id))]
        }
        if groups.isEmpty {
            let found = ReplicateGrouping.byNameStem(items.map { ($0.id, Self.groupingName(name: $0.name, file: $0.file)) })
                .filter { $0.memberIDs.count > 1 }
            guard !found.isEmpty else {
                throw CLIError("No replicate groups were found in the input names. Name replicates like sample_1, sample_2, or give --group or --all.")
            }
            return found
        }
        return try groups.map { text in
            guard let equals = text.firstIndex(of: "="), equals != text.startIndex else {
                throw CLIError("--group \(text): write it as name=member,member,…")
            }
            let name = String(text[..<equals])
            let members = text[text.index(after: equals)...].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let ids = try members.map { member -> UUID in
                let matches = items.filter {
                    $0.name == member || $0.file == member || $0.entry?.uuidString.lowercased() == member.lowercased()
                }
                guard let first = matches.first else {
                    throw CLIError("--group \(name): no input spectrum is called \"\(member)\".")
                }
                guard matches.count == 1 else {
                    throw CLIError("--group \(name): \(matches.count) inputs are called \"\(member)\"; use project entry ids.")
                }
                return first.id
            }
            guard Set(ids).count == ids.count else { throw CLIError("--group \(name) lists the same spectrum twice.") }
            guard ids.count >= 2 else { throw CLIError("--group \(name) needs at least two members.") }
            return ReplicateGroup(name: name, memberIDs: ids)
        }
    }

    /// The name automatic grouping reads. A spectrum from a file with several (a
    /// column or block title such as "Absorbance") carries its replicate number only
    /// in the file name, so when its own name has no number the file name is added
    /// after it, as the app's batch sheet names it: "Absorbance · PLGA_1.csv".
    static func groupingName(name: String, file: String?) -> String {
        guard let file, ReplicateGrouping.parse(name).number == nil else { return name }
        let fileName = URL(fileURLWithPath: file).lastPathComponent
        let fileBase = ReplicateGrouping.parse(fileName).baseName
        guard fileBase != ReplicateGrouping.parse(name).baseName else { return name }
        return "\(name) · \(fileName)"
    }

    /// The items to group, keyed by a fresh id per input spectrum. Not the entry
    /// id: two copies of one project share entry ids, and their spectra would merge.
    static func items(_ set: InputSet) -> [(id: UUID, name: String, file: String?, item: LoadedSpectrum)] {
        set.items.map { (id: UUID(), name: $0.name, file: $0.source?.file, item: $0) }
    }
}

// MARK: - spectra

struct ReplicateSpectraCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "spectra",
        abstract: "Mean spectrum of each replicate group with its SD and confidence band.",
        discussion: """
        The mean is the same as `process arithmetic --operation average`: other spectra are interpolated onto \
        the first one's x values, over the range all of them cover. JSON lists each \
        group's mean, SD and band edges at every point; csv and tsv write the same as \
        one table with a Group column; table prints one summary line per group. \
        --spectra prints the mean spectra as spectra JSON, for piping.
        """
    )

    @OptionGroup var input: InputOptions
    @OptionGroup var grouping: ReplicateGroupOptions

    @Option(help: "Band around the mean: ci (confidence interval of the mean, default) or sd (± one standard deviation).")
    var band: BandArgument = .ci

    @Flag(help: "Print the mean spectra as spectra JSON instead of the statistics.")
    var spectra = false

    @OptionGroup var output: OutputOptions

    enum BandArgument: String, ExpressibleByArgument, CaseIterable {
        case ci, sd
    }

    struct Group: Codable {
        var name: String
        var members: [String]
        var count: Int
        var band: String
        var confidenceLevel: Double
        var xUnit: XUnit
        var yUnit: YUnit
        var x: [Double]
        var mean: [Double]
        var standardDeviation: [Double]
        var lower: [Double]
        var upper: [Double]
        /// Where the replicates agree least.
        var largestSpreadAt: Double?
        var largestStandardDeviation: Double?
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        let items = ReplicateGroupOptions.items(set)
        let groups = try grouping.resolve(items.map { ($0.id, $0.name, $0.file, $0.item.entryID) })
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kind: ReplicateBand = band == .sd ? .standardDeviation : .confidence(level: grouping.level)

        var reports: [Group] = []
        var means: [LoadedSpectrum] = []
        for group in groups {
            let members = group.memberIDs.compactMap { byID[$0] }
            let stats: ReplicateSpectrumStatistics
            do {
                stats = try ReplicateSpectrumStatistics(members.map(\.item.spectrum), confidenceLevel: grouping.level)
            } catch {
                throw CLIError("Group \(group.name): \(ErrorMessages.describe(error))")
            }
            let edges = stats.bounds(kind)
            reports.append(Group(
                name: group.name, members: members.map(\.name), count: stats.count, band: kind.label,
                confidenceLevel: stats.confidenceLevel, xUnit: stats.mean.xUnit, yUnit: stats.mean.yUnit,
                x: stats.mean.xValues, mean: stats.mean.yValues, standardDeviation: stats.standardDeviation,
                lower: edges.lower, upper: edges.upper,
                largestSpreadAt: stats.largestSpread?.x, largestStandardDeviation: stats.largestSpread?.standardDeviation
            ))
            var mean = stats.mean
            mean.name = "\(group.name) mean (n=\(stats.count))"
            // The spread travels with the mean, so `figure` can shade its band.
            means.append(LoadedSpectrum(spectrum: mean, source: nil, replicates: stats))
        }

        if spectra {
            try output.emitSpectra(means, in: context)
            return
        }
        switch output.format {
        case .json, .table:
            try output.emit(reports, tables: [Self.summary(reports)], in: context)
        case .csv, .tsv, .xlsx:
            // One table has one pair of unit columns, so every group must share them.
            if let first = reports.first, let other = reports.first(where: { $0.xUnit != first.xUnit || $0.yUnit != first.yUnit }) {
                throw CLIError("Groups \(first.name) and \(other.name) are in different units, so they cannot share one table. Run them separately, or use --format json.")
            }
            try output.emitTable("Replicate spectra", in: context) { Self.points(reports).delimited($0) }
        }
    }

    static func summary(_ groups: [Group]) -> TextTable {
        TextTable(
            header: ["Group", "Replicates", "Points", "Band", "Median SD", "Largest SD", "At x"],
            numericColumns: [1, 2, 4, 5, 6], rows: groups.map { group in
                let sorted = group.standardDeviation.sorted()
                let median: Double? = sorted.isEmpty ? nil
                    : sorted.count.isMultiple(of: 2) ? (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
                    : sorted[sorted.count / 2]
                return [
                    group.name, String(group.count), String(group.x.count), group.band,
                    Format.optional(median),
                    Format.optional(group.largestStandardDeviation), Format.optional(group.largestSpreadAt),
                ]
            }
        )
    }

    static func points(_ groups: [Group]) -> TextTable {
        let first = groups.first
        let band = first?.band.replacingOccurrences(of: "± SD", with: "SD band") ?? "Band"
        var rows: [[String]] = []
        for group in groups {
            for index in group.x.indices {
                rows.append([
                    group.name, "\(group.x[index])", "\(group.mean[index])", "\(group.standardDeviation[index])",
                    "\(group.lower[index])", "\(group.upper[index])", String(group.count),
                ])
            }
        }
        return TextTable(
            header: ["Group", first?.xUnit.exportTitle ?? "x", "Mean \(first?.yUnit.exportTitle ?? "y")", "SD", "\(band) low", "\(band) high", "Replicates"],
            numericColumns: [1, 2, 3, 4, 5, 6], rows: rows
        )
    }
}

// MARK: - results

struct ReplicateResultsCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "results",
        abstract: "Run a recipe on every input and summarize each measurement per replicate group.",
        discussion: """
        For each group and each measurement the recipe takes (peak count, strongest \
        peak, integration areas and centroids) prints the mean, SD, RSD (CV) and the \
        confidence interval of the mean from Student's t. Spectra whose processing \
        failed are left out and counted; flagged ones are kept. csv and tsv write one \
        row per group and measurement, as the app's replicate export does.
        """
    )

    @Argument(help: "Recipe name, id, or .json file.")
    var recipe: String

    @OptionGroup var input: InputOptions
    @OptionGroup var grouping: ReplicateGroupOptions

    @Option(name: .customLong("recipe-version"), help: "Run this earlier saved version of the recipe instead of the current one.")
    var recipeVersion: Int?

    @OptionGroup var library: RecipeLibraryOptions
    @OptionGroup var output: OutputOptions

    struct Report: Codable {
        struct RecipeID: Codable {
            var id: UUID
            var name: String
            var version: Int
        }

        struct Group: Codable {
            struct Measurement: Codable {
                var name: String
                var statistics: SummaryStatistics?
            }

            var name: String
            var members: [String]
            var failed: [String]
            var measurements: [Measurement]
        }

        var recipe: RecipeID
        /// The confidence level of every interval in the report.
        var confidenceLevel: Double
        var groups: [Group]
    }

    func execute(in context: CLIContext) throws {
        let recipe = try RecipeRunCommand.pick(recipeVersion, of: library.resolve(recipe, in: context))
        var set = try input.load(in: context)
        let left = RecipeRunCommand.removeFiledReferences(of: recipe, from: &set)
        if left > 0 { context.warn("Left out \(left) spectrum(s) that are this recipe's own references.") }
        let items = ReplicateGroupOptions.items(set)
        let groups = try grouping.resolve(items.map { ($0.id, $0.name, $0.file, $0.item.entryID) })
        let names = Dictionary(items.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let grouped = Set(groups.flatMap(\.memberIDs))
        let catalog = RecipeRunner.catalog(for: recipe)
        let results = items.filter { grouped.contains($0.id) }.map {
            RecipeRunner.run(recipe, on: $0.item.spectrum, measured: set.measured($0.item), inputPreprocessing: QuantifyPreprocessing.contract($0.item), name: $0.name, id: $0.id, catalog: catalog)
        }
        let failed = results.filter { $0.status == .failed }
        if !failed.isEmpty {
            context.warn("\(failed.count) of \(results.count) spectra failed and were left out: \(failed.map(\.name).joined(separator: ", ")).")
        }
        let summaries = ReplicateResults.summarize(results, groups: groups, recipe: recipe, confidenceLevel: grouping.level)
        let measurements = BatchMeasurement.all(in: recipe)
        guard !measurements.isEmpty else {
            throw CLIError("\(recipe.name) measures nothing (no peaks or integrations), so there is nothing to summarize.")
        }

        switch output.format {
        case .csv, .tsv, .xlsx:
            try output.emitTable("Replicates", in: context) { ReplicateExport.summaryTable(summaries, recipe: recipe, format: $0) }
        case .json, .table:
            let report = Report(
                recipe: .init(id: recipe.id, name: recipe.name, version: recipe.version),
                confidenceLevel: grouping.level,
                groups: summaries.map { summary in
                    Report.Group(
                        name: summary.group.name,
                        members: summary.group.memberIDs.compactMap { names[$0] },
                        failed: summary.failedIDs.compactMap { names[$0] },
                        measurements: measurements.map { .init(name: $0.label(in: recipe), statistics: summary.statistics[$0]) }
                    )
                }
            )
            try output.emit(report, tables: [Self.table(report, recipe: recipe)], in: context)
        }
    }

    static func table(_ report: Report, recipe: Recipe) -> TextTable {
        var rows: [[String]] = []
        for group in report.groups {
            for measurement in group.measurements {
                let stats = measurement.statistics
                rows.append([
                    group.name, measurement.name, "\(stats?.count ?? 0)/\(group.members.count)",
                    Format.optional(stats?.mean), Format.optional(stats?.standardDeviation),
                    Format.optional(stats?.relativeStandardDeviationPercent),
                    stats?.confidenceInterval.map { "\(Format.number($0.lowerBound)) to \(Format.number($0.upperBound))" } ?? "",
                ])
            }
        }
        let level = report.confidenceLevel
        return TextTable(
            title: "\(report.recipe.name), version \(report.recipe.version)",
            header: ["Group", "Measurement", "Used", "Mean", "SD", "RSD %", String(format: "%g%% CI", level * 100)],
            numericColumns: [3, 4, 5], rows: rows
        )
    }
}
