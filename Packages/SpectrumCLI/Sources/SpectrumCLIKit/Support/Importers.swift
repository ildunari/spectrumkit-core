import ArgumentParser
import Foundation
import SpectrumCore

/// Every file reader the CLI can use. When SpectrumCore gains a reader (a new
/// `SourceFormat`, or a public `…Reader` / `…Importer` type), add a case here;
/// `CLICoverageTests` fails until you do.
enum CLIImporter: String, CaseIterable, ExpressibleByArgument, Sendable {
    /// PerkinElmer `.sp` binary files.
    case sp
    /// Bruker OPUS files (`.0`, `.1`, … extensions).
    case opus
    /// Thermo OMNIC `.spa` (one spectrum) and `.spg` (a group of spectra).
    case omnic
    /// Galactic / Thermo GRAMS `.spc` files, which can hold several spectra.
    case spc
    /// JCAMP-DX text files (`.dx`, `.jdx`, `.jcamp`); a LINK file can hold several spectra.
    case jcamp
    /// Renishaw WiRE `.wdf` Raman files; a series or map holds one spectrum per point.
    case wdf
    /// Princeton Instruments `.spe` (WinSpec 2.x and LightField 3.0); one spectrum per frame and region.
    case spe
    /// Andor Solis `.sif`; one spectrum per frame (kinetic series) and row.
    case sif
    /// CSV, TSV and other delimited text tables.
    case csv
    /// The CLI's own spectra JSON (`SpectraDocument`), as written by other commands.
    case json

    /// The SpectrumCore type that does the reading.
    var coreReader: String? {
        switch self {
        case .sp: "PerkinElmerSPReader"
        case .opus: "BrukerOPUSReader"
        case .omnic: "ThermoOMNICReader"
        case .spc: "GalacticSPCReader"
        case .jcamp: "JCAMPDXReader"
        case .wdf: "RenishawWDFReader"
        case .spe: "PrincetonSPEReader"
        case .sif: "AndorSIFReader"
        case .csv: "CSVImporter"
        case .json: nil
        }
    }

    /// The `SourceFormat` values this reader stores on a project's source files.
    var sourceFormats: [SourceFormat] {
        switch self {
        case .sp: [.perkinElmerSP]
        case .opus: [.brukerOPUS]
        case .omnic: [.thermoOMNIC]
        case .spc: [.galacticSPC]
        case .jcamp: [.jcampDX]
        case .wdf: [.renishawWDF]
        case .spe: [.princetonSPE]
        case .sif: [.andorSIF]
        case .csv: [.csv, .tsv]
        case .json: [Self.spectraJSONFormat]
        }
    }

    /// The SpectrumCore format whose extensions this reader takes; nil for `.json`.
    var importFormat: ImportFormat? {
        switch self {
        case .sp: .perkinElmerSP
        case .opus: .brukerOPUS
        case .omnic: .thermoOMNIC
        case .spc: .galacticSPC
        case .jcamp: .jcampDX
        case .wdf: .renishawWDF
        case .spe: .princetonSPE
        case .sif: .andorSIF
        case .csv: .table
        case .json: nil
        }
    }

    /// For `formats`. OPUS files are numbered, so it lists a few and says so.
    var fileExtensions: [String] {
        switch self {
        case .opus: ["0", "1", "2 and other numbers"]
        case .json: ["json"]
        default: importFormat?.fileExtensions ?? []
        }
    }

    var title: String {
        switch self {
        case .sp: "PerkinElmer .sp"
        case .opus: "Bruker OPUS"
        case .omnic: "Thermo OMNIC .spa / .spg"
        case .spc: "Galactic SPC"
        case .jcamp: "JCAMP-DX"
        case .wdf: "Renishaw WiRE .wdf"
        case .spe: "Princeton Instruments .spe"
        case .sif: "Andor Solis .sif"
        case .csv: "CSV / TSV / delimited text"
        case .json: "SpectrumKit spectra JSON"
        }
    }

