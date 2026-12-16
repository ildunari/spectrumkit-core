import Foundation

// Excel workbooks (.xlsx) for the data exports. An .xlsx file is a ZIP of XML parts
// (ECMA-376 Part 1, SpreadsheetML; Part 2, Open Packaging Conventions). This writes
// the smallest set Excel, Numbers, LibreOffice and openpyxl open: the content types,
// the package and workbook relationships, the workbook, a style sheet with a bold
// font for the header row, and one worksheet per sheet. Text is written as inline
// strings, so no shared-string table is needed, and numbers as numeric cells.
// Written from the ECMA-376 schema; no spreadsheet library's code was used.

/// One or more sheets written as an Excel workbook.
public struct SpreadsheetWorkbook: Sendable, Hashable {
    public static let fileExtension = "xlsx"
    /// The registered media type of an .xlsx file.
    public static let mediaType = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    /// Excel's limits (Excel specifications and limits): 1 048 576 rows, 16 384 columns
    /// (XFD) and 32 767 characters in a cell.
    public static let maxRows = 1_048_576
    public static let maxColumns = 16_384
    public static let maxCellCharacters = 32_767

    public struct Sheet: Sendable, Hashable {
        /// The tab's name; made valid and unique when the workbook is written
        /// (``SpreadsheetSheetName``).
        public var name: String
        public var rows: [[ExportCell]]
        /// Bold first row.
        public var boldHeader: Bool
        /// Keep the first row in view while scrolling.
        public var freezeHeader: Bool

        public init(name: String, rows: [[ExportCell]], boldHeader: Bool = true, freezeHeader: Bool = true) {
            self.name = name
            self.rows = rows
            self.boldHeader = boldHeader
            self.freezeHeader = freezeHeader
        }

        /// A sheet from the text a table export wrote as TSV. A cell written the way
        /// SpectrumKit writes numbers (``isWrittenNumber(_:)``) becomes a number;
        /// anything else is text, so an identifier such as "001" or "1e3" stays as
        /// written, with the `'` the
        /// TSV writer put before formula-like text taken off again: a spreadsheet
        /// never runs an inline string as a formula. This is how every CSV/TSV table
        /// export gets an XLSX form without a second table builder.
        public init(name: String, tsv: String, boldHeader: Bool = true, freezeHeader: Bool = true) {
            var lines = tsv.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.last?.isEmpty == true { lines.removeLast() }
            let rows = lines.map { line in
                line.split(separator: "\t", omittingEmptySubsequences: false).map { field -> ExportCell in
                    let cell = String(field)
                    if cell.isEmpty || Self.isWrittenNumber(cell) { return .number(cell) }
                    return .text(ExportCell.formulaUnescaped(cell))
                }
            }
            self.init(name: name, rows: rows, boldHeader: boldHeader, freezeHeader: freezeHeader)
        }

        /// A sheet from a table builder, asked for TSV. The cell types the builder gave
        /// its writers are kept, so a text cell such as a sample named "123" stays
        /// text; a cell typed as a number only by inference (an untyped row) is a
        /// number only in SpectrumKit's own spelling (``isWrittenNumber(_:)``). When the
        /// rows written do not line up with the TSV (text added outside a writer), the
        /// sheet is read from the TSV as ``init(name:tsv:boldHeader:freezeHeader:)`` does.
        public init(name: String, table: (DelimitedFormat) -> String, boldHeader: Bool = true, freezeHeader: Bool = true) {
            let capture = DelimitedTextWriter.RowCapture()
            let tsv = DelimitedTextWriter.$capture.withValue(capture) { table(.tsv) }
            let typed = capture.rows
            // Compare only shape first. The fallback cell matrix used to be built
            // even when every typed row was present, doubling table storage.
            var lines = tsv.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.last?.isEmpty == true { lines.removeLast() }
            guard typed.count == lines.count,
                  zip(typed, lines).allSatisfy({ row, line in
                      row.count == line.reduce(1) { columns, character in character == "\t" ? columns + 1 : columns }
                  }) else {
                self = Sheet(name: name, tsv: tsv, boldHeader: boldHeader, freezeHeader: freezeHeader)
                return
            }
            let rows = typed.map { row in
                row.map { cell -> ExportCell in
                    if case .number(let text) = cell, !text.isEmpty, !Self.isWrittenNumber(text) { return .text(text) }
                    return cell
                }
            }
            self.init(name: name, rows: rows, boldHeader: boldHeader, freezeHeader: freezeHeader)
        }

