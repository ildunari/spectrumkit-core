import Foundation

/// Reads spectra from text pasted from a spreadsheet (Edit > Paste): two or more
/// columns, x first and one spectrum per further column, with an optional header
/// row naming them. Tabs, commas, semicolons or spaces separate the cells, and a
/// decimal comma is read as the CSV importer reads it, because this is the CSV
/// importer: the text is planned by ``CSVImporter`` like a file, so the header,
/// unit and x-column detection are the same as for File > Import.
///
/// Spreadsheet ranges are often ragged, so a missing cell drops that point rather
/// than failing the paste (``MissingValuePolicy/skipPoint``).
public enum PastedTable {
    /// Names a pasted spectrum when its column has no header.
    public static let defaultName = "Pasted"

    /// The import plan for `text`, ready for ``CSVImporter/spectra(from:)`` or the
    /// mapping sheet.
    ///
    /// - Parameter options: reading choices and the default units, as for a file.
    public static func plan(
        text: String, sourceName: String = defaultName, options: CSVImportOptions = CSVImportOptions()
    ) throws(PastedTableError) -> CSVImportPlan {
        guard text.contains(where: { !$0.isWhitespace }) else { throw .empty }
        var plan: CSVImportPlan
        do {
            plan = try CSVImporter.plan(text: text, sourceName: sourceName, options: options)
        } catch {
            switch error {
            case .noNumericData: throw .notNumeric
            case .tooFewColumns: throw .singleColumn
            default: throw .table(error)
            }
        }
        plan.missingValues = .skipPoint
        // A file's only y column is named after the file. Pasted text has no file
        // name, so a header that names the spectrum, not just its unit, is used.
        let yColumns = plan.yColumns
        if yColumns.count == 1, let header = yColumns[0].header,
           let index = plan.columns.firstIndex(where: { $0.index == yColumns[0].index }) {
            if let name = CSVPairedLayout.exportedName(header) {
                plan.columns[index].name = name
            } else if !namesOnlyAUnit(header) {
                plan.columns[index].name = header
            }
        }
        return plan
    }

    /// Words a y header uses for its quantity or unit. "Absorbance (a.u.)" or "%T"
    /// is only a unit; "Sample A Absorbance" also names the spectrum.
    private static let unitWords: Set<String> = [
        "abs", "absorbance", "absorption", "transmittance", "transmission",
        "intensity", "counts", "reflectance", "signal", "arb", "arbitrary", "unit",
        "units", "au", "kubelka", "munk", "percent", "y",
    ]

    /// Whether `header` names nothing but a quantity or unit, ignoring anything in
    /// brackets.
    static func namesOnlyAUnit(_ header: String) -> Bool {
        var outside = ""
        var depth = 0
        for character in header {
            if "([{".contains(character) { depth += 1 } else if ")]}".contains(character) { depth = max(0, depth - 1) } else if depth == 0 { outside.append(character) }
        }
        // Dots join abbreviations: "a.u." is the word "au", not "a" and "u". Digits
        // stay in their word, so a sample called "A1" is not the symbol "A".
        let words = outside.lowercased().filter { $0 != "." }.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        // "A" and "T" are the symbols for absorbance and transmittance only on their
        // own; in "A Absorbance" the "A" names the sample.
        if words == ["a"] || words == ["t"] { return true }
        return words.allSatisfy(unitWords.contains)
    }

    /// The spectra in `text`, one per y column.
    public static func spectra(text: String, sourceName: String = defaultName) throws(PastedTableError) -> [Spectrum] {
        let plan = try plan(text: text, sourceName: sourceName)
        do {
            return try CSVImporter.spectra(from: plan)
        } catch {
            throw .table(error)
        }
    }
}

/// Why pasted text is not a table of spectra.
public enum PastedTableError: Error, Equatable, Sendable {
    /// The clipboard holds no text, or only whitespace.
    case empty
    /// No row holds two or more numbers: prose, a name, a single word.
    case notNumeric
    /// Only one column of numbers: there is no x and y pair.
    case singleColumn
    /// The table was read but could not be made into spectra.
    case table(CSVImportError)
}

extension PastedTableError: LocalizedError {
    public var errorDescription: String? {
        let howTo = "Copy two or more columns from a spreadsheet: x in the first, one spectrum in each column after it."
        switch self {
        case .empty: return "The clipboard holds no text to paste. " + howTo
        case .notNumeric: return "The clipboard text is not a table of numbers. " + howTo
        case .singleColumn: return "The clipboard holds only one column of numbers. " + howTo
        case .table(let error): return error.errorDescription
        }
    }
}
