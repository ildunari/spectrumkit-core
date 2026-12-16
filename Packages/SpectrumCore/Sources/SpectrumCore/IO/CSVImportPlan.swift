import Foundation

/// The character that separates cells in a row.
public enum CSVDelimiter: String, Sendable, Hashable, CaseIterable, Codable {
    case comma
    case semicolon
    case tab
    /// One or more spaces or tabs, as in whitespace-aligned text exports.
    /// Quotes are not interpreted in this mode.
    case whitespace

    /// The single separating character, or `nil` for runs of whitespace.
    var character: Character? {
        switch self {
        case .comma: ","
        case .semicolon: ";"
        case .tab: "\t"
        case .whitespace: nil
        }
    }

    public var label: String {
        switch self {
        case .comma: "Comma"
        case .semicolon: "Semicolon"
        case .tab: "Tab"
        case .whitespace: "Spaces"
        }
    }
}

/// How the file writes the decimal mark: `1.5` or `1,5`.
public enum DecimalSeparator: String, Sendable, Hashable, CaseIterable, Codable {
    case point
    case comma
}

/// Which row holds the column names.
public enum CSVHeaderChoice: Sendable, Hashable {
    /// Use the last text row directly above the first numeric row, if there is one.
    case automatic
    /// The file has no header row; every row before the numbers is skipped as metadata.
    case none
    /// The header is on this 1-based line. Data starts on the next line.
    case line(Int)
}

/// Settings that change how the text is split into cells. Leave a field `nil`
/// (or `.automatic`) to let the importer detect it. The mapping sheet re-runs
/// `CSVImporter.plan` with these when the user overrides a detected value.
public struct CSVImportOptions: Sendable, Hashable {
    public var delimiter: CSVDelimiter?
    public var decimalSeparator: DecimalSeparator?
    public var header: CSVHeaderChoice
    /// The x unit to use when the header names none (Settings > Import, or
    /// `--default-x-unit`). `nil` keeps the guess from the values. A unit the header
    /// names always wins.
    public var defaultXUnit: XUnit?
    /// The y unit to use when a column's header names none. `nil` keeps the guess
    /// from the values. A unit the header names always wins.
    public var defaultYUnit: YUnit?

    public init(
        delimiter: CSVDelimiter? = nil,
        decimalSeparator: DecimalSeparator? = nil,
        header: CSVHeaderChoice = .automatic,
        defaultXUnit: XUnit? = nil,
        defaultYUnit: YUnit? = nil
    ) {
        self.delimiter = delimiter
        self.decimalSeparator = decimalSeparator
        self.header = header
        self.defaultXUnit = defaultXUnit
        self.defaultYUnit = defaultYUnit
    }
}

/// What a column is used for when spectra are built.
public enum CSVColumnRole: String, Sendable, Hashable, CaseIterable, Codable {
    /// The shared x axis (wavenumber or wavelength).
    case x
    /// One spectrum's y values.
    case y
    /// Not imported.
    case ignored
}

/// Where a unit guess came from, so the mapping sheet can tell the user how
/// sure the importer is.
public enum UnitGuessSource: String, Sendable, Hashable, Codable {
    /// The column header names the unit, for example "Wavenumber (cm-1)" or "%T".
    case header
    /// Inferred from the numbers, for example x values above 2600 are taken as cm⁻¹.
    case valueRange
    /// Nothing to go on; the app's default unit.
    case fallback
    /// The header names no unit, so the user's own default was used (Settings >
    /// Import, or `--default-x-unit` / `--default-y-unit`).
    case userDefault
}

/// What to do when a cell the import needs is empty (or "NaN", "NA" and similar).
public enum MissingValuePolicy: String, Sendable, Hashable, CaseIterable, Codable {
    /// Stop with `CSVImportError.missingValue` naming the line and column.
    case reject
    /// Leave that point out. A missing x drops the row from every spectrum;
    /// a missing y drops the point from that one spectrum only.
    case skipPoint
}

/// How the table lays out its x columns.
public enum CSVTableLayout: String, Sendable, Hashable, Codable {
    /// One x column shared by every y column.
    case sharedX
    /// Each spectrum has its own x column directly before its y column, as
    /// SpectrumKit's combined export writes spectra on different x grids:
    /// `A [Wavenumber (cm-1)], A [Absorbance], B [Wavenumber (cm-1)], B [Absorbance]`.
    /// Shorter pairs are padded with empty cells at the bottom.
    case pairedXY
}

/// Whether x increases or decreases down the file.
public enum XOrder: String, Sendable, Hashable, Codable {
    case ascending
    case descending
}

/// One column of the table, as shown in the mapping sheet.
public struct CSVColumn: Sendable, Hashable, Identifiable {
    /// 0-based position in the row.
    public let index: Int
    /// Header text, if the file has a header row and this cell is not empty.
    public let header: String?
    /// True when most non-empty cells read as numbers.
    public let isNumeric: Bool
    /// The first few raw cells, for the sheet's preview.
    public let preview: [String]

