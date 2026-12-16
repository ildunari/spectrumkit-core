import Foundation

// Extract Data to Table: one row per spectrum with chosen numbers measured over an
// x range (Spectragryph's Analyze > Extract Data to Table). Every number comes from
// the analyses the rest of the app uses: points inside the range for the plain
// statistics, `integrate` for the areas and centroid, `findPeaks` for the strongest
// peak, `SpectrumReadout` for y at an x.

/// One value the extract table can hold, in the order the table lists them.
public enum ExtractColumn: String, CaseIterable, Codable, Sendable, Identifiable {
    case legendText, name, file, date
    case xUnit, yUnit, rangeLow, rangeHigh, points
    case firstY, lastY
    case minimumY, minimumX, maximumY, maximumX
    case mean, standardDeviation
    case areaZero, areaLinear, centroid
    case peakPosition, peakHeight, peakFWHM
    case yAtX

    public var id: String { rawValue }

    /// The column heading, also the name `spectrumkit extract --columns` lists.
    public var title: String {
        switch self {
        case .legendText: "Legend text"
        case .name: "Name"
        case .file: "File"
        case .date: "Date"
        case .xUnit: "X unit"
        case .yUnit: "Y unit"
        case .rangeLow: "Range low"
        case .rangeHigh: "Range high"
        case .points: "Points"
        case .firstY: "First y"
        case .lastY: "Last y"
        case .minimumY: "Min y"
        case .minimumX: "x at min"
        case .maximumY: "Max y"
        case .maximumX: "x at max"
        case .mean: "Mean y"
        case .standardDeviation: "SD of y"
        case .areaZero: "Area (zero baseline)"
        case .areaLinear: "Area (linear baseline)"
        case .centroid: "Centroid"
        case .peakPosition: "Peak position"
        case .peakHeight: "Peak height"
        case .peakFWHM: "Peak FWHM"
        case .yAtX: "y at x"
        }
    }

    /// The columns a new table starts with.
    public static let defaults: [ExtractColumn] = [
        .name, .yUnit, .minimumY, .minimumX, .maximumY, .maximumX, .mean, .standardDeviation, .areaLinear, .centroid,
    ]

    /// Whether the column holds a number (right-aligned, written as a number cell).
    public var isNumeric: Bool {
        switch self {
        case .legendText, .name, .file, .date, .xUnit, .yUnit: false
        default: true
        }
    }
}

/// A spectrum to extract from, with the details the text columns show.
public struct ExtractSource: Sendable, Hashable {
    public var spectrum: Spectrum
    /// The legend's text when the project sets one; the name otherwise.
    public var legendText: String?
    /// The file the spectrum was imported from.
    public var fileName: String?
    /// When the spectrum's file was imported.
    public var date: Date?

    public init(spectrum: Spectrum, legendText: String? = nil, fileName: String? = nil, date: Date? = nil) {
        self.spectrum = spectrum
        self.legendText = legendText
        self.fileName = fileName
        self.date = date
    }
}

/// One spectrum's row. Values are nil where they do not exist: no points in the
/// range, no peak in it, an x outside the data.
public struct ExtractRow: Sendable, Hashable, Codable {
    public var name: String
    public var legendText: String
    public var fileName: String?
    public var date: Date?
    public var xUnit: XUnit
    public var yUnit: YUnit
    /// The range measured, in the spectrum's x unit: the one asked for, or the
    /// spectrum's whole x range when none was.
    public var range: ClosedRange<Double>
    public var points: Int
    /// y of the first and last point inside the range, in the file's point order.
    public var firstY: Double?
    public var lastY: Double?
    public var minimumY: Double?
    public var minimumX: Double?
    public var maximumY: Double?
    public var maximumX: Double?
    /// Mean of the points' y values (unweighted by spacing).
    public var mean: Double?
    /// Sample standard deviation of the points' y values; nil below two points.
    public var standardDeviation: Double?
    public var areaZero: Double?
    public var areaLinear: Double?
    /// Centroid against the linear baseline, as the Integrate tool reports it.
    public var centroid: Double?
    /// The most prominent peak in the range, pointing the y unit's natural way.
    public var peakPosition: Double?
    public var peakHeight: Double?
    public var peakFWHM: Double?
    /// The x `y at x` was read at, and the value there.
    public var atX: Double?
    public var yAtX: Double?
}

