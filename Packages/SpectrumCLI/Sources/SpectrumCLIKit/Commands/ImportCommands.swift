import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit import`: read files into the spectra JSON (or a table).
struct ImportCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "import",
        abstract: "Read spectrum files and print them as spectra JSON, CSV or TSV.",
        discussion: """
        The reader is chosen from the file contents: PerkinElmer .sp, Bruker OPUS, \
        Thermo OMNIC .spa/.spg, Galactic .spc, JCAMP-DX .dx/.jdx, Renishaw .wdf, \
        Princeton .spe, Andor .sif, the spectra JSON this tool writes, or a delimited \
        text table. For tables the delimiter, decimal \
        mark, header, x column and units are detected; override any of them with the \
        options below. A folder is read recursively: every file under it that a reader \
        accepts (hidden files and packages skipped), in path order. When a table's header \
        names no unit, --default-x-unit and --default-y-unit say what to use instead of \
        guessing from the values. Use --plan to see what was detected without importing.
        """
    )

    @OptionGroup var input: InputOptions
    @OptionGroup var output: OutputOptions

    @Flag(help: "Show the detected CSV layout (delimiter, header, columns, units) instead of importing.")
    var plan = false

    func execute(in context: CLIContext) throws {
        guard plan else {
            let set = try input.load(in: context)
            try output.emitSpectra(set.items, in: context)
            return
        }
        var plans: [PlanReport] = []
        for path in try FolderInputs.expand(input.paths(in: context), in: context) {
            let data: Data
            let name: String
            if path == "-" {
                data = context.standardInput()
                name = "stdin"
            } else {
                let url = context.url(for: path)
                guard let contents = FileManager.default.contents(atPath: url.path) else {
                    throw CLIError("Cannot read \(path).")
                }
                data = contents
                name = url.lastPathComponent
            }
            let importer = input.importOptions.inputFormat ?? CLIImporter.detect(data)
            guard importer == .csv else {
                throw CLIError("\(name) is read by the \(importer.title) reader; --plan only describes text tables.")
            }
            let base = (name as NSString).deletingPathExtension
            plans.append(PlanReport(file: name, plan: try input.importOptions.plan(for: data, sourceName: base)))
        }
        try output.emit(plans, tables: plans.map(\.table), in: context)
    }
}

/// What the CSV importer detected in one file.
struct PlanReport: Encodable {
    struct Column: Encodable {
        var number: Int
        var header: String?
        var role: CSVColumnRole
        var name: String
        var numeric: Bool
        var yUnit: YUnit
        var yUnitSource: UnitGuessSource
        var preview: [String]
    }

    var file: String
    var delimiter: CSVDelimiter
    var decimalSeparator: DecimalSeparator
    var headerLine: Int?
    var firstDataLine: Int
    var rowCount: Int
    var xUnit: XUnit
    var xUnitSource: UnitGuessSource
    var xOrder: String?
    var missingValues: MissingValuePolicy
    var preamble: [String]
    var columns: [Column]

    init(file: String, plan: CSVImportPlan) {
        self.file = file
        delimiter = plan.delimiter
        decimalSeparator = plan.decimalSeparator
        headerLine = plan.headerLine
        firstDataLine = plan.firstDataLine
        rowCount = plan.rowCount
        xUnit = plan.xUnit
        xUnitSource = plan.xUnitSource
        xOrder = plan.xOrder?.rawValue
        missingValues = plan.missingValues
        preamble = plan.preamble
        columns = plan.columns.map {
            Column(
                number: $0.index + 1, header: $0.header, role: $0.role, name: $0.name, numeric: $0.isNumeric,
                yUnit: $0.yUnit, yUnitSource: $0.yUnitSource, preview: $0.preview
            )
        }
    }

    var table: TextTable {
        TextTable(
            title: "\(file): \(delimiter.label.lowercased())-separated, decimal \(decimalSeparator.rawValue), header line \(headerLine.map(String.init) ?? "none"), data from line \(firstDataLine), \(rowCount) rows, x in \(xUnit.asciiSymbol) (from \(xUnitSource.rawValue))",
            header: ["Column", "Header", "Role", "Name", "Y unit", "Unit from"],
            numericColumns: [0], rows: columns.map {
                ["\($0.number)", $0.header ?? "", $0.role.rawValue, $0.name, $0.role == .y ? $0.yUnit.exportTitle : "", $0.role == .y ? $0.yUnitSource.rawValue : ""]
            }
        )
    }
}

/// `spectrumkit info`: facts about each spectrum.
struct InfoCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "info",
        abstract: "Describe spectra: points, units, ranges, spacing, source metadata and processing history."
    )

    @OptionGroup var input: InputOptions
    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        let summaries = set.items.map(SpectrumSummary.init)
        try output.emit(summaries, tables: [SpectrumSummary.table(set.items)], in: context)
    }
}

/// `spectrumkit convert`: write spectra as CSV, TSV, JCAMP-DX, XLSX or JSON.
struct ConvertCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "convert",
        abstract: "Convert spectra to CSV, TSV, JCAMP-DX, Excel (XLSX) or spectra JSON (the app's data export).",
        discussion: """
        CSV and TSV match the app's File > Export > Spectra: spectra sharing x values \
        share one x column. JCAMP-DX writes one .jdx file, a LINK file holding every \
        spectrum when there are several, with each enabled processing step as a \
        comment line. XLSX writes an Excel workbook with the same columns, numbers as \
        numbers and a bold, frozen header row. --layout separate writes one file per \
        spectrum into the --output folder; --layout sheets (XLSX only) writes one \
        workbook with a sheet per spectrum. Project inputs export their processed \
        spectra; `spectrumkit export` writes each spectrum to its own file with a \
        name template.
        """
    )

    enum Target: String, ExpressibleByArgument, CaseIterable {
        case csv, tsv, jcamp, xlsx, json

        init?(argument: String) {
            switch argument.lowercased() {
            case "jcamp", "jcamp-dx", "jdx", "dx": self = .jcamp
            case "excel": self = .xlsx
            default: self.init(rawValue: argument.lowercased())
            }
        }
    }

    enum Layout: String, ExpressibleByArgument, CaseIterable {
        case combined, separate, sheets
    }

    @OptionGroup var input: InputOptions

    @Option(help: "Output format: csv, tsv, jcamp (JCAMP-DX .jdx), xlsx (Excel) or json.")
    var to: Target = .csv

    @Option(help: "combined (one table), separate (one file per spectrum, needs --output) or sheets (one XLSX workbook, a sheet per spectrum).")
    var layout: Layout = .combined

    @Option(name: .customLong("export-y-unit"), help: "Convert y between absorbance and transmittance. Rejects unconvertible units or %T <= 0.")
    var exportYUnit: YUnitArgument?

    @Option(name: .customLong("export-x-unit"), help: "Convert x to wavenumber, nm, um, ev, kev or thz. Spectra with an x value that has no value in that unit (0 cm-1 has no wavelength) keep their own.")
    var exportXUnit: XUnitArgument?

    @Option(name: .shortAndLong, help: "Output file (or folder for --layout separate). Default: standard output.")
    var output: String?

    @Flag(help: "Indent JSON output.")
    var pretty = false

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        var options = OutputOptions()
        options.format = switch to {
        case .csv, .jcamp: .csv
        case .tsv: .tsv
        case .xlsx: .xlsx
        case .json: .json
        }
        if layout == .sheets, to != .xlsx {
            throw CLIError("--layout sheets is for --to xlsx; other formats have no sheets (use separate for one file per spectrum).")
        }
        options.output = output
        options.pretty = pretty
        var items = set.items
        if let target = exportXUnit?.unit {
            items = items.map { item in
                var item = item
                if let converted = item.spectrum.convertingX(to: target) {
                    item.spectrum = converted
                } else {
                    context.warn("\(item.name): some x values have no value in \(target.symbol), so it keeps \(item.spectrum.xUnit.symbol).")
                }
                return item
            }
        }
        if let target = exportYUnit?.unit {
            items = try items.map { item in
                var item = item
                do {
                    item.spectrum = try item.spectrum.converted(to: target)
                } catch {
                    throw CLIError("\(item.name): \(ErrorMessages.describe(error))")
                }
                return item
            }
        }
        let base = output.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? "Spectra"
        if to == .jcamp {
            try writeJCAMP(items, baseName: base, in: context)
            return
        }
        try options.emitSpectra(
            items, in: context,
            layout: layout == .separate ? .separateFiles : .combined,
            yUnit: nil,
            baseName: base,
            sheetPerSpectrum: layout == .sheets
        )
    }

    private func writeJCAMP(_ items: [LoadedSpectrum], baseName: String, in context: CLIContext) throws {
        let files = try JCAMPDXWriter.exportFiles(
            for: items.map { JCAMPDXWriter.Item($0.spectrum, notes: JCAMPDXWriter.historyNotes($0.history)) },
            layout: layout == .separate ? .separateFiles : .combined,
            options: JCAMPDXWriter.Options(yUnit: nil, nonPositiveTransmittance: .fail),
            baseName: baseName
        )
        if layout == .separate {
            guard let output, output != "-" else {
                throw CLIError("--layout separate writes one file per spectrum; give a folder with --output.")
            }
            let folder = context.url(for: output)
            for file in files {
                try FileWriting.write(file.data, to: folder.appendingPathComponent(file.fileName))
            }
            context.write(files.map { folder.appendingPathComponent($0.fileName).path }.joined(separator: "\n") + "\n")
        } else if let output, output != "-" {
            try FileWriting.write(files.first?.data ?? Data(), to: context.url(for: output))
        } else {
            context.write(files.first?.text ?? "")
        }
    }
}
