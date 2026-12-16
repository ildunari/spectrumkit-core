import ArgumentParser
import Foundation
import SpectrumCore

/// A column of `spectrumkit extract`, by its command-line name.
struct ExtractColumnArgument: ExpressibleByArgument, Hashable, Sendable {
    var column: ExtractColumn

    /// The command-line name of every column, in table order.
    static let names: [(name: String, column: ExtractColumn)] = [
        ("legend-text", .legendText), ("name", .name), ("file", .file), ("date", .date),
        ("x-unit", .xUnit), ("y-unit", .yUnit), ("range-low", .rangeLow), ("range-high", .rangeHigh), ("points", .points),
        ("first-y", .firstY), ("last-y", .lastY),
        ("min-y", .minimumY), ("min-x", .minimumX), ("max-y", .maximumY), ("max-x", .maximumX),
        ("mean", .mean), ("sd", .standardDeviation),
        ("area-zero", .areaZero), ("area-linear", .areaLinear), ("centroid", .centroid),
        ("peak-position", .peakPosition), ("peak-height", .peakHeight), ("peak-fwhm", .peakFWHM),
        ("y-at-x", .yAtX),
    ]

    init(_ column: ExtractColumn) { self.column = column }

    init?(argument: String) {
        guard let match = Self.names.first(where: { $0.name == argument.trimmingCharacters(in: .whitespaces).lowercased() }) else { return nil }
        column = match.column
    }

    static var allValueStrings: [String] { names.map(\.name) }
}

/// `spectrumkit extract`: chosen numbers over an x range, one row per spectrum.
struct ExtractCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "extract",
        abstract: "Extract numbers over an x range into a table, one row per spectrum.",
        discussion: """
        The app's Analyze > Extract Data to Table. Without --range the whole spectrum is \
        measured. Columns, comma-separated or repeated: \(ExtractColumnArgument.names.map(\.name).joined(separator: ", ")). \
        Default: \(ExtractColumn.defaults.compactMap { c in ExtractColumnArgument.names.first { $0.column == c }?.name }.joined(separator: ",")). \
        y-at-x needs --at.
        """
    )

    @OptionGroup var input: InputOptions

    @Option(help: "x range as low:high. Default: the whole spectrum.")
    var range: RangeArgument?

    @Option(name: .customLong("columns"),
            help: "Columns to write, comma-separated or repeated (see the discussion for names).")
    var columnLists: [String] = []

    @Option(name: .customLong("at"), help: "x position for the y-at-x column.")
    var atX: Double?

    @OptionGroup var output: OutputOptions

    func columns() throws -> [ExtractColumn] {
        let names = columnLists.flatMap { $0.split(separator: ",").map(String.init) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !names.isEmpty else { return ExtractColumn.defaults + (atX != nil ? [.yAtX] : []) }
        var columns: [ExtractColumn] = []
        for name in names {
            guard let argument = ExtractColumnArgument(argument: name) else {
                throw CLIError("Unknown column \"\(name)\". Columns: \(ExtractColumnArgument.allValueStrings.joined(separator: ", ")).")
            }
            if !columns.contains(argument.column) { columns.append(argument.column) }
        }
        return columns
    }

    func execute(in context: CLIContext) throws {
        let columns = try columns()
        if columns.contains(.yAtX), atX == nil { throw CLIError("The y-at-x column needs --at <x>.") }
        if let atX, !atX.isFinite { throw CLIError("--at must be a finite x value.") }
        let set = try input.load(in: context)
        let rows = set.items.map { item -> ExtractRow in
            var date: Date?
            var legendText: String?
            if let projectIndex = item.projectIndex, let id = item.entryID {
                let project = set.projects[projectIndex].project
                let entry = project.entries.first { $0.id == id }
                date = entry.flatMap { project.addedDate(of: $0) }
                legendText = entry?.legendText
            }
            let source = ExtractSource(spectrum: item.spectrum, legendText: legendText, fileName: item.source?.file, date: date)
            return ExtractTable.row(source, range: range?.range, atX: atX)
        }
        switch output.format {
        case .csv, .tsv, .xlsx:
            try output.emitTable("Extract", in: context) { ExtractTable.table(rows, columns: columns, format: $0) }
        case .table:
            let header = columns.map { ExtractTable.heading($0, atX: atX, numberStyle: .decimals(6)) }
            let cells = rows.map { row in
                columns.map { column -> ExportCell in
                    switch ExtractTable.cell(row, column) {
                    case .number(let text): .number(Double(text).map { Format.number($0) } ?? text)
                    case .text(let text): .text(text)
                    }
                }
            }
            try output.emit(rows, tables: [TextTable(header: header, cells: cells)], in: context)
        case .json:
            try output.emit(rows, tables: [], in: context)
        }
    }
}