        /// Whether `cell` has the form every number SpectrumKit writes takes
        /// (`ExportNumberStyle`, `%f`, `%e` and Swift's own description):
        /// `-?(0|[1-9][0-9]*)(\.[0-9]+)?(e[+-][0-9]+)?`. Text that `Double` would
        /// also read, such as "001", "+5", ".5", "1e3" or "0x10", is not in that
        /// form, so a sample identifier like that is kept as text.
        public static func isWrittenNumber(_ cell: String) -> Bool {
            var bytes = Array(cell.utf8)[...]
            func digits() -> Int {
                let count = bytes.prefix { $0 >= 0x30 && $0 <= 0x39 }.count
                bytes = bytes.dropFirst(count)
                return count
            }
            if bytes.first == UInt8(ascii: "-") { bytes = bytes.dropFirst() }
            let leadsWithZero = bytes.first == UInt8(ascii: "0")
            let whole = digits()
            guard whole > 0, !(leadsWithZero && whole > 1) else { return false }
            if bytes.first == UInt8(ascii: ".") {
                bytes = bytes.dropFirst()
                guard digits() > 0 else { return false }
            }
            if bytes.first == UInt8(ascii: "e") {
                bytes = bytes.dropFirst()
                guard bytes.first == UInt8(ascii: "+") || bytes.first == UInt8(ascii: "-") else { return false }
                bytes = bytes.dropFirst()
                guard digits() > 0 else { return false }
            }
            return bytes.isEmpty && Double(cell).map(\.isFinite) == true
        }
    }

    public enum Error: Swift.Error, Equatable, LocalizedError {
        case noSheets
        case tooManyRows(sheet: String, rows: Int)
        case tooManyColumns(sheet: String, columns: Int)
        /// A text cell longer than an Excel cell holds; `cell` is its reference ("B12").
        case cellTooLong(sheet: String, cell: String, characters: Int)

        public var errorDescription: String? {
            switch self {
            case .noSheets: "There is nothing to put in the workbook."
            case let .tooManyRows(sheet, rows): "\(sheet) has \(rows) rows; an Excel sheet holds at most \(SpreadsheetWorkbook.maxRows). Export it as CSV instead."
            case let .tooManyColumns(sheet, columns): "\(sheet) has \(columns) columns; an Excel sheet holds at most \(SpreadsheetWorkbook.maxColumns). Export it as CSV instead."
            case let .cellTooLong(sheet, cell, characters): "Cell \(cell) of the sheet \(sheet) holds \(characters) characters; an Excel cell holds at most \(SpreadsheetWorkbook.maxCellCharacters). Export it as CSV instead."
            }
        }
    }

    public var sheets: [Sheet]

    public init(sheets: [Sheet]) {
        self.sheets = sheets
    }

    /// The workbook as .xlsx bytes. The same sheets always give the same bytes.
    /// Run inside a task that is cancelled, it stops between sheets (and every few
    /// thousand rows while checking cells) with `CancellationError`.
    public func data() throws -> Data {
        guard !sheets.isEmpty else { throw Error.noSheets }
        let names = SpreadsheetSheetName.uniqued(sheets.map { SpreadsheetSheetName.sanitized($0.name) })
        for (sheet, name) in zip(sheets, names) {
            if sheet.rows.count > Self.maxRows { throw Error.tooManyRows(sheet: name, rows: sheet.rows.count) }
            let columns = sheet.rows.map(\.count).max() ?? 0
            if columns > Self.maxColumns { throw Error.tooManyColumns(sheet: name, columns: columns) }
            try Self.checkCellLengths(sheet, name: name)
        }
        let headers = [
            ZipArchive.Entry(path: "[Content_Types].xml", data: Data(contentTypes(sheetCount: sheets.count).utf8)),
            ZipArchive.Entry(path: "_rels/.rels", data: Data(Self.packageRelationships.utf8)),
            ZipArchive.Entry(path: "xl/workbook.xml", data: Data(workbook(names: names).utf8)),
            ZipArchive.Entry(path: "xl/_rels/workbook.xml.rels", data: Data(workbookRelationships(sheetCount: sheets.count).utf8)),
            ZipArchive.Entry(path: "xl/styles.xml", data: Data(Self.styles.utf8)),
        ]
        var zip = ZipArchive.Writer()
        for header in headers { try zip.append(header) }
        for (index, sheet) in sheets.enumerated() {
            try Task.checkCancellation()
            try zip.append(ZipArchive.Entry(path: "xl/worksheets/sheet\(index + 1).xml", data: Self.worksheetData(sheet)))
        }
        return try zip.finish()
    }