    /// Stored on each `SourceFile`. Keep every value except `.json` in step with the
    /// app's `ImportReader.DecoderVersion` so projects written by either look the same.
    var decoderVersion: String {
        switch self {
        case .sp: "PerkinElmerSPReader 2"
        case .opus: "BrukerOPUSReader 3"
        case .omnic: "ThermoOMNICReader 1"
        case .spc: "GalacticSPCReader 1"
        case .jcamp: "JCAMPDXReader 2"
        case .wdf: "RenishawWDFReader 2"
        case .spe: "PrincetonSPEReader 2"
        case .sif: "AndorSIFReader 3"
        case .csv: "CSVImporter 1"
        case .json: "spectrumkit-cli spectra JSON 1"
        }
    }

    static let spectraJSONFormat: SourceFormat = "spectrumkit-json"

    /// Picks a reader from the bytes, in the app's order (`ImportReader.prepare`):
    /// the contents decide, not the extension.
    static func detect(_ data: Data) -> CLIImporter {
        if SpectraDocument.looksLikeDocument(data) { return .json }
        if PerkinElmerSPReader.canRead(data) { return .sp }
        if BrukerOPUSReader.canRead(data) { return .opus }
        if ThermoOMNICReader.canRead(data) { return .omnic }
        if RenishawWDFReader.canRead(data) { return .wdf }
        if AndorSIFReader.canRead(data) { return .sif }
        if PrincetonSPEReader.canRead(data) { return .spe }
        if GalacticSPCReader.canRead(data) { return .spc }
        if JCAMPDXReader.canRead(data) { return .jcamp }
        return .csv
    }
}

/// How to read input files. Only the CSV settings (and --all-blocks for OPUS)
/// change anything for binary formats.
struct ImportOptions: ParsableArguments {
    @Option(name: .customLong("input-format"), help: "Reader to use: sp, opus, omnic, spc, jcamp, wdf, spe, sif, csv or json. Default: detect from the contents.")
    var inputFormat: CLIImporter?

    @Flag(name: .customLong("all-blocks"), help: "OPUS: read every spectrum block (absorbance, sample, reference…), not just the main one.")
    var allBlocks = false

    @Option(help: "CSV delimiter: comma, semicolon, tab or whitespace. Default: detect.")
    var delimiter: DelimiterArgument?

    @Option(help: "CSV decimal mark: point or comma. Default: detect.")
    var decimal: DecimalArgument?

    @Option(name: .customLong("header-line"), help: "CSV header is on this 1-based line; data starts on the next.")
    var headerLine: Int?

    @Flag(name: .customLong("no-header"), help: "The CSV file has no header row.")
    var noHeader = false

    @Option(name: .customLong("x-column"), help: "1-based CSV column holding x. Default: detect.")
    var xColumn: Int?

    @Option(name: .customLong("y-column"), help: "1-based CSV column to import as a spectrum (repeatable). Default: every numeric column after x.")
    var yColumns: [Int] = []

    @Option(name: .customLong("x-unit"), help: "x unit for CSV input: wavenumber, nm, um, ev, kev, thz, raman-shift or pixel. Default: detect.")
    var xUnit: XUnitArgument?

    @Option(name: .customLong("y-unit"), help: "y unit for CSV input: absorbance, transmittance, arbitrary, reflectance or kubelka-munk. Default: detect.")
    var yUnit: YUnitArgument?

    @Option(name: .customLong("default-x-unit"), help: "x unit for CSV input whose header names none (wavenumber, nm, um, ev, kev, thz, raman-shift or pixel). A unit in the header wins. Default: guess from the values.")
    var defaultXUnit: XUnitArgument?

    @Option(name: .customLong("default-y-unit"), help: "y unit for CSV columns whose header names none (absorbance, transmittance, arbitrary, reflectance or kubelka-munk). A unit in the header wins. Default: guess from the values.")
    var defaultYUnit: YUnitArgument?

    @Flag(name: .customLong("skip-missing"), help: "Leave out CSV points with empty or NaN cells instead of failing.")
    var skipMissing = false

    func validate() throws {
        if headerLine != nil && noHeader {
            throw ValidationError("Use either --header-line or --no-header, not both.")
        }
    }

    var csvOptions: CSVImportOptions {
        CSVImportOptions(
            delimiter: delimiter?.value,
            decimalSeparator: decimal?.value,
            header: noHeader ? .none : headerLine.map { .line($0) } ?? .automatic,
            defaultXUnit: defaultXUnit?.unit,
            defaultYUnit: defaultYUnit?.unit
        )
    }

