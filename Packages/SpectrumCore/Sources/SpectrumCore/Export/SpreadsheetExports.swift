import Foundation

// XLSX forms of the table exports. Each table builder already writes CSV or TSV;
// an Excel workbook is made from its TSV run (`SpreadsheetWorkbook.Sheet(name:table:)`,
// which keeps the cell types the builder gave), so the columns, number formatting
// and row order are the same in every format.

/// The file formats a table export offers: comma- or tab-separated text, or an
/// Excel workbook.
public enum TableFileFormat: String, Sendable, Hashable, CaseIterable, Codable {
    case csv, tsv, xlsx

    public init(_ format: DelimitedFormat) {
        self = format == .csv ? .csv : .tsv
    }

    /// The text format, or nil for XLSX.
    public var delimited: DelimitedFormat? {
        switch self {
        case .csv: .csv
        case .tsv: .tsv
        case .xlsx: nil
        }
    }

    public var fileExtension: String { rawValue }

    public var title: String {
        switch self {
        case .csv: DelimitedFormat.csv.title
        case .tsv: DelimitedFormat.tsv.title
        case .xlsx: "Excel (XLSX)"
        }
    }

    /// One table's file. `table` writes the table in the delimited format it is
    /// given; for XLSX it is asked for TSV, which becomes the sheet `sheetName`.
    public func data(sheetName: String, _ table: (DelimitedFormat) -> String) throws -> Data {
        if let delimited { return Data(table(delimited).utf8) }
        return try SpreadsheetWorkbook(sheets: [SpreadsheetWorkbook.Sheet(name: sheetName, table: table)]).data()
    }

    /// Several tables in one file: one sheet each in a workbook, or for CSV and TSV
    /// one after another with a blank line between them.
    public func data(sheets: [(name: String, table: (DelimitedFormat) -> String)]) throws -> Data {
        if let delimited {
            return Data(sheets.map { $0.table(delimited) }.joined(separator: "\n").utf8)
        }
        return try SpreadsheetWorkbook(sheets: sheets.map { SpreadsheetWorkbook.Sheet(name: $0.name, table: $0.table) }).data()
    }
}

/// One exported file whose contents may be binary (an .xlsx workbook).
public struct ExportedBinaryFile: Sendable, Hashable {
    public var fileName: String
    public var data: Data

    public init(fileName: String, data: Data) {
        self.fileName = fileName
        self.data = data
    }

    public init(_ file: ExportedTextFile) {
        self.init(fileName: file.fileName, data: file.data)
    }
}

extension SpectrumTableExport {
    /// The spectra as one workbook: the combined table on one sheet, or with
    /// `sheetPerSpectrum` each spectrum's x and y on a sheet named for it.
    /// `options.format` is ignored; `layout` is replaced by `sheetPerSpectrum`.
    public static func workbook(for spectra: [Spectrum], options: Options, sheetPerSpectrum: Bool = false, sheetName: String = "Spectra") throws -> Data {
        guard !spectra.isEmpty else { throw SpreadsheetWorkbook.Error.noSheets }
        let sheets: [SpreadsheetWorkbook.Sheet]
        if sheetPerSpectrum {
            sheets = try spectra.map { try spreadsheetSheet([$0], options: options, name: $0.name) }
        } else {
            sheets = [try spreadsheetSheet(spectra, options: options, name: sheetName)]
        }
        return try SpreadsheetWorkbook(sheets: sheets).data()
    }

    /// XLSX files laid out as ``files(for:options:baseName:)`` lays out CSV: one
    /// workbook for `.combined`, one per spectrum for `.separateFiles`, with the same names.
    public static func xlsxFiles(for spectra: [Spectrum], options: Options, baseName: String = "Spectra") throws -> [ExportedBinaryFile] {
        guard !spectra.isEmpty else { return [] }
        if options.layout == .combined {
            let fileName = ExportFileName.sanitized(baseName, fallback: "Spectra") + ".xlsx"
            return [ExportedBinaryFile(fileName: fileName, data: try workbook(for: spectra, options: options))]
        }
        let names = ExportFileName.uniqued(spectra.map { ExportFileName.sanitized($0.name, fallback: "Spectrum") })
        return try zip(spectra, names).map { spectrum, name in
            try Task.checkCancellation()
            return ExportedBinaryFile(fileName: name + ".xlsx", data: try workbook(for: [spectrum], options: options, sheetPerSpectrum: true))
        }
    }
}