public enum ExtractTable {
    /// Measures `source` over `range` (in its own x unit; the whole spectrum when
    /// nil), reading y at `atX` when given.
    public static func row(_ source: ExtractSource, range: ClosedRange<Double>? = nil, atX: Double? = nil) -> ExtractRow {
        let spectrum = source.spectrum
        let window = range ?? spectrum.xRange
        var row = ExtractRow(
            name: spectrum.name, legendText: source.legendText ?? spectrum.name,
            fileName: source.fileName, date: source.date,
            xUnit: spectrum.xUnit, yUnit: spectrum.yUnit, range: window, points: 0
        )
        var count = 0, sum = 0.0
        var ys: [Double] = []
        for (x, y) in zip(spectrum.xValues, spectrum.yValues) where window.contains(x) && x.isFinite && y.isFinite {
            if row.firstY == nil { row.firstY = y }
            row.lastY = y
            if row.minimumY.map({ y < $0 }) ?? true { row.minimumY = y; row.minimumX = x }
            if row.maximumY.map({ y > $0 }) ?? true { row.maximumY = y; row.maximumX = x }
            count += 1
            sum += y
            ys.append(y)
        }
        row.points = count
        if count > 0 {
            let mean = sum / Double(count)
            row.mean = mean
            if count > 1 {
                let squares = ys.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
                row.standardDeviation = (squares / Double(count - 1)).squareRoot()
            }
        }
        let prepared = spectrum.prepareIntegration()
        row.areaZero = try? prepared.integrate(over: window, baseline: .zero).area
        if let linear = try? prepared.integrate(over: window, baseline: .linear) {
            row.areaLinear = linear.area
            row.centroid = linear.centroid
        }
        if let peak = spectrum.findPeaks(PeakSearchOptions(xRange: window)).max(by: { $0.prominence < $1.prominence }) {
            row.peakPosition = peak.position
            row.peakHeight = peak.height
            row.peakFWHM = peak.width?.fwhm
        }
        if let atX, atX.isFinite {
            row.atX = atX
            row.yAtX = SpectrumReadout(spectrum).value(at: atX)
        }
        return row
    }

    /// The rows of `sources` over `range` (each in its own spectrum's unit).
    public static func rows(_ sources: [ExtractSource], range: ClosedRange<Double>? = nil, atX: Double? = nil) -> [ExtractRow] {
        sources.map { row($0, range: range, atX: atX) }
    }

    /// The heading of `column`; `y at x` names its x when one is given.
    public static func heading(_ column: ExtractColumn, atX: Double?, numberStyle: ExportNumberStyle = .roundTrip) -> String {
        if column == .yAtX, let atX { return "y at \(numberStyle.format(atX))" }
        return column.title
    }

    /// One cell. Numbers are written in `numberStyle`; missing values are empty.
    public static func cell(_ row: ExtractRow, _ column: ExtractColumn, numberStyle: ExportNumberStyle = .roundTrip) -> ExportCell {
        func number(_ value: Double?) -> ExportCell { .number(value.map(numberStyle.format) ?? "") }
        switch column {
        case .legendText: return .text(row.legendText)
        case .name: return .text(row.name)
        case .file: return .text(row.fileName ?? "")
        case .date: return .text(row.date.map(isoDate) ?? "")
        case .xUnit: return .text(row.xUnit.asciiSymbol)
        case .yUnit: return .text(row.yUnit.exportTitle)
        case .rangeLow: return number(row.range.lowerBound)
        case .rangeHigh: return number(row.range.upperBound)
        case .points: return .number(String(row.points))
        case .firstY: return number(row.firstY)
        case .lastY: return number(row.lastY)
        case .minimumY: return number(row.minimumY)
        case .minimumX: return number(row.minimumX)
        case .maximumY: return number(row.maximumY)
        case .maximumX: return number(row.maximumX)
        case .mean: return number(row.mean)
        case .standardDeviation: return number(row.standardDeviation)
        case .areaZero: return number(row.areaZero)
        case .areaLinear: return number(row.areaLinear)
        case .centroid: return number(row.centroid)
        case .peakPosition: return number(row.peakPosition)
        case .peakHeight: return number(row.peakHeight)
        case .peakFWHM: return number(row.peakFWHM)
        case .yAtX: return number(row.yAtX)
        }
    }

    /// The table as CSV or TSV: a heading row, then one row per spectrum, with the
    /// columns in `columns`' order. `headingX` names the y-at-x column; give it when
    /// the rows read y at the same position in different x units (each row's `atX`
    /// is in its own spectrum's unit), so the heading shows the position as entered.
    /// Without it, the first row's x is used.
    public static func table(
        _ rows: [ExtractRow], columns: [ExtractColumn], format: DelimitedFormat,
        numberStyle: ExportNumberStyle = .roundTrip, headingX: Double? = nil
    ) -> String {
        var writer = DelimitedTextWriter(format: format)
        let atX = headingX ?? rows.lazy.compactMap(\.atX).first
        writer.appendRow(columns.map { ExportCell.text(heading($0, atX: atX, numberStyle: numberStyle)) })
        for row in rows {
            writer.appendRow(columns.map { cell(row, $0, numberStyle: numberStyle) })
        }
        return writer.text
    }

    /// Dates as ISO 8601 in UTC ("2026-10-13T09:30:00Z"), the same in every locale.
    static func isoDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
