import Foundation

/// Why a CSV/TSV file could not be planned or turned into spectra.
///
/// Lines are 1-based, as a text editor numbers them. Columns are the 0-based
/// `CSVColumn.index`; `errorDescription` shows them 1-based for people.
public enum CSVImportError: Error, Equatable, Sendable {
    /// The bytes are not text in any encoding the importer tries.
    case unreadableText
    /// A quoted cell is not closed or has text after its closing quote.
    case malformedQuotes(detail: String)
    /// No row has at least two numbers.
    case noNumericData
    /// Numbers were found, but only one per row: there is no x and y pair.
    case tooFewColumns
    /// The requested header line is past the end of the file.
    case headerLineOutOfRange(line: Int)
    case noXColumn
    case multipleXColumns
    case noYColumns
    /// A cell that the import needs is empty, or "NaN", "NA" and similar.
    case missingValue(line: Int, column: Int)
    /// A cell that the import needs is not a number.
    case nonNumericValue(line: Int, column: Int, text: String)
    /// The same x value appears on two consecutive rows.
    case duplicateX(line: Int, value: Double)
    /// x changes direction here; x must run strictly up or strictly down.
    case unsortedX(line: Int)
    /// After skipping missing values, this y column has no points left.
    case emptySpectrum(column: Int)
    /// `Spectrum` rejected the arrays (should not happen after the checks above).
    case invalidSpectrum(column: Int, SpectrumError)
    /// The x header names a binding or kinetic energy (XPS, Auger), which no x unit
    /// represents, and no unit was chosen for it.
    case electronEnergyAxis(header: String)
}

extension CSVImportError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unreadableText:
            "The file is not readable as text."
        case .malformedQuotes(let detail):
            "A quoted cell is not closed correctly (\(detail))."
        case .noNumericData:
            "No rows with numbers were found."
        case .tooFewColumns:
            "Only one column of numbers was found. A spectrum needs an x column and at least one y column."
        case .headerLineOutOfRange(let line):
            "Line \(line) is past the end of the file."
        case .noXColumn:
            "Choose a column for the x axis."
        case .multipleXColumns:
            "Only one column can be the x axis."
        case .noYColumns:
            "Choose at least one y column to import."
        case .missingValue(let line, let column):
            "Line \(line), column \(column + 1) is empty."
        case .nonNumericValue(let line, let column, let text):
            "Line \(line), column \(column + 1) is not a number: \"\(text)\"."
        case .duplicateX(let line, let value):
            "Line \(line) repeats the x value \(value) from the line before."
        case .unsortedX(let line):
            "The x values change direction at line \(line). They must run steadily up or steadily down."
        case .emptySpectrum(let column):
            "Column \(column + 1) has no values left after skipping empty cells."
        case .invalidSpectrum(let column, let error):
            "Column \(column + 1) could not be made into a spectrum (\(error))."
        case .electronEnergyAxis(let header):
            "“\(header)” is an electron binding or kinetic energy, not a photon energy, so it is not read as eV. Choose the x unit to import it in (Pixel keeps the values without conversion)."
        }
    }
}
