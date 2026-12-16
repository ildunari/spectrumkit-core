import ArgumentParser
import Foundation
import SpectrumCore

// MARK: - qualify

struct RecipeQualifyCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "qualify",
        abstract: "Compare recipes on declared target bands, against an unchanged control.",
        discussion: """
        Runs every input spectrum through each --recipe and through an unchanged \
        control, then measures each --band on every result. Reports each value, its \
        change from the control, the signal each recipe removed (raw minus processed: \
        RMS, largest value, and the share inside the bands), raw quality checks, and \
        with --replicates, --group or --all the between-replicate SD and RSD per \
        recipe. Each band's verdict is consistent (every recipe agrees within the \
        tolerance), candidatesDisagree (the command abstains and lists which differ) or \
        notAssessed (a recipe failed, the band is outside the data or too narrow for \
        the grid, or fewer than two recipes were given). It never picks the smoothest \
        result, and consistent means the recipes agree, not that they are right. Only \
        the recipes' processing steps run; their own measurements are not taken.
        """
    )

    @OptionGroup var input: InputOptions

    @Option(name: .customLong("recipe"), help: "A recipe to compare: name, id, or .json file (repeatable; give at least two for a verdict).")
    var recipes: [String] = []

    @Option(name: .customLong("band"), help: "Target band as [name=]low:high[:area|centroid|position|height|fwhm] in the spectra's x unit (repeatable). Default measurement: area.")
    var bands: [String] = []

    @Option(name: .customLong("reference-region"), help: "A region free of bands, as [name=]low:high (repeatable): reports the level and structure each recipe leaves there.")
    var referenceRegions: [String] = []

    @Option(name: .customLong("exclude"), help: "A region left out of the removed-signal statistics, as [name=]low:high (repeatable). Bands may not overlap one.")
    var excluded: [String] = []

    @Option(name: .customLong("integration-baseline"), help: "Baseline for area, centroid and height: linear (line between the band ends) or zero.")
    var integrationBaseline: IntegrateCommand.Baseline = .linear

    @Option(name: .customLong("tolerance-percent"), help: "Largest difference between two recipes' area, height or FWHM, in percent, that still agrees.")
    var tolerancePercent: Double = QualificationObjective.defaultTolerancePercent

    @Option(name: .customLong("position-tolerance"), help: "Largest difference in centroid or position, in sampling intervals, that still agrees.")
    var positionTolerance: Double = QualificationObjective.defaultPositionToleranceIntervals

    @Option(name: .customLong("min-points"), help: "Fewest raw points a band must hold to be measured.")
    var minimumPoints: Int = QualificationObjective.defaultMinimumPointsPerBand

    @Option(name: .customLong("band-unit"), help: "The x unit the bands are given in; spectra in another unit are not assessed. Default: each spectrum's own.")
    var xUnit: XUnitArgument?

    @Flag(help: "Group replicates by name (sample_1, sample_2…), as `replicates` does, and report their spread.")
    var replicates = false

    @OptionGroup var grouping: ReplicateGroupOptions
    @OptionGroup var library: RecipeLibraryOptions
    @OptionGroup var output: OutputOptions

    func validate() throws {
        guard !recipes.isEmpty else { throw ValidationError("Give at least one --recipe; two or more are needed for a verdict.") }
        guard !bands.isEmpty else { throw ValidationError("Give at least one --band, such as --band C=O=1700:1760:area.") }
        guard tolerancePercent.isFinite, tolerancePercent >= 0 else { throw ValidationError("--tolerance-percent must be 0 or more.") }
        guard positionTolerance.isFinite, positionTolerance >= 0 else { throw ValidationError("--position-tolerance must be 0 or more.") }
        guard minimumPoints >= 2 else { throw ValidationError("--min-points must be 2 or more.") }
    }

    /// `[name=]low:high[:kind]`. The name is split at the last `=`, so "C=O=1700:1760" names the band "C=O".
    static func parseBand(_ text: String, baseline: IntegrationBaseline) throws -> QualificationBand {
        let (label, rest) = splitName(text)
        var parts = rest.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        var kind = QualificationMeasurementKind.area
        if parts.count == 3 {
            guard let parsed = QualificationMeasurementKind(rawValue: parts[2].trimmingCharacters(in: .whitespaces).lowercased()) else {
                throw CLIError("--band \"\(text)\": \(parts[2]) is not a measurement; use area, centroid, position, height or fwhm.")
            }
            kind = parsed
            parts.removeLast()
        }
        guard parts.count == 2, let range = RangeArgument(argument: parts.joined(separator: ":")) else {
            throw CLIError("--band \"\(text)\" should look like [name=]low:high[:measurement], for example \"C=O=1700:1760:area\".")
        }
        let name = label ?? "\(Format.range(range.range)) \(kind.rawValue)"
        return QualificationBand(name: name, range: range.range, measurement: kind, baseline: baseline)
    }

    static func parseRegion(_ text: String, option: String) throws -> QualificationRegion {
        let (label, rest) = splitName(text)
        guard let range = RangeArgument(argument: rest) else {
            throw CLIError("\(option) \"\(text)\" should look like [name=]low:high, for example \"Flat=1850:1950\".")
        }
        return QualificationRegion(name: label ?? Format.range(range.range), range: range.range)
    }

    private static func splitName(_ text: String) -> (String?, String) {
        guard let equals = text.lastIndex(of: "=") else { return (nil, text) }
        let label = text[..<equals].trimmingCharacters(in: .whitespaces)
        return (label.isEmpty ? nil : label, String(text[text.index(after: equals)...]))
    }

    func objective() throws -> QualificationObjective {
        let objective = QualificationObjective(
            bands: try bands.map { try Self.parseBand($0, baseline: integrationBaseline.value) },
            referenceRegions: try referenceRegions.map { try Self.parseRegion($0, option: "--reference-region") },
            excludedRegions: try excluded.map { try Self.parseRegion($0, option: "--exclude") },
            xUnit: xUnit?.unit,
            tolerancePercent: tolerancePercent,
            positionToleranceIntervals: positionTolerance,
            minimumPointsPerBand: minimumPoints
        )
        if let problem = objective.problems.first { throw CLIError("The objective cannot run: \(problem).") }
        return objective
    }

    func execute(in context: CLIContext) throws {
        let objective = try objective()
        let resolved = try recipes.map { try RecipeRunCommand.pick(nil, of: library.resolve($0, in: context)) }
        let set = try input.load(in: context)
        guard !set.items.isEmpty else { throw CLIError("Give at least one input spectrum.") }
        let withHistory = set.items.filter { !$0.history.isEmpty }.count
        if withHistory > 0 {
            context.warn("\(withHistory) input(s) already carry processing steps; they are qualified as they are now, after those steps.")
        }
        // A fresh id per input, as `replicates` does: two copies of one project share entry ids.
        let items = ReplicateGroupOptions.items(set)
        let spectra = try items.map { item in
            let s = item.item.spectrum
            return try Spectrum(id: item.id, name: item.name, xValues: s.xValues, yValues: s.yValues, xUnit: s.xUnit, yUnit: s.yUnit)
        }
        let groups = replicates || grouping.all || !grouping.groups.isEmpty
            ? try grouping.resolve(items.map { ($0.id, $0.name, $0.file, $0.item.entryID) })
            : []
        if resolved.count < 2 {
            context.warn("Only one recipe was given: its change from the control is reported, but no verdict can be reached.")
        }
        let result = RecipeQualification.run(spectra: spectra, recipes: resolved, objective: objective, groups: groups,
                                              confidenceLevel: grouping.level)
        for outcome in result.outcomes {
            context.note("\(outcome.band): \(outcome.verdict.rawValue)")
        }
        try output.emit(result, tables: Self.tables(result), in: context)
    }
}
