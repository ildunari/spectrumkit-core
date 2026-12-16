import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit pca …`: principal component analysis of a set of spectra, and
/// projection of new spectra onto a saved model.
struct PCACommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pca",
        abstract: "Explore variation across spectra with principal component analysis.",
        discussion: """
        PCA shows where a set of spectra varies most, whatever the cause: baseline, \
        water vapour, detector drift and sample presentation count as much as \
        chemistry. A cluster in the scores does not establish a chemical class, and a \
        loading is a direction of variation, not the spectrum of a component. Colour \
        the scores by batch or instrument (--groups) to look for confounding.
        """,
        subcommands: [PCAFitCommand.self, PCAProjectCommand.self]
    )

    enum Grid: String, ExpressibleByArgument, CaseIterable {
        case shared, interpolate
        var policy: PCAGridPolicy { self == .shared ? .requireCommon : .interpolate }
    }

    static func run<T>(_ body: () throws(PCAError) -> T) throws -> T {
        do { return try body() } catch { throw CLIError(error.description) }
    }

    static func number(_ value: Double?) -> String { value.map { Format.number($0) } ?? "" }
}

/// `spectrumkit pca fit`.
struct PCAFitCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "fit",
        abstract: "Fit a PCA model and print explained variance, scores, T² and Q.",
        discussion: """
        Every channel is mean-centred. --scale auto also divides each channel by its \
        standard deviation; --scale snv applies SNV to each spectrum over the model's \
        channels first. The first spectrum's x values inside --range, minus every \
        --exclude, are the grid; other spectra must have the same x values unless \
        --grid interpolate. Units must match; nothing is converted. --model-file saves \
        the frozen model for `pca project`. csv, tsv and xlsx add the loadings table.
        """
    )

    enum Scale: String, ExpressibleByArgument, CaseIterable {
        case none, auto, snv
    }

    enum Normalize: String, ExpressibleByArgument, CaseIterable {
        case area, peak
    }

    @OptionGroup var input: InputOptions

    @Option(help: "Number of principal components to keep.")
    var components: Int = 2

    @Option(help: "x range the model reads, low:high. Default: the first spectrum's whole range.")
    var range: RangeArgument?

    @Option(name: .customLong("exclude"), help: "x range left out, low:high (repeatable), such as a water-vapour region.")
    var excluded: [RangeArgument] = []

    @Option(help: "Channel scaling after centring: none, auto (unit variance per channel) or snv (per spectrum).")
    var scale: Scale = .none

    @Option(help: "Normalize each spectrum first: area (area = 1) or peak (highest y = 1), measured inside --range or the whole spectrum.")
    var normalize: Normalize?

    @Option(help: "shared (x values must match the first spectrum's, the default) or interpolate (linear, reported per spectrum).")
    var grid: PCACommand.Grid = .shared

    @Option(help: "CSV/TSV whose first column names a spectrum (name or file name) and whose other columns are groups such as batch or instrument. Needs a header row.")
    var groups: String?

    @Option(name: .customLong("model-file"), help: "Write the frozen model as JSON here, for `pca project`.")
    var modelFile: String?

    @OptionGroup var output: OutputOptions

    struct Report: Encodable {
        var analysis: PCAResult
        var modelFile: String?
        /// Rows of --groups that named no input spectrum.
        var unmatchedGroupRows: [String]
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        let sheet = try groups.map { try GroupSheet(path: $0, items: set.items, in: context) }
        let samples = set.items.enumerated().map { index, item in
            PCASample(name: item.name, spectrum: item.spectrum, groups: sheet?.values[index] ?? [:])
        }
        let pretreatment: PCARowPretreatment = switch (scale, normalize) {
        case (.snv, .some): throw CLIError("Give --scale snv or --normalize, not both.")
        case (.snv, nil): .snv
        case (_, .area?): .normalize(.area(range: range?.range, baseline: .zero, target: 1))
        case (_, .peak?): .normalize(.peak(range: range?.range, target: 1))
        case (_, nil): .none
        }
        let options = PCAOptions(
            components: components, range: range?.range, excludedRanges: excluded.map(\.range),
            rowPretreatment: pretreatment, scaling: scale == .auto ? .autoscale : .meanCenter, grid: grid.policy)
        let result = try PCACommand.run { () throws(PCAError) in
            try PCAResult(samples: samples, options: options, groupColumns: sheet?.columns ?? [])
        }
        if let modelFile {
            try FileWriting.write(JSONOutput.encode(result.model, pretty: true), to: context.url(for: modelFile))
        }
        let report = Report(analysis: result, modelFile: modelFile, unmatchedGroupRows: sheet?.unmatched ?? [])
        var tables = [Self.components(result), Self.scores(result)]
        if output.format.tableFile != nil { tables.append(Self.loadings(result.model)) }
        try output.emit(report, tables: tables, in: context)
    }

    static func components(_ result: PCAResult) -> TextTable {
        TextTable(
            title: "Explained variance", header: ["Component", "Eigenvalue", "Explained %", "Cumulative %", "Retained"],
            numericColumns: [0, 1, 2, 3], rows: result.components.map {
                [String($0.component), Format.number($0.eigenvalue), Format.number(100 * $0.explainedVarianceRatio),
                 Format.number(100 * $0.cumulativeExplainedVarianceRatio), $0.retained ? "yes" : "no"]
            })
    }

    static func scores(_ result: PCAResult) -> TextTable {
        let k = result.model.componentCount
        let first = 1 + result.groupColumns.count
        return TextTable(
            title: "Scores", header: ["Sample"] + result.groupColumns + (1...k).map { "PC\($0)" } + ["T²", "Q", "Interpolated"],
            numericColumns: Set(first..<(first + k + 2)), rows: result.samples.map { sample in
                [sample.name] + sample.groups.map { $0 ?? "" } + sample.scores.map { Format.number($0) }
                    + [Format.number(sample.hotellingT2), Format.number(sample.residualQ), sample.interpolated ? "yes" : "no"]
            })
    }

    static func loadings(_ model: PCAModel) -> TextTable {
        TextTable(
            title: "Loadings", header: ["x (\(model.xUnit.symbol))"] + (1...model.componentCount).map { "PC\($0)" },
            numericColumns: Set(0...model.componentCount), rows: model.xGrid.indices.map { j in
                [Format.number(model.xGrid[j], digits: 10)] + model.loadings.map { Format.number($0[j]) }
            })
    }
}

/// `spectrumkit pca project`.
struct PCAProjectCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "project",
        abstract: "Place new spectra in a saved PCA model without refitting it.",
        discussion: """
        Applies the model's frozen preprocessing (its range, exclusions, pretreatment, \
        means and scales) and prints each spectrum's scores, Hotelling T² and Q residual, \
        each against the model's approximate 99 % limit (not-assessed when the model has \
        none). A spectrum must share the model's units and cover its grid. The model \
        file is only read.
        """
    )

    @Argument(help: "Model JSON written by `pca fit --model-file`.")
    var model: String

    @OptionGroup var input: InputOptions

    @Option(help: "shared (x values must match the model's grid, the default) or interpolate (linear, reported per spectrum).")
    var grid: PCACommand.Grid = .shared

    @OptionGroup var output: OutputOptions

    struct Report: Encodable {
        var components: Int
        var hotellingLimit: Double?
        var residualLimit: Double?
        var limitConfidence: Double
        var projections: [PCAProjection]
        var notes: [String]
    }

    func execute(in context: CLIContext) throws {
        let frozen: PCAModel
        do {
            frozen = try JSONOutput.decoder().decode(PCAModel.self, from: Data(contentsOf: context.url(for: model)))
        } catch {
            throw CLIError("\(model) is not a SpectrumKit PCA model file (\(error.localizedDescription)).")
        }
        let set = try input.load(in: context)
        let projections = try PCACommand.run { () throws(PCAError) in
            try frozen.project(set.items.map { ($0.name, $0.spectrum) }, grid: grid.policy)
        }
        let report = Report(
            components: frozen.componentCount, hotellingLimit: frozen.hotellingLimit, residualLimit: frozen.residualLimit,
            limitConfidence: frozen.limitConfidence, projections: projections, notes: PCAResult.interpretationNotes)
        let k = frozen.componentCount
        let table = TextTable(
            title: "Projection (T² limit \(PCACommand.number(frozen.hotellingLimit)), Q limit \(PCACommand.number(frozen.residualLimit)))",
            header: ["Spectrum"] + (1...k).map { "PC\($0)" } + ["T²", "T² check", "Q", "Q check", "Interpolated"],
            numericColumns: Set(1...(k + 1)).union([k + 3]), rows: projections.map { p in
                [p.name] + p.scores.map { Format.number($0) }
                    + [Format.number(p.hotellingT2), p.hotellingCheck.rawValue, Format.number(p.residualQ), p.residualCheck.rawValue,
                       p.interpolated ? "yes" : "no"]
            })
        try output.emit(report, tables: [table], in: context)
    }
}

/// The --groups sheet: one row per spectrum, the first column naming it.
struct GroupSheet {
    var columns: [String]
    /// Group values per input index.
    var values: [Int: [String: String]] = [:]
    var unmatched: [String] = []

    init(path: String, items: [LoadedSpectrum], in context: CLIContext) throws {
        let text = String(decoding: try Data(contentsOf: context.url(for: path)), as: UTF8.self)
        let rows = ConcentrationOptions.rows(of: text).map { $0.map { $0.trimmingCharacters(in: .whitespaces) } }
        guard let header = rows.first, header.count >= 2 else {
            throw CLIError("\(path) needs a header row: a sample column, then one column per group (such as batch, instrument).")
        }
        columns = Array(header.dropFirst())
        guard Set(columns).count == columns.count, !columns.contains(where: \.isEmpty) else {
            throw CLIError("\(path): group column names must be distinct and not empty.")
        }
        for (number, row) in rows.dropFirst().enumerated() {
            guard let key = row.first, !key.isEmpty else { continue }
            let matches = items.indices.filter { Self.names(items[$0]).contains(key) }
            guard let index = matches.first else { unmatched.append(key); continue }
            guard matches.count == 1 else {
                throw CLIError("\(path), row \(number + 2): \(matches.count) inputs are called \"\(key)\".")
            }
            guard values[index] == nil else { throw CLIError("\(path) lists \"\(key)\" twice.") }
            var groups: [String: String] = [:]
            for (column, value) in zip(columns, row.dropFirst()) where !value.isEmpty { groups[column] = value }
            values[index] = groups
        }
    }

    /// What a sheet row may call an input: its name, its file name, or that without the extension.
    static func names(_ item: LoadedSpectrum) -> Set<String> {
        var names: Set<String> = [item.name]
        if let file = item.source?.file {
            let url = URL(fileURLWithPath: file)
            names.insert(url.lastPathComponent)
            names.insert(url.deletingPathExtension().lastPathComponent)
        }
        return names
    }
}
