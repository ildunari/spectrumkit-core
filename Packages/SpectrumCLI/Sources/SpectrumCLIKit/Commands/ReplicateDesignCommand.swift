import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit replicates design`: band endpoints summarized over a declared
/// sample design, with n counted at the independent unit.
struct ReplicateDesignCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "design",
        abstract: "Summarize and compare band endpoints over a sample sheet, counting n at the independent unit.",
        discussion: """
        The sample sheet (CSV or TSV, one row per spectrum) names each spectrum's \
        specimen, preparation batch, technical replicate, condition, and optionally a \
        pair ID and an exclusion with its reason. The independent unit (specimen or \
        batch, from a unit column or --unit) is the sample size: technical scans are \
        averaged into a specimen mean, and with batch as the unit, specimen means into \
        a batch mean, so more scans or more specimens from one batch never raise n. \
        Each band's mean, SD and Student-t interval per condition are over unit means. \
        --compare a,b estimates b − a: a paired t on unit differences when the sheet \
        has pair IDs, else Welch's t. Every result is given for all rows and again \
        with the sheet's exclusions applied. The numbers assume independent, roughly \
        normal unit means; a p value is not the probability that conditions differ \
        and is not corrected for several bands. Unit outliers are listed for review, \
        never removed.
        """
    )

    @OptionGroup var input: InputOptions

    @Option(help: "Sample sheet, CSV or TSV.")
    var sheet: String

    @Option(name: .customLong("band"), help: "Band endpoint as low:high or low:high:area|height, in the spectra's x unit (repeatable).")
    var bands: [DesignBandArgument] = []

    @Option(help: "zero (y = 0) or linear (straight line between the range ends).")
    var baseline: IntegrateCommand.Baseline = .linear

    @Option(help: "Independent unit when the sheet has no unit column: specimen or batch.")
    var unit: UnitArgument?

    @Option(help: "Two conditions to compare, as first,second; the difference is second − first.")
    var compare: String?

    @Option(help: "Confidence level of every interval, from 0 to 1.")
    var level: Double = 0.95

    @OptionGroup var output: OutputOptions

    enum UnitArgument: String, ExpressibleByArgument, CaseIterable {
        case specimen, batch
        var level: IndependentUnitLevel { self == .specimen ? .specimen : .batch }
    }

    struct Report: Codable {
        var sheet: String
        var design: ReplicateDesignReport
        /// Input spectra no sheet row names; they are not analyzed.
        var unlistedSpectra: [String]
        /// What file-name grouping would infer, beside the sheet's specimens.
        var groupingPreview: SampleGroupingPreview
    }

    func validate() throws {
        guard !bands.isEmpty else { throw ValidationError("Give at least one --band low:high.") }
        guard level > 0, level < 1, 0.5 + level / 2 < 1 else { throw ValidationError("--level must be between 0 and 1, such as 0.95.") }
        if let compare, Self.conditions(compare) == nil {
            throw ValidationError("--compare \(compare): write it as first,second.")
        }
    }

    static func conditions(_ text: String) -> (first: String, second: String)? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }

    func execute(in context: CLIContext) throws {
        let data: Data
        do { data = try Data(contentsOf: context.url(for: sheet)) } catch {
            throw CLIError("The sample sheet \(sheet) could not be read.")
        }
        let design: SampleSheet
        do { design = try SampleSheetParser.parse(data, unitLevel: unit?.level) } catch {
            throw CLIError("\(sheet): \(error.message)")
        }
        let set = try input.load(in: context)
        let items = ReplicateGroupOptions.items(set)
        let match = try design.match(items.map { ($0.id, $0.name, $0.file) })
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let unlisted = match.unlistedSpectra.compactMap { byID[$0]?.name }
        if !unlisted.isEmpty {
            context.warn("\(unlisted.count) input spectra are not in the sample sheet and were left out: \(unlisted.joined(separator: ", ")).")
        }
        if !match.unmatchedRows.isEmpty {
            let lines = match.unmatchedRows.map { String(design.rows[$0].line) }.joined(separator: ", ")
            context.warn("\(match.unmatchedRows.count) sample-sheet rows name no input spectrum (lines \(lines)); they are listed as missing.")
        }
        let preview = design.groupingPreview(match.spectrumForRow.compactMapValues { id in
            byID[id].map { ReplicateGroupOptions.groupingName(name: $0.name, file: $0.file) }
        })
        if !preview.agreesWithSheet {
            context.warn("Grouping by file name would group these spectra differently from the sample sheet's specimens; the sheet is used.")
        }

        let spectra = match.spectrumForRow.compactMapValues { byID[$0]?.item.spectrum }
        let endpoints = try bands.map { argument in
            let band = argument.band(baseline: baseline.value)
            return (name: band.name, band: band, observations: try ReplicateDesign.observations(of: band, sheet: design, spectra: spectra))
        }
        let report = try ReplicateDesign.report(design, endpoints: endpoints, compare: compare.flatMap(Self.conditions), confidenceLevel: level)
        let result = Report(sheet: sheet, design: report, unlistedSpectra: unlisted, groupingPreview: preview)
        try output.emit(result, tables: Self.tables(result), in: context)
    }
}

/// `--band low:high[:area|height]`.
struct DesignBandArgument: ExpressibleByArgument, Hashable, Sendable {
    var range: ClosedRange<Double>
    var kind: BandMeasureKind

    init?(argument: String) {
        let parts = argument.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard (2...3).contains(parts.count), let a = Double(parts[0]), let b = Double(parts[1]),
              a.isFinite, b.isFinite, a != b
        else { return nil }
        range = min(a, b)...max(a, b)
        if parts.count == 3 {
            guard let kind = BandMeasureKind(rawValue: parts[2].lowercased()) else { return nil }
            self.kind = kind
        } else {
            kind = .area
        }
    }

    func band(baseline: IntegrationBaseline) -> QuantBand {
        QuantBand(name: "\(Format.range(range)) \(kind.rawValue)", range: range, baseline: baseline, kind: kind)
    }

    static var defaultCompletionKind: CompletionKind { .default }
}
