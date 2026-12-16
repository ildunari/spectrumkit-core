import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit series`: ordered experiments (time, temperature, position, concentration).
struct SeriesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "series",
        abstract: "Measure bands against a declared coordinate across an ordered series of spectra.",
        discussion: """
        Each spectrum gets one numeric coordinate you declare (time, temperature, \
        stage position, concentration), with a unit and a label. SpectrumKit does not \
        read coordinates from the files. Maps and imaging, kinetic model fitting and \
        2D correlation spectroscopy are not built.
        """,
        subcommands: [SeriesTableCommand.self]
    )
}

/// A declared band, `low:high:metric`; the metric defaults to area.
struct SeriesBandArgument: ExpressibleByArgument, Hashable, Sendable {
    var range: ClosedRange<Double>
    var metric: SeriesBandMetric

    init?(argument: String) {
        let parts = argument.split(separator: ":", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard parts.count == 2 || parts.count == 3,
              let range = RangeArgument(argument: "\(parts[0]):\(parts[1])")?.range else { return nil }
        self.range = range
        if parts.count == 3 {
            guard let metric = SeriesBandMetric(rawValue: parts[2].lowercased()) else { return nil }
            self.metric = metric
        } else {
            metric = .area
        }
    }

    static var defaultCompletionKind: CompletionKind { .default }

    var name: String { "\(Format.range(range)) \(metric.rawValue)" }
}

/// `spectrumkit series table`: one row per spectrum, one column per band.
struct SeriesTableCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "table",
        abstract: "Tabulate band areas, heights, positions, FWHM or centroids against a declared coordinate.",
        discussion: """
        Rows are sorted by coordinate. A band that cannot be measured on a spectrum \
        (outside or partly outside its x range, no peak in the band, no half-height \
        width, no centroid) is "not assessed" with the reason, never zero. Spectra \
        that mix x or y units are refused. Per band: the per-coordinate mean and SD of \
        replicates, the first and last values and their change, and Spearman's rho \
        over coordinate means with n (a rank correlation, not a significance test; no \
        p-value is computed). Uneven coordinate steps are flagged.

          spectrumkit series table t*.csv --coordinates 0,5,10,20 --unit min --label time \\
              --band 1700:1760:area --band 1700:1760:position -f table
        """
    )

    @OptionGroup var input: InputOptions

    @Option(name: .customLong("coordinate-sheet"), help: "CSV/TSV: spectrum name, coordinate, optional unit. A header row is skipped.")
    var coordinateSheet: String?

    @Option(help: "Coordinates in input order, comma separated, such as 0,5,10.")
    var coordinates: String?

    @Option(help: "The coordinate's unit, such as min or °C. Required unless the sheet has a unit column.")
    var unit: String?

    @Option(help: "What the coordinate is, such as time or temperature.")
    var label: String = "coordinate"

    @Option(name: .customLong("band"), help: "A band low:high:metric in the spectra's x unit; metric area (default), height, position, fwhm or centroid (repeatable).")
    var bands: [SeriesBandArgument] = []

    @Option(help: "Area, height and centroid baseline: zero or linear (straight line between the range ends).")
    var baseline: IntegrateCommand.Baseline = .linear

    @Option(help: "Band direction: maxima or minima. Default: minima for %T and %R, maxima otherwise.")
    var direction: DirectionArgument?

    @Option(help: "Position and FWHM: smallest peak prominence, as % of each spectrum's y span.")
    var prominence: Double = 5

    @OptionGroup var output: OutputOptions

    func validate() throws {
        guard (coordinateSheet == nil) != (coordinates == nil) else {
            throw ValidationError("Give the coordinates with either --coordinate-sheet file or --coordinates a,b,c.")
        }
        guard !bands.isEmpty else { throw ValidationError("Declare at least one --band low:high:metric.") }
        guard prominence.isFinite, prominence >= 0 else { throw ValidationError("--prominence must be zero or more.") }
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        let (values, sheetUnit) = try coordinateValues(for: set, in: context)
        if let unit, let sheetUnit, unit != sheetUnit {
            throw CLIError("--unit \(unit) disagrees with the sheet's unit \(sheetUnit).")
        }
        guard let resolvedUnit = (unit ?? sheetUnit).flatMap({ $0.isEmpty ? nil : $0 }) else {
            throw CLIError("Declare the coordinate's unit with --unit, or a unit column in the sheet.")
        }
        let members = zip(set.items, values).map { SeriesMember(name: $0.name, spectrum: $0.spectrum, coordinate: $1) }
        let declared = bands.map {
            SeriesBand(name: $0.name, range: $0.range, metric: $0.metric, baseline: baseline.value, direction: direction?.direction)
        }
        let table = try SeriesTable.build(
            members, axis: SeriesAxis(label: label, unit: resolvedUnit), bands: declared,
            options: SeriesTableOptions(peakProminencePercent: prominence))
        try output.emit(table, tables: SeriesTableText.tables(table), in: context)
    }

    /// Each input's coordinate in input order, and the sheet's unit when it has one.
    func coordinateValues(for set: InputSet, in context: CLIContext) throws -> ([Double], String?) {
        if let coordinates {
            let values = try coordinates.split(separator: ",", omittingEmptySubsequences: false).map { word -> Double in
                let text = word.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { throw CLIError("--coordinates has an empty value; give one number per spectrum, in input order.") }
                guard let value = Double(text), value.isFinite else { throw CLIError("--coordinates: \"\(text)\" is not a number.") }
                return value
            }
            guard values.count == set.items.count else {
                throw CLIError("--coordinates gives \(values.count) values for \(set.items.count) spectra; give one per spectrum, in input order.")
            }
            return (values, nil)
        }
        guard let coordinateSheet else { return ([], nil) }
        let text = String(decoding: try Data(contentsOf: context.url(for: coordinateSheet)), as: UTF8.self)
        var table: [String: Double] = [:]
        var units: [String] = []
        for (number, fields) in ConcentrationOptions.rows(of: text).enumerated() {
            let fields = fields.map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count >= 2, !fields[0].isEmpty else { continue }
            guard let value = Double(fields[1].replacingOccurrences(of: ",", with: ".")), value.isFinite else {
                if number == 0 { continue } // header
                throw CLIError("\(coordinateSheet), row \(number + 1): \"\(fields[1])\" is not a number.")
            }
            if let earlier = table[fields[0]], earlier != value {
                throw CLIError("\(coordinateSheet) gives \"\(fields[0])\" twice, as \(Format.number(earlier)) and \(Format.number(value)).")
            }
            table[fields[0]] = value
            if fields.count >= 3, !fields[2].isEmpty, !units.contains(fields[2]) { units.append(fields[2]) }
        }
        guard units.count <= 1 else {
            throw CLIError("\(coordinateSheet) mixes coordinate units (\(units.joined(separator: ", "))). Convert them to one unit first.")
        }
        let values = try set.items.map { item in
            guard let value = ConcentrationOptions.lookUp(item, in: table) else {
                throw CLIError("No coordinate for \"\(item.name)\" in \(coordinateSheet). Add it, or leave the spectrum out.")
            }
            return value
        }
        return (values, units.first)
    }
}