    /// Detects the plan and applies the overrides given on the command line.
    func plan(for data: Data, sourceName: String) throws -> CSVImportPlan {
        var plan = try CSVImporter.plan(data: data, sourceName: sourceName, options: csvOptions)
        let count = plan.columns.count
        func checkColumn(_ number: Int) throws {
            guard (1...count).contains(number) else {
                throw CLIError("Column \(number) does not exist; \(sourceName) has \(count) column(s).")
            }
        }
        if let xColumn {
            try checkColumn(xColumn)
            for index in plan.columns.indices where plan.columns[index].role == .x {
                plan.columns[index].role = .y
            }
            plan.columns[xColumn - 1].role = .x
            // The detected unit came from another column; read this one's header
            // (or the default, or its values) unless --x-unit settles it below.
            if xUnit == nil { plan.reguessXUnit(defaultUnit: defaultXUnit?.unit) }
        }
        if !yColumns.isEmpty {
            for column in yColumns {
                try checkColumn(column)
                if plan.columns[column - 1].role == .x {
                    throw CLIError("Column \(column) is the x column and cannot also be selected with --y-column.")
                }
            }
            for index in plan.columns.indices where plan.columns[index].role != .x {
                plan.columns[index].role = yColumns.contains(index + 1) ? .y : .ignored
            }
        }
        if let xUnit {
            plan.xUnit = xUnit.unit
            plan.xUnitSource = .header
        }
        if let yUnit {
            for index in plan.columns.indices {
                plan.columns[index].yUnit = yUnit.unit
                plan.columns[index].yUnitSource = .header
            }
        }
        if skipMissing { plan.missingValues = .skipPoint }
        return plan
    }
}

enum DelimiterArgument: String, ExpressibleByArgument, CaseIterable {
    case comma, semicolon, tab, whitespace

    var value: CSVDelimiter {
        switch self {
        case .comma: .comma
        case .semicolon: .semicolon
        case .tab: .tab
        case .whitespace: .whitespace
        }
    }
}

enum DecimalArgument: String, ExpressibleByArgument, CaseIterable {
    case point, comma

    var value: DecimalSeparator { self == .point ? .point : .comma }
}

/// One input file read into spectra, with the record a project stores for it.
struct DecodedFile {
    var fileName: String
    var data: Data
    var importer: CLIImporter
    var items: [LoadedSpectrum]
    var sourceFile: SourceFile
    /// The path as given on the command line ("-" for standard input); set by
    /// `InputSet.load` for the manifest.
    var path: String? = nil
    /// The options given that bear on `importer` (``ImportOptions/requested(for:)``),
    /// for the manifest.
    var importOptions: [String: String] = [:]

    /// This file as a manifest input: its bytes, path, reader and the options and
    /// import notes it was read with.
    var manifestInput: ExportManifest.Input {
        ExportManifest.Input(
            fileName: fileName, data: data, path: path, format: sourceFile.format.rawValue,
            decoder: sourceFile.decoderVersion, importOptions: importOptions, metadata: sourceFile.metadata
        )
    }
}

extension ImportOptions {
    /// The options given on the command line that bear on `importer`, by option name
    /// without the dashes, for the manifest: `--input-format` always, `--all-blocks`
    /// for OPUS, and the CSV settings for delimited text. Options left at their
    /// defaults are not listed.
    func requested(for importer: CLIImporter) -> [String: String] {
        var options: [String: String] = [:]
        if let inputFormat { options["input-format"] = inputFormat.rawValue }
        switch importer {
        case .opus:
            if allBlocks { options["all-blocks"] = "true" }
        case .csv:
            if let delimiter { options["delimiter"] = delimiter.rawValue }
            if let decimal { options["decimal"] = decimal.rawValue }
            if let headerLine { options["header-line"] = String(headerLine) }
            if noHeader { options["no-header"] = "true" }
            if let xColumn { options["x-column"] = String(xColumn) }
            if !yColumns.isEmpty { options["y-column"] = yColumns.map(String.init).joined(separator: ",") }
            if let xUnit { options["x-unit"] = xUnit.rawValue }
            if let yUnit { options["y-unit"] = yUnit.rawValue }
            if let defaultXUnit { options["default-x-unit"] = defaultXUnit.rawValue }
            if let defaultYUnit { options["default-y-unit"] = defaultYUnit.rawValue }
            if skipMissing { options["skip-missing"] = "true" }
        default:
            break
        }
        return options
    }
}