    public var role: CSVColumnRole
    /// Spectrum name used when this column is a y column.
    public var name: String
    public var yUnit: YUnit
    public var yUnitSource: UnitGuessSource

    public var id: Int { index }
}

/// Everything the importer worked out about a CSV/TSV file, ready to show in the
/// mapping sheet. The user can change column roles, names, units and the
/// missing-value policy, then pass the plan to `CSVImporter.spectra(from:)`.
///
/// Changing the delimiter, decimal mark or header row means re-reading the text:
/// call `CSVImporter.plan` again with `CSVImportOptions`.
public struct CSVImportPlan: Sendable, Equatable {
    public let sourceName: String
    public let delimiter: CSVDelimiter
    public let decimalSeparator: DecimalSeparator
    /// 1-based line of the header row, or `nil` when the file has none.
    public let headerLine: Int?
    /// 1-based line of the first numeric row.
    public let firstDataLine: Int
    /// Non-blank lines above the header or data, often instrument metadata.
    public let preamble: [String]
    /// Non-blank lines after the last numeric row that hold no numbers at all.
    public let trailer: [String]

    public var columns: [CSVColumn]
    public var xUnit: XUnit
    public var xUnitSource: UnitGuessSource
    public var missingValues: MissingValuePolicy
    /// `.pairedXY` when the file was recognised as x/y column pairs. Then every
    /// y column reads x from the nearest x column to its left. The pairs use
    /// `xUnit` unless their headers name different units (see
    /// ``hasMixedXUnits``). With only one x column left, the plan behaves as `.sharedX`.
    public var layout: CSVTableLayout = .sharedX

    /// True when a paired table's x headers name different units, such as a
    /// wavenumber spectrum next to a wavelength one. Each spectrum then takes its
    /// own pair's unit and `xUnit` is not used.
    public var hasMixedXUnits: Bool { CSVPairedLayout.hasMixedXUnits(self) }

    /// The data rows as text, padded to the column count, with their 1-based lines.
    let rows: [[String]]
    let rowLines: [Int]

    /// Number of data rows, blank lines excluded.
    public var rowCount: Int { rows.count }

    /// The column currently used for x, if exactly one is.
    public var xColumn: CSVColumn? {
        let xs = columns.filter { $0.role == .x }
        return xs.count == 1 ? xs[0] : nil
    }

    public var yColumns: [CSVColumn] { columns.filter { $0.role == .y } }

    /// Direction of the x column, or `nil` when it is not strictly monotonic or
    /// has unreadable cells (building spectra then reports exactly where).
    public var xOrder: XOrder? {
        guard let x = xColumn else { return nil }
        let values = rows.compactMap { CSVNumberParser.number($0[x.index], decimal: decimalSeparator) }
        guard values.count >= 2, values.count == rows.count else { return values.count == 1 ? .ascending : nil }
        if zip(values, values.dropFirst()).allSatisfy({ $0 < $1 }) { return .ascending }
        if zip(values, values.dropFirst()).allSatisfy({ $0 > $1 }) { return .descending }
        return nil
    }

    /// Makes `index` the only x column. Previous x columns become y columns, and
    /// a paired layout falls back to one shared x column.
    public mutating func setXColumn(_ index: Int) {
        layout = .sharedX
        for i in columns.indices {
            if columns[i].index == index {
                columns[i].role = .x
            } else if columns[i].role == .x {
                columns[i].role = .y
            }
        }
    }

    /// Guesses the x unit again for the current x column, from its header, then
    /// `defaultUnit`, then its values. For a caller that changed the x column
    /// (`spectrumkit import --x-column`), since the first guess read another column.
    public mutating func reguessXUnit(defaultUnit: XUnit?) {
        guard let x = xColumn else { return }
        let values = rows.compactMap { $0.indices.contains(x.index) ? CSVNumberParser.number($0[x.index], decimal: decimalSeparator) : nil }
        let guess = CSVUnitGuesser.xUnit(header: x.header, values: values, defaultUnit: defaultUnit)
        xUnit = guess.unit
        xUnitSource = guess.source
    }

    /// True when the columns are x/y pairs (`CSVTableLayout.pairedXY`), so the
    /// sheet can offer the pairs again after the user picked one x column.
    public var canUsePairedLayout: Bool {
        CSVPairedLayout.matches(headers: columns.map(\.header), isNumeric: columns.map(\.isNumeric))
    }

    /// Reads the table as x/y pairs again: every even column becomes x, and an odd
    /// column that was x becomes y. Odd columns the user left out stay out.
    public mutating func usePairedLayout() {
        guard canUsePairedLayout else { return }
        layout = .pairedXY
        for i in columns.indices {
            if columns[i].index.isMultiple(of: 2) {
                columns[i].role = .x
            } else if columns[i].role == .x {
                columns[i].role = .y
            }
        }
    }
}
