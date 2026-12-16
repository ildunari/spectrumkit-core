import Foundation

// Writes tables as CSV or TSV text for spreadsheets and other analysis tools.
// Numbers are always written with a "." decimal mark and no grouping, whatever the
// user's locale, so a file exported in Germany opens the same way in Python or R.

/// Comma- or tab-separated text.
public enum DelimitedFormat: String, Sendable, Hashable, CaseIterable, Codable {
    case csv
    case tsv

    public var separator: Character { self == .csv ? "," : "\t" }
    public var fileExtension: String { rawValue }
    public var title: String { self == .csv ? "CSV" : "TSV" }
}

/// How numbers are printed in an exported table.
public enum ExportNumberStyle: Sendable, Hashable, Codable {
    /// The shortest text that reads back as the same `Double` (Swift's own
    /// description), so nothing is lost. May use exponent notation ("1e-05").
    case roundTrip
    /// A fixed number of decimal places.
    case decimals(Int)

    public func format(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        // Avoid printing "-0" for values that round to zero.
        switch self {
        case .roundTrip:
            return value == 0 ? "0" : "\(value)"
        case .decimals(let places):
            let text = String(format: "%.\(max(0, min(places, 17)))f", value)
            return Double(text) == 0 ? String(format: "%.\(max(0, min(places, 17)))f", 0.0) : text
        }
    }
}

/// One cell of an exported table, typed by what it holds so text can be made safe
/// for spreadsheets without touching numbers.
public enum ExportCell: Sendable, Hashable {
    /// A label, name or other free text. A leading `=`, `+`, `-`, `@`, tab or
    /// carriage return gets a `'` in front, so Excel, Numbers, LibreOffice and
    /// Google Sheets show the text instead of running it as a formula. A spectrum
    /// named "=1+1" (from a file name or a project) stays text, and CSV import
    /// takes the `'` off again (see ``formulaEscaped(_:)``).
    case text(String)
    /// A number already formatted for the file, or an empty cell. Written as is,
    /// so "-1.5" keeps its sign.
    case number(String)

    /// For untyped rows: a cell that reads as a finite number (or is empty) is a
    /// number, anything else is text. A string that parses as a number cannot be
    /// a formula, so this never lets a formula through.
    public init(inferring cell: String) {
        if cell.isEmpty || Double(cell).map(\.isFinite) == true {
            self = .number(cell)
        } else {
            self = .text(cell)
        }
    }

    /// The characters spreadsheets read as the start of a formula (OWASP CSV injection).
    /// "\r\n" is one `Character` in Swift, so it is listed too.
    static let formulaLeaders: Set<Character> = ["=", "+", "-", "@", "\t", "\r", "\r\n"]

    /// The cell's text before delimiter quoting.
    var contents: String {
        switch self {
        case .number(let text): text
        case .text(let text): Self.formulaEscaped(text)
        }
    }

    /// Text that starts like a formula, after any run of `'`, gets one more `'`
    /// in front: "=x" is written "'=x" and a genuine "'=x" is written "''=x".
    /// ``formulaUnescaped(_:)`` removes exactly that one `'`, so names survive
    /// an export and re-import unchanged. Other text, such as "'quoted", is kept.
    static func formulaEscaped(_ text: String) -> String {
        startsLikeFormula(text) ? "'" + text : text
    }

    /// Undoes ``formulaEscaped(_:)``.
    static func formulaUnescaped(_ text: String) -> String {
        text.first == "'" && startsLikeFormula(text) ? String(text.dropFirst()) : text
    }

    private static func startsLikeFormula(_ text: String) -> Bool {
        text.drop { $0 == "'" }.first.map(formulaLeaders.contains) == true
    }
}

/// Builds delimited text one row at a time, quoting cells only where needed.
public struct DelimitedTextWriter: Sendable {
    public let format: DelimitedFormat
    public private(set) var text = ""

    public init(format: DelimitedFormat) {
        self.format = format
    }

    /// Appends one row. Lines end with "\n"; spreadsheets on every platform accept it.
    public mutating func appendRow(_ cells: [ExportCell]) {
        text += cells.map { quoted($0.contents) }.joined(separator: String(format.separator))
        text += "\n"
        Self.capture?.append(cells)
    }