    // MARK: Parts

    static let declaration = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    static let mainNamespace = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let relationshipNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    func contentTypes(sheetCount: Int) -> String {
        var xml = Self.declaration
        xml += "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
        xml += "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
        xml += "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
        xml += "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
        xml += "<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
        for index in 1...sheetCount {
            xml += "<Override PartName=\"/xl/worksheets/sheet\(index).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }
        return xml + "</Types>"
    }

    static let packageRelationships = declaration
        + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        + "<Relationship Id=\"rId1\" Type=\"\(relationshipNamespace)/officeDocument\" Target=\"xl/workbook.xml\"/>"
        + "</Relationships>"

    func workbook(names: [String]) -> String {
        var xml = Self.declaration
        xml += "<workbook xmlns=\"\(Self.mainNamespace)\" xmlns:r=\"\(Self.relationshipNamespace)\"><sheets>"
        for (index, name) in names.enumerated() {
            xml += "<sheet name=\"\(Self.escaped(name))\" sheetId=\"\(index + 1)\" r:id=\"rId\(index + 1)\"/>"
        }
        return xml + "</sheets></workbook>"
    }

    func workbookRelationships(sheetCount: Int) -> String {
        var xml = Self.declaration
        xml += "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for index in 1...sheetCount {
            xml += "<Relationship Id=\"rId\(index)\" Type=\"\(Self.relationshipNamespace)/worksheet\" Target=\"worksheets/sheet\(index).xml\"/>"
        }
        xml += "<Relationship Id=\"rId\(sheetCount + 1)\" Type=\"\(Self.relationshipNamespace)/styles\" Target=\"styles.xml\"/>"
        return xml + "</Relationships>"
    }

    /// Style 0 is the default cell, style 1 the bold header. Excel requires the
    /// fills to start with "none" and "gray125".
    static let styles = declaration
        + "<styleSheet xmlns=\"\(mainNamespace)\">"
        + "<fonts count=\"2\"><font><sz val=\"11\"/><name val=\"Calibri\"/><family val=\"2\"/></font>"
        + "<font><b/><sz val=\"11\"/><name val=\"Calibri\"/><family val=\"2\"/></font></fonts>"
        + "<fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills>"
        + "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"
        + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
        + "<cellXfs count=\"2\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/>"
        + "<xf numFmtId=\"0\" fontId=\"1\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyFont=\"1\"/></cellXfs>"
        + "<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles>"
        + "</styleSheet>"

    /// One sheet's worksheet part (`xl/worksheets/sheetN.xml`).
    public static func worksheet(_ sheet: Sheet) -> String {
        var xml = ""
        emitWorksheet(sheet) { xml += $0 }
        return xml
    }

    private static func worksheetData(_ sheet: Sheet) throws -> Data {
        var data = Data()
        var fragments = 0
        try emitWorksheet(sheet) { fragment in
            if fragments % 1024 == 0 { try Task.checkCancellation() }
            data.append(contentsOf: fragment.utf8)
            fragments += 1
        }
        return data
    }

    private static func emitWorksheet(_ sheet: Sheet, write: (String) throws -> Void) rethrows {
        try write(declaration)
        try write("<worksheet xmlns=\"\(mainNamespace)\" xmlns:r=\"\(relationshipNamespace)\">")
        if sheet.freezeHeader, sheet.rows.count > 1 {
            try write("<sheetViews><sheetView workbookViewId=\"0\">")
            try write("<pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/>")
            try write("<selection pane=\"bottomLeft\" activeCell=\"A2\" sqref=\"A2\"/>")
            try write("</sheetView></sheetViews>")
        }
        try write("<sheetData>")
        for (rowIndex, row) in sheet.rows.enumerated() {
            let rowNumber = rowIndex + 1
            let style = sheet.boldHeader && rowIndex == 0 ? " s=\"1\"" : ""
            try write("<row r=\"\(rowNumber)\">")
            for (columnIndex, cell) in row.enumerated() {
                let reference = columnName(columnIndex) + String(rowNumber)
                switch cell {
                case .number(let text):
                    if text.isEmpty { continue }
                    if let value = Double(text), value.isFinite {
                        // Swift's description reads back as the same Double and is a valid
                        // xsd:double ("1e-05"); hex or "+" forms that Double() accepts are not.
                        try write("<c r=\"\(reference)\"\(style)><v>\(value == 0 ? "0" : "\(value)")</v></c>")
                    } else {
                        try write(inlineString(text, reference: reference, style: style))
                    }
                case .text(let text):
                    try write(inlineString(text, reference: reference, style: style))
                }
            }
            try write("</row>")
        }
        try write("</sheetData></worksheet>")
    }

