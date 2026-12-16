import Foundation
import SpectrumCore

/// A titled, semantically typed grid shared by text, CSV/TSV and XLSX output.
struct TextTable {
    var title: String?
    var header: [String]
    var rows: [[ExportCell]]

    init(title: String? = nil, header: [String], cells: [[ExportCell]]) {
        self.title = title
        self.header = header
        self.rows = cells
    }

    /// Homogeneous columns declare their meaning at the command's table builder.
    /// In particular a numeric-looking name or identifier is still text. Mixed
    /// columns use the per-cell initializer instead; no spelling is inferred.
    init(title: String? = nil, header: [String], numericColumns: Set<Int>, rows: [[String]]) {
        self.init(title: title, header: header, cells: rows.map { row in
            row.enumerated().map { column, value in
                numericColumns.contains(column) ? .number(value) : .text(value)
            }
        })
    }

    private static func text(_ cell: ExportCell) -> String {
        switch cell {
        case .text(let value), .number(let value): value
        }
    }

    /// Columns padded to their widest cell; numeric columns align right.
    func aligned() -> String {
        let values = rows.map { $0.map(Self.text) }
        let all = [header] + values
        let columnCount = all.map(\.count).max() ?? 0
        var widths = Array(repeating: 0, count: columnCount)
        for row in all {
            for (index, cell) in row.enumerated() { widths[index] = max(widths[index], cell.count) }
        }
        let numeric = (0..<columnCount).map { column in
            rows.allSatisfy { row in
                guard column < row.count else { return true }
                if case .number = row[column] { return true }
                return false
            } && !rows.isEmpty
        }
        func line(_ row: [String]) -> String {
            (0..<columnCount).map { column in
                let cell = column < row.count ? row[column] : ""
                let padding = String(repeating: " ", count: widths[column] - cell.count)
                return numeric[column] ? padding + cell : cell + padding
            }
            .joined(separator: "  ")
            .replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        }
        var out = ""
        if let title { out += title + "\n" }
        out += line(header) + "\n"
        out += widths.map { String(repeating: "-", count: $0) }.joined(separator: "  ") + "\n"
        for row in values { out += line(row) + "\n" }
        if rows.isEmpty { out += "(none)\n" }
        return out
    }

    /// The table as a workbook sheet named by its title, or "Sheet N".
    func sheet(number: Int) -> SpreadsheetWorkbook.Sheet {
        SpreadsheetWorkbook.Sheet(name: title ?? "Sheet \(number)", rows: [header.map(ExportCell.text)] + rows)
    }

    func delimited(_ format: DelimitedFormat) -> String {
        var writer = DelimitedTextWriter(format: format)
        writer.appendRow(header.map(ExportCell.text))
        for row in rows { writer.appendRow(row) }
        return writer.text
    }
}

enum JSONOutput {
    static func encoder(pretty: Bool) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// The value as JSON, followed by a newline so shells print it cleanly.
    static func encode<Value: Encodable>(_ value: Value, pretty: Bool) throws -> Data {
        var data = try encoder(pretty: pretty).encode(value)
        data.append(0x0A)
        return data
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
