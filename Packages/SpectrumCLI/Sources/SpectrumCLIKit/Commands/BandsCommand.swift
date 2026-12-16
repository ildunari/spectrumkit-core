import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit bands`: functional-group band rules.
struct BandsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bands",
        abstract: "Match peaks against the functional-group band rules, or list the rules.",
        subcommands: [BandsMatchCommand.self, BandsRulesCommand.self],
        defaultSubcommand: BandsMatchCommand.self
    )
}

/// Loads the bundled catalog, or the one given with `--catalog`.
struct CatalogOption: ParsableArguments {
    @Option(help: "Band-rule catalog JSON to use instead of the built-in one.")
    var catalog: String?

    func load(in context: CLIContext) throws -> BandRuleCatalog {
        guard let catalog else { return try BandRuleCatalog.bundled() }
        let url = context.url(for: catalog)
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw CLIError("Cannot read the catalog \(catalog).")
        }
        return try BandRuleCatalog(jsonData: data)
    }
}

/// `spectrumkit bands match` (the default): the band report.
struct BandsMatchCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "match",
        abstract: "Pick peaks and score every band rule: the band report with confidence and evidence.",
        discussion: """
        Confidence (0 to 1) is calibrated on labelled reference spectra (SCORING.md); \
        it is not a measured probability for this sample. One band alone is held at \
        0.5. Matches \
        below --threshold are kept but marked unlikely. --compare scores a before \
        spectrum (a file, or an entry name in the input project) and reports which \
        groups appear, shift or stay. With a project input, --save stores the matches \
        as band assignments, keeping any the user edited.
        """
    )

    @OptionGroup var input: InputOptions
    @OptionGroup var catalogOption: CatalogOption

    @Option(help: "Confidence (0 to 1) below which a match counts as unlikely.")
    var threshold: Double = 0.6

    @Flag(name: .customLong("likely-only"), help: "Leave out matches below --threshold.")
    var likelyOnly = false

    @Option(name: .customLong("min-prominence"), help: "Smallest peak prominence in y units (absorbance for %T). Default: 2% of the y span.")
    var minProminence: Double?

    @Option(name: .customLong("min-distance"), help: "Peaks closer than this (cm-1) are thinned out.")
    var minDistance: Double = 4

    @Option(help: "Before spectrum to compare with.")
    var compare: String?

    @Flag(help: "Store the matches as band assignments in the input project.")
    var save = false

    @OptionGroup var output: OutputOptions

    struct Evidence: Encodable {
        var label: String
        var role: String
        var range: [Double]
        var status: String
        var peak: Double?
        var score: Double
        /// How often a peak like this turns up by chance (0 when not measured).
        var chance: Double
        /// Natural log of the factor this band multiplies the odds by.
        var evidence: Double
        /// A more confident rule that also uses this peak.
        var explainedBy: String?
        var explanation: String
    }

    struct Match: Encodable {
        var rule: String
        var group: String
        var category: String
        var confidence: Double
        var likely: Bool
        var primaryPeak: Double?
        var support: String
        var alternatives: [String]
        var penalized: Bool
        var change: String?
        var shift: Double?
        var explanation: [String]
        var evidence: [Evidence]
    }

    struct Report: Encodable {
        var spectrum: String
        var entryID: UUID?
        var catalogVersion: String
        var comparedWith: String?
        var matches: [Match]
        var unassignedPeaks: [Double]
        /// Groups present in the before spectrum and gone now.
        var disappeared: [String]
    }

    /// Scores `spectrum`; explicit peak options are in cm⁻¹ (see --min-distance), so a
    /// wavelength spectrum is picked on its wavenumber axis, and `%T` converts to
    /// absorbance (masking `<= 0%T` dead pixels) before default 2%-span prominence.
    func assign(_ spectrum: Spectrum, catalog: BandRuleCatalog) -> BandRuleReport {
        guard minProminence != nil || minDistance != 4 else { return spectrum.assignBands(catalog: catalog) }
        let wavenumberSpectrum = spectrum.inWavenumbers ?? spectrum
        guard let picked = wavenumberSpectrum.bandPickingSpectrum() else {
            return spectrum.assignBands(catalog: catalog)
        }
        var options = peakOptions(for: picked)
        options.baseReach = PeakSearchOptions.defaultBaseReach(for: picked)
        return picked.assignBands(catalog: catalog, peakOptions: options)
    }

    func peakOptions(for spectrum: Spectrum) -> PeakSearchOptions {
        guard let minProminence else {
            return PeakSearchOptions(
                minimumProminence: 0.02 * (spectrum.yRange.upperBound - spectrum.yRange.lowerBound),
                minimumDistance: minDistance
            )
        }
        return PeakSearchOptions(minimumProminence: minProminence, minimumDistance: minDistance)
    }

    func execute(in context: CLIContext) throws {
        var set = try input.load(in: context)
        if save && set.projects.isEmpty { throw CLIError("--save needs a .spectrumkit project input.") }
        let catalog = try catalogOption.load(in: context)

        var before: (name: String, report: BandRuleReport)?
        if let compare {
            var spectrum: Spectrum?
            if let loaded = set.projects.first,
               let entry = try ProjectStore.findEntry(compare, in: loaded.project, projectName: loaded.name) {
                let replay = try ProjectReplay(loaded.project, entries: [entry.id])
                replay.warn(in: context)
                spectrum = replay.spectra[entry.id]
            }
            if spectrum == nil {
                let other = try InputSet.load([compare], entries: [], options: input.importOptions, context: context)
                spectrum = try other.single("--compare").spectrum
            }
            if let spectrum {
                before = (spectrum.name, assign(spectrum, catalog: catalog))
            }
        }

        var reports: [Report] = []
        var rawReports: [(String, BandRuleReport, BandComparison?)] = []
        for item in set.items {
            let report = assign(item.spectrum, catalog: catalog)
            let comparison = before.map { BandComparison(after: report, before: $0.report, threshold: threshold) }
            var matches = report.matches
            if likelyOnly { matches = matches.filter { $0.confidence >= threshold } }
            reports.append(Report(
                spectrum: item.name, entryID: item.entryID, catalogVersion: report.catalogVersion,
                comparedWith: before?.name,
                matches: matches.map { m in
                    Match(
                        rule: m.rule.id, group: m.rule.group, category: m.rule.category,
                        confidence: m.confidence, likely: m.confidence >= threshold,
                        primaryPeak: m.primaryPeak?.position, support: m.supportSummary,
                        alternatives: m.alternatives, penalized: m.isPenalized,
                        change: comparison.map { $0.change(for: m.rule.id).rawValue },
                        shift: comparison?.shifts[m.rule.id],
                        explanation: m.explanation,
                        evidence: m.evidence.map { e in
                            Evidence(
                                label: e.band.label, role: e.band.role.rawValue,
                                range: [e.band.range.lowerBound, e.band.range.upperBound],
                                status: e.status.rawValue, peak: e.peak?.position, score: e.score,
                                chance: e.chance, evidence: e.evidence, explainedBy: e.explainedBy,
                                explanation: e.explanation
                            )
                        }
                    )
                },
                unassignedPeaks: report.unassignedPeaks.map(\.position).sorted(by: >),
                disappeared: comparison?.disappeared.map(\.rule.id) ?? []
            ))
            var filtered = report
            filtered.matches = matches
            rawReports.append((item.name, filtered, comparison))

            if save, let projectIndex = item.projectIndex, let id = item.entryID {
                let regenerated = matches.filter { $0.confidence >= threshold }.map { $0.assignment(entryID: id) }
                set.projects[projectIndex].project.assignments = BandAssignment.merging(
                    regenerated: regenerated, into: set.projects[projectIndex].project.assignments, entryID: id
                )
            }
        }
        if save {
            for loaded in set.projects { try ProjectStore.write(loaded.project, to: loaded.url) }
        }

        switch output.format {
        case .xlsx:
            // One sheet per spectrum's report, named for the spectrum. A tab name is cut
            // to 31 characters, so with several reports the full name heads the sheet
            // too, as it heads each CSV/TSV report.
            try output.emitTables(rawReports.map { name, report, comparison in
                (name, { format in
                    var title = DelimitedTextWriter(format: format)
                    if rawReports.count > 1 { title.appendRow([ExportCell.text(name)]) }
                    return title.text + BandReportExport.table(report, threshold: threshold, comparison: comparison, format: format)
                })
            }, in: context)
        case .csv, .tsv:
            let format: DelimitedFormat = output.format == .csv ? .csv : .tsv
            let text = rawReports.map { name, report, comparison in
                // The spectrum name heads each report; written as a text cell so a
                // formula-like name is neutralised and quoted like any other cell.
                var title = DelimitedTextWriter(format: format)
                if rawReports.count > 1 { title.appendRow([ExportCell.text(name)]) }
                return title.text + BandReportExport.table(report, threshold: threshold, comparison: comparison, format: format)
            }
            try output.emit(text.joined(separator: "\n"), in: context)
        default:
            let tables = reports.map { report in
                TextTable(
                    title: "\(report.spectrum) (catalog \(report.catalogVersion))"
                        + (report.comparedWith.map { ", compared with \($0)" } ?? ""),
                    header: ["Group", "Peak", "Confidence", "Support", "Likely"] + (report.comparedWith == nil ? [] : ["Change"]),
                    numericColumns: [1], rows: report.matches.map { m in
                        [m.group, Format.optional(m.primaryPeak, digits: 5), Format.number(m.confidence * 100, digits: 3) + "%", m.support, m.likely ? "yes" : "no"]
                            + (report.comparedWith == nil ? [] : [m.change ?? ""])
                    }
                )
            }
            try output.emit(reports, tables: tables, in: context)
        }
    }
}

/// `spectrumkit bands rules`: what the catalog holds.
struct BandsRulesCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "rules",
        abstract: "List the band rules in the catalog."
    )

    @OptionGroup var catalogOption: CatalogOption
    @OptionGroup var output: OutputOptions

    struct Band: Encodable {
        var label: String
        var role: String
        var range: [Double]
        var strength: String
        var width: String
        var weight: Double
    }

    struct Rule: Encodable {
        var id: String
        var group: String
        var category: String
        var smarts: String
        var conflicts: [String]
        var notes: String?
        var bands: [Band]
    }

    struct Catalog: Encodable {
        var catalogVersion: String
        var reviewStatus: String
        var rules: [Rule]
    }

    func execute(in context: CLIContext) throws {
        let catalog = try catalogOption.load(in: context)
        let result = Catalog(
            catalogVersion: catalog.catalogVersion, reviewStatus: catalog.reviewStatus,
            rules: catalog.rules.map { rule in
                Rule(
                    id: rule.id, group: rule.group, category: rule.category, smarts: rule.smarts,
                    conflicts: rule.conflicts, notes: rule.notes,
                    bands: rule.bands.map {
                        Band(
                            label: $0.label, role: $0.role.rawValue, range: [$0.range.lowerBound, $0.range.upperBound],
                            strength: $0.strength.rawValue, width: $0.width.rawValue, weight: $0.weight
                        )
                    }
                )
            }
        )
        let table = TextTable(
            title: "Catalog \(catalog.catalogVersion) (\(catalog.reviewStatus))",
            header: ["Rule", "Group", "Category", "Primary bands (cm-1)"],
            numericColumns: [], rows: catalog.rules.map { rule in
                [rule.id, rule.group, rule.category, rule.primaryBands.map { Format.range($0.range) }.joined(separator: ", ")]
            }
        )
        try output.emit(result, tables: [table], in: context)
    }
}