    static func inlineString(_ text: String, reference: String, style: String) -> String {
        // An empty inline string would still be a cell; leave the cell out instead.
        guard !text.isEmpty else { return "" }
        return "<c r=\"\(reference)\"\(style) t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escaped(text))</t></is></c>"
    }

    /// Refuses a cell written as text that is longer than Excel holds (``data()``
    /// throws ``Error/cellTooLong(sheet:cell:characters:)``) rather than cutting it
    /// short without a word. Excel counts UTF-16 code units, so an emoji counts as
    /// two. `name` is the sheet's name as the workbook writes it.
    static func checkCellLengths(_ sheet: Sheet, name: String, rowOffset: Int = 0) throws {
        for (rowIndex, row) in sheet.rows.enumerated() {
            if rowIndex % 4096 == 0 { try Task.checkCancellation() }
            for (columnIndex, cell) in row.enumerated() {
                let text: String
                switch cell {
                case .text(let value): text = value
                // A number cell that is not a finite number is written as text.
                case .number(let value): text = Double(value).map(\.isFinite) == true ? "" : value
                }
                let characters = text.utf16.count
                if characters > maxCellCharacters {
                    throw Error.cellTooLong(sheet: name, cell: columnName(columnIndex) + String(rowOffset + rowIndex + 1), characters: characters)
                }
            }
        }
    }

    /// "A", "B", … "Z", "AA", … for a zero-based column index.
    static func columnName(_ index: Int) -> String {
        var index = index + 1
        var name = ""
        while index > 0 {
            let remainder = (index - 1) % 26
            name = String(UnicodeScalar(UInt8(65 + remainder))) + name
            index = (index - 1) / 26
        }
        return name
    }

    /// Text safe inside an XML element or attribute. XML 1.0 cannot hold most control
    /// characters at all, even escaped, so they are dropped; tab and line breaks stay.
    static func escaped(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n", "\r": out.unicodeScalars.append(scalar)
            default:
                let value = scalar.value
                if value < 0x20 || value == 0xFFFE || value == 0xFFFF { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

/// Sheet (tab) names as Excel accepts them: 1 to 31 characters, none of
/// `[ ] : * ? / \`, not starting or ending with `'`, not "History" (reserved by
/// Excel), and unique ignoring case.
public enum SpreadsheetSheetName {
    public static let maxLength = 31
    static let forbidden: Set<Character> = ["[", "]", ":", "*", "?", "/", "\\"]

    public static func sanitized(_ name: String, fallback: String = "Sheet") -> String {
        var result = String(name.map { forbidden.contains($0) || $0.isNewline ? "-" : $0 })
        result = String(String.UnicodeScalarView(result.unicodeScalars.filter { $0.value >= 0x20 }))
        result = result.trimmingCharacters(in: .whitespaces)
        while result.hasPrefix("'") { result.removeFirst() }
        result = String(result.prefix(maxLength))
        // Shortening can leave "x' " at the end, so trim and drop apostrophes
        // until neither is left.
        result = result.trimmingCharacters(in: .whitespaces)
        while result.hasSuffix("'") {
            result.removeLast()
            result = result.trimmingCharacters(in: .whitespaces)
        }
        if result.isEmpty { return fallback }
        if result.lowercased() == "history" { return result + " 1" }
        return result
    }

    /// Distinct names: a repeated "Sample" becomes "Sample (2)", shortened so the
    /// suffix still fits in 31 characters. The last number each name reached is
    /// kept, so many repeats of one name do not each count up from 2 again; every
    /// lower number is still in use, so the names are the same.
    public static func uniqued(_ names: [String]) -> [String] {
        var used = Set<String>()
        var next: [String: Int] = [:]
        return names.map { name in
            let key = name.lowercased()
            var number = next[key, default: 1]
            while true {
                let suffix = " (\(number))"
                let candidate = number == 1 ? name : String(name.prefix(maxLength - suffix.count)) + suffix
                if used.insert(candidate.lowercased()).inserted {
                    next[key] = number
                    return candidate
                }
                number += 1
            }
        }
    }
}