extension ImportOptions {
    /// Reads one file's bytes with the chosen or detected reader.
    func decode(_ data: Data, fileName: String) throws -> DecodedFile {
        let importer = inputFormat ?? CLIImporter.detect(data)
        let baseName = (fileName as NSString).deletingPathExtension
        switch importer {
        case .sp:
            let file = try PerkinElmerSPReader.read(data, name: baseName.isEmpty ? nil : baseName)
            let source = SourceFile(
                fileName: fileName, format: .perkinElmerSP, decoderVersion: importer.decoderVersion,
                byteCount: data.count, metadata: file.metadata
            )
            let record = SourceRecord(file: fileName, format: source.format.rawValue, metadata: file.metadata)
            return DecodedFile(
                fileName: fileName, data: data, importer: importer,
                items: [LoadedSpectrum(spectrum: file.spectrum, source: record)], sourceFile: source
            )

        case .opus:
            let file = try BrukerOPUSReader.read(data, name: baseName)
            let spectra = allBlocks ? file.blocks.map(\.spectrum) : [file.primary.spectrum]
            return binary(fileName, data, importer, .brukerOPUS, spectra, file.metadata)

        case .omnic:
            let file = try ThermoOMNICReader.read(data, name: baseName)
            return binary(fileName, data, importer, .thermoOMNIC, file.spectra, file.metadata)

        case .spc:
            let file = try GalacticSPCReader.read(data, name: baseName)
            return binary(fileName, data, importer, .galacticSPC, file.spectra, file.metadata)

        case .jcamp:
            let file = try JCAMPDXReader.read(data, name: baseName.isEmpty ? nil : baseName)
            return binary(fileName, data, importer, .jcampDX, file.spectra, file.sourceMetadata)

        case .wdf:
            let file = try RenishawWDFReader.read(data, name: baseName)
            return binary(fileName, data, importer, .renishawWDF, file.spectra, file.metadata)

        case .spe:
            let file = try PrincetonSPEReader.read(data, name: baseName)
            return binary(fileName, data, importer, .princetonSPE, file.spectra, file.metadata)

        case .sif:
            let file = try AndorSIFReader.read(data, name: baseName)
            return binary(fileName, data, importer, .andorSIF, file.spectra, file.metadata)

        case .csv:
            let plan = try plan(for: data, sourceName: baseName.isEmpty ? "Spectrum" : baseName)
            let spectra = try CSVImporter.spectra(from: plan)
            // The same notes the app's import sheet stores, each y column's unit included.
            let metadata = plan.sourceMetadata
            let source = SourceFile(
                fileName: fileName, format: plan.delimiter == .tab ? .tsv : .csv,
                decoderVersion: importer.decoderVersion, byteCount: data.count, metadata: metadata
            )
            let record = SourceRecord(file: fileName, format: source.format.rawValue, metadata: metadata)
            return DecodedFile(
                fileName: fileName, data: data, importer: importer,
                items: spectra.map { LoadedSpectrum(spectrum: $0, source: record) }, sourceFile: source
            )

        case .json:
            let document = try SpectraDocument.decode(data)
            let items = try document.spectra.map { try $0.loaded() }
            let source = SourceFile(
                fileName: fileName, format: CLIImporter.spectraJSONFormat,
                decoderVersion: importer.decoderVersion, byteCount: data.count
            )
            return DecodedFile(fileName: fileName, data: data, importer: importer, items: items, sourceFile: source)
        }
    }

    /// A binary file's spectra, sharing one source record.
    private func binary(
        _ fileName: String, _ data: Data, _ importer: CLIImporter, _ format: SourceFormat,
        _ spectra: [Spectrum], _ metadata: [String: String]
    ) -> DecodedFile {
        let source = SourceFile(
            fileName: fileName, format: format, decoderVersion: importer.decoderVersion,
            byteCount: data.count, metadata: metadata
        )
        let record = SourceRecord(file: fileName, format: format.rawValue, metadata: metadata)
        return DecodedFile(
            fileName: fileName, data: data, importer: importer,
            items: spectra.map { LoadedSpectrum(spectrum: $0, source: record) }, sourceFile: source
        )
    }
}
