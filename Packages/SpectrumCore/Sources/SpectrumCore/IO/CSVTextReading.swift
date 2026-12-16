import Foundation
import SwiftCSV

/// Reads one cell as a number. Only plain decimal and scientific notation are
/// accepted: "1.5", "-2", "1.2E-03", and "1,5" when the decimal mark is a comma.
/// Hex ("0x10"), "inf", thousands separators and units in the cell are rejected,
/// which `Double(_:)` alone would not do for hex and infinity.
enum CSVNumberParser {
    /// Cells that mean "no value here" rather than "not a number".
    static func isMissing(_ cell: String) -> Bool {
        switch cell.lowercased() {
        case "", "nan", "na", "n/a", "null", "none", "--": true
        default: false
        }
    }

    static func number(_ cell: String, decimal: DecimalSeparator) -> Double? {
        guard !cell.isEmpty else { return nil }
        var text = cell
        switch decimal {
        case .point:
            if text.contains(",") { return nil }
        case .comma:
            if text.contains(".") { return nil }
            text = text.replacingOccurrences(of: ",", with: ".")
        }
        guard text.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              let value = Double(text), value.isFinite
        else { return nil }
        return value
    }

    private static let allowed = CharacterSet(charactersIn: "0123456789+-.eE")
}

/// Turns file bytes and text into rows of trimmed cells.
enum CSVTextReader {
    /// Strips a leading Unicode byte-order mark (U+FEFF) when present so both Linux
    /// and direct string-API imports parse headers and first-row numbers cleanly.
    static func strippingBOM(_ text: String) -> String {
        guard text.unicodeScalars.first == "\u{FEFF}" else { return text }
        return String(text.unicodeScalars.dropFirst())
    }

    /// Decodes file bytes. UTF-8 and UTF-16 (with a byte-order mark) first, then
    /// Windows-1252 and Latin-1, which older instrument software on Windows writes
    /// (for example "µm" or "cm¹" in headers).
    static func decode(_ data: Data) throws(CSVImportError) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            if let text = String(data: data, encoding: .utf16) { return strippingBOM(text) }
        }
        for encoding in [String.Encoding.utf8, .windowsCP1252, .isoLatin1] {
            guard var text = String(data: data, encoding: encoding) else { continue }
            text = strippingBOM(text)
            // On macOS 27 the Windows-1252 and Latin-1 decodes return a bridged
            // NSString; one native copy keeps the parsing that follows fast.
            text.makeContiguousUTF8()
            return text
        }
        throw .unreadableText
    }

    /// Splits text into records. Each record is one row of trimmed cells. Blank
    /// lines become empty records so record `i` is line `i + 1` (except when a
    /// quoted cell spans lines, which spectral exports do not do).
    static func records(_ text: String, delimiter: CSVDelimiter) throws(CSVImportError) -> [[String]] {
        let records: [[String]]
        if let character = delimiter.character {
            do {
                let csv = try EnumeratedCSV(string: text, delimiter: .character(character), loadColumns: false)
                // SwiftCSV parses the first row as `header` and the rest as `rows`.
                records = csv.text.isEmpty ? [] : [csv.header] + csv.rows
            } catch let error as CSVParseError {
                switch error {
                case .generic(let message), .quotation(let message):
                    throw .malformedQuotes(detail: message)
                }
            } catch {
                throw .malformedQuotes(detail: String(describing: error))
            }
        } else {
            records = text
                .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map { line in line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) }
        }
        return records.map { row in
            let cells = row.map { $0.trimmingCharacters(in: .whitespaces) }
            return cells.allSatisfy(\.isEmpty) ? [] : cells
        }
    }
}

/// Picks the delimiter and decimal mark by trying each combination on the start
/// of the file and keeping the one that reads the most rows as numbers.
enum CSVFormatDetector {
    /// Enough lines to get past long instrument preambles.
    static let sampleLineCount = 400

    struct Detected: Equatable {
        var delimiter: CSVDelimiter
        var decimal: DecimalSeparator
    }

    static func detect(
        _ text: String,
        delimiter fixedDelimiter: CSVDelimiter?,
        decimal fixedDecimal: DecimalSeparator?
    ) throws(CSVImportError) -> Detected {
        let sample = text
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .prefix(sampleLineCount)
            .joined(separator: "\n")

        // Tie-break order: tab and semicolon are rarely used unless meant, comma
        // is the default, whitespace is the last resort. Point before comma.
        let delimiters = fixedDelimiter.map { [$0] } ?? [.tab, .semicolon, .comma, .whitespace]
        var best: (score: Int, columns: Int, detected: Detected)?
        var sawSingleNumbers = false
        var quoteError: CSVImportError?

        for delimiter in delimiters {
            let records: [[String]]
            do {
                records = try CSVTextReader.records(sample, delimiter: delimiter)
            } catch {
                quoteError = quoteError ?? error
                continue
            }
            // A comma cannot be both the delimiter and the decimal mark.
            let decimals = fixedDecimal.map { [$0] } ?? (delimiter == .comma ? [.point] : [.point, .comma])
            for decimal in decimals {
                var score = 0
                var columns = 0
                for record in records {
                    let numeric = numericCellCount(record, decimal: decimal)
                    if numeric == 1 && record.count == 1 { sawSingleNumbers = true }
                    if numeric >= 2 && isNumericRow(record, decimal: decimal) {
                        score += 1
                        columns = max(columns, record.count)
                    }
                }
                guard score > 0 else { continue }
                if best == nil || score > best!.score || (score == best!.score && columns > best!.columns) {
                    best = (score, columns, Detected(delimiter: delimiter, decimal: decimal))
                }
            }
        }

        guard let best else {
            // When nothing reads, a broken quote is the most useful thing to report.
            throw quoteError ?? (sawSingleNumbers ? .tooFewColumns : .noNumericData)
        }
        return best.detected
    }

    static func numericCellCount(_ record: [String], decimal: DecimalSeparator) -> Int {
        record.reduce(0) { $0 + (CSVNumberParser.number($1, decimal: decimal) == nil ? 0 : 1) }
    }

    /// A data row: at least two numbers and every other cell empty or a
    /// missing-value marker.
    static func isNumericRow(_ record: [String], decimal: DecimalSeparator) -> Bool {
        var numbers = 0
        for cell in record {
            if CSVNumberParser.number(cell, decimal: decimal) != nil {
                numbers += 1
            } else if !CSVNumberParser.isMissing(cell) {
                return false
            }
        }
        return numbers >= 2
    }
}