    /// While a table is built for an Excel sheet, every row any writer appends, with
    /// its cell types (``SpreadsheetWorkbook/Sheet/init(name:table:boldHeader:freezeHeader:)``).
    @TaskLocal static var capture: RowCapture?

    /// The typed rows appended while ``capture`` is set, in order.
    final class RowCapture: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [[ExportCell]] = []

        func append(_ row: [ExportCell]) {
            lock.lock()
            stored.append(row)
            lock.unlock()
        }

        var rows: [[ExportCell]] {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    /// Appends one untyped row; each cell is typed by ``ExportCell/init(inferring:)``,
    /// so formula-like text is neutralised and numbers are left alone.
    public mutating func appendRow(_ cells: [String]) {
        appendRow(cells.map(ExportCell.init(inferring:)))
    }

    /// A cell as it must appear in the file. CSV follows RFC 4180: a cell holding the
    /// separator, a quote or a line break is wrapped in quotes with inner quotes
    /// doubled. TSV has no quoting convention, so tabs and line breaks become spaces.
    /// Both check unicode scalars, because "\r\n" is a single `Character` in Swift.
    public func quoted(_ cell: String) -> String {
        switch format {
        case .csv:
            let needsQuotes = cell.unicodeScalars.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }
                || cell.first == " " || cell.last == " "
            guard needsQuotes else { return cell }
            return "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        case .tsv:
            var scalars = String.UnicodeScalarView()
            for scalar in cell.unicodeScalars {
                scalars.append(scalar == "\t" || scalar == "\n" || scalar == "\r" ? " " : scalar)
            }
            return String(scalars)
        }
    }

    public var data: Data { Data(text.utf8) }
}

/// File names for exported files.
public enum ExportFileName {
    /// A name safe on macOS, Windows and Linux: path separators and other reserved
    /// characters become "-", runs of whitespace collapse, and an empty result falls
    /// back to `fallback`. A name longer than ``maxLength`` characters is shortened
    /// before its extension, so "long name….csv" keeps ".csv".
    public static func sanitized(_ name: String, fallback: String = "Export") -> String {
        let reserved: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        var result = String(name.map { reserved.contains($0) || $0.isNewline ? "-" : $0 })
        result = result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // A leading dot would hide the file.
        while result.hasPrefix(".") { result.removeFirst() }
        result = shortened(result).trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? fallback : result
    }

    /// The longest file name ``sanitized(_:fallback:)`` returns, in characters.
    public static let maxLength = 120

    /// `name` cut to ``maxLength`` characters, cutting the part before a short
    /// extension (up to 10 characters after the last ".") so the extension stays.
    private static func shortened(_ name: String) -> String {
        guard name.count > maxLength else { return name }
        if let dot = name.lastIndex(of: "."), dot > name.startIndex {
            let ext = name[dot...]
            if ext.count > 1, ext.count <= 11, !ext.contains(" ") {
                let base = name[..<dot].prefix(maxLength - ext.count).trimmingCharacters(in: .whitespaces)
                return base + ext
            }
        }
        return String(name.prefix(maxLength))
    }

    /// A safe name to write an imported file back out under. The project stores the
    /// name the file had, which a crafted project can make a path ("../evil.csv"):
    /// only the part after the last "/" or "\" is kept, then ``sanitized(_:fallback:)``.
    /// A name with nothing left (empty, "." or "..") becomes `entryName` with the
    /// stored name's extension, if it has one.
    public static func original(_ storedName: String, entryName: String) -> String {
        let last = storedName.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let name = sanitized(last, fallback: "")
        if !name.isEmpty { return name }
        let base = sanitized(entryName, fallback: "Original")
        guard let dot = storedName.lastIndex(of: "."), storedName.index(after: dot) < storedName.endIndex else { return base }
        let ext = sanitized(String(storedName[storedName.index(after: dot)...]), fallback: "")
        return ext.isEmpty ? base : base + "." + ext
    }

    /// Distinct names for a list of files: the second "Sample" becomes "Sample 2".
    public static func uniqued(_ names: [String]) -> [String] {
        var seen: [String: Int] = [:]
        var used = Set<String>()
        return names.map { name in
            var candidate = name
            var count = seen[name.lowercased(), default: 1]
            while used.contains(candidate.lowercased()) {
                count += 1
                candidate = "\(name) \(count)"
            }
            seen[name.lowercased()] = count
            used.insert(candidate.lowercased())
            return candidate
        }
    }
}