/// `spectrumkit film-thickness`: thickness from interference fringes.
struct FilmThicknessCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "film-thickness",
        abstract: "Film thickness from interference fringes: d = m / (2·n·cosθ′·Δν̃).",
        discussion: """
        Fringe maxima are found in --range (the whole spectrum without it) as peaks at \
        least --min-prominence-percent of the range's y span tall, or given with --fringe. \
        m is the number of fringe periods between the outermost maxima and Δν̃ their \
        spacing in cm⁻¹; wavelength data converts first. θ′ is the angle inside the film \
        from Snell's law (air outside). The thickness is in µm.
        """
    )

    @OptionGroup var input: InputOptions

    @Option(help: "x range as low:high to look for fringes in. Default: the whole spectrum.")
    var range: RangeArgument?

    @Option(name: .customLong("refractive-index"), help: "The film's refractive index n.")
    var refractiveIndex: Double

    @Option(help: "Angle of incidence in degrees (0 = normal).")
    var angle: Double = 0

    @Option(help: "maxima or minima. Default: maxima.")
    var direction: DirectionArgument = .maxima

    @Option(name: .customLong("min-prominence-percent"), help: "Smallest fringe, as % of the range's y span. Default: 25.")
    var minProminencePercent: Double = FilmThickness.defaultMinimumProminenceFraction * 100

    @Option(name: .customLong("fringe"), help: "Use this fringe position (x units) instead of finding them. Repeat for each fringe.")
    var fringes: [Double] = []

    @OptionGroup var output: OutputOptions

    struct Row: Encodable {
        var spectrum: String
        var entryID: UUID?
        var xUnit: XUnit
        var result: FilmThicknessResult
    }

    func execute(in context: CLIContext) throws {
        guard minProminencePercent.isFinite, minProminencePercent >= 0 else {
            throw CLIError("--min-prominence-percent must be 0 or more.")
        }
        let set = try input.load(in: context)
        var rows: [Row] = []
        for item in set.items {
            let positions = fringes.isEmpty
                ? FilmThickness.fringes(in: item.spectrum, range: range?.range, direction: direction.direction,
                                        minimumProminenceFraction: minProminencePercent / 100)
                : fringes
            do {
                let result = try FilmThickness.estimate(
                    fringes: positions, unit: item.spectrum.xUnit, refractiveIndex: refractiveIndex, incidenceAngleDegrees: angle)
                rows.append(Row(spectrum: item.name, entryID: item.entryID, xUnit: item.spectrum.xUnit, result: result))
            } catch {
                throw CLIError("\(item.name): \(error.errorDescription ?? "\(error)")")
            }
        }
        let header = ["Spectrum", "Thickness (um)", "Fringes", "Periods", "Span (cm-1)", "Mean spacing (cm-1)", "Spacing SD (cm-1)", "n", "Angle", "Angle inside"]
        let cells: [[ExportCell]] = rows.map { row in
            let r = row.result
            return [.text(row.spectrum)] + [
                r.thicknessMicrometers, Double(r.fringes.count), Double(r.periods), r.wavenumberSpan, r.meanSpacing,
            ].map { ExportCell.number(Format.number($0)) } + [
                .number(Format.optional(r.spacingStandardDeviation)),
                .number(Format.number(r.refractiveIndex)), .number(Format.number(r.incidenceAngleDegrees)),
                .number(Format.number(r.refractedAngleDegrees)),
            ]
        }
        try output.emit(rows, tables: [TextTable(header: header, cells: cells)], in: context)
    }
}
