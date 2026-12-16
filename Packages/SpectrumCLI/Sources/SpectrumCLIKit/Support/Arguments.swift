import ArgumentParser
import Foundation
import SpectrumCore

// Argument types shared by several commands. Names on the command line are short
// and lower case; each maps to the SpectrumCore value it stands for.

/// An x range written `low:high` (either order), for example `1800:1500`.
struct RangeArgument: ExpressibleByArgument, Hashable, Sendable {
    var range: ClosedRange<Double>

    init(_ range: ClosedRange<Double>) {
        self.range = range
    }

    init?(argument: String) {
        let separators = [":", "..", ","]
        for separator in separators {
            let parts = argument.components(separatedBy: separator)
            guard parts.count == 2,
                  let a = Double(parts[0].trimmingCharacters(in: .whitespaces)),
                  let b = Double(parts[1].trimmingCharacters(in: .whitespaces)),
                  a.isFinite, b.isFinite, a != b
            else { continue }
            range = min(a, b)...max(a, b)
            return
        }
        return nil
    }

    static var defaultCompletionKind: CompletionKind { .default }
}

enum XUnitArgument: String, ExpressibleByArgument, CaseIterable, Sendable {
    case wavenumber, nm, um
    case ramanShift = "raman-shift"
    case pixel
    case ev, kev, thz

    var unit: XUnit {
        switch self {
        case .wavenumber: .wavenumber
        case .nm: .wavelengthNanometers
        case .um: .wavelengthMicrometers
        case .ramanShift: .ramanShift
        case .pixel: .pixel
        case .ev: .electronVolts
        case .kev: .kiloElectronVolts
        case .thz: .terahertz
        }
    }

    init?(argument: String) {
        switch argument.lowercased() {
        case "wavenumber", "cm-1", "cm^-1", "1/cm": self = .wavenumber
        case "nm", "nanometers", "nanometres": self = .nm
        case "um", "µm", "micrometers", "micrometres", "micron", "microns": self = .um
        case "raman-shift", "raman", "ramanshift": self = .ramanShift
        case "pixel", "pixels", "px": self = .pixel
        case "ev", "electronvolt", "electronvolts", "electron-volts": self = .ev
        case "kev", "kiloelectronvolt", "kiloelectronvolts", "kiloelectron-volts": self = .kev
        case "thz", "terahertz": self = .thz
        default: return nil
        }
    }
}

enum YUnitArgument: String, ExpressibleByArgument, CaseIterable, Sendable {
    case absorbance, transmittance, arbitrary, reflectance
    case kubelkaMunk = "kubelka-munk"

    var unit: YUnit {
        switch self {
        case .absorbance: .absorbance
        case .transmittance: .transmittancePercent
        case .arbitrary: .arbitrary
        case .reflectance: .reflectancePercent
        case .kubelkaMunk: .kubelkaMunk
        }
    }

    init?(argument: String) {
        switch argument.lowercased() {
        case "absorbance", "a", "abs": self = .absorbance
        case "transmittance", "%t", "t", "transmittancepercent": self = .transmittance
        case "arbitrary", "intensity", "au", "a.u.": self = .arbitrary
        case "reflectance", "%r", "r", "reflectancepercent": self = .reflectance
        case "kubelka-munk", "km", "kubelkamunk": self = .kubelkaMunk
        default: return nil
        }
    }
}

enum DirectionArgument: String, ExpressibleByArgument, CaseIterable, Sendable {
    case maxima, minima

    var direction: PeakDirection { self == .maxima ? .maxima : .minima }
}

/// What a command prints: JSON for scripts (the default), an aligned text table
/// for people, or CSV/TSV/XLSX for spreadsheets. XLSX is a binary Excel workbook,
/// so it goes to --output (or a redirect), one sheet per table.
enum OutputFormat: String, ExpressibleByArgument, CaseIterable, Sendable {
    case json, table, csv, tsv, xlsx

    /// The spreadsheet file format, or nil for JSON and the text table.
    var tableFile: TableFileFormat? {
        switch self {
        case .csv: .csv
        case .tsv: .tsv
        case .xlsx: .xlsx
        case .json, .table: nil
        }
    }
}

/// `--format`, `--output` and `--pretty`, shared by every command that prints results.
struct OutputOptions: ParsableArguments {
    @Option(name: .shortAndLong, help: "Output format: json, table, csv, tsv or xlsx (an Excel workbook; use with --output).")
    var format: OutputFormat = .json

    @Option(name: .shortAndLong, help: "Write to this file instead of standard output.")
    var output: String?

    @Flag(help: "Indent JSON output.")
    var pretty = false

    /// Writes `data` to `--output`, or to stdout.
    func emit(_ data: Data, in context: CLIContext) throws {
        if let output, output != "-" {
            try FileWriting.write(data, to: context.url(for: output))
        } else {
            context.write(data)
        }
    }

    func emit(_ text: String, in context: CLIContext) throws {
        try emit(Data(text.utf8), in: context)
    }

    /// Writes a result in the chosen format.
    func emit<Value: Encodable>(_ value: Value, tables: @autoclosure () -> [TextTable], in context: CLIContext) throws {
        switch format {
        case .json: try emit(JSONOutput.encode(value, pretty: pretty), in: context)
        case .table: try emit(tables().map { $0.aligned() }.joined(separator: "\n"), in: context)
        case .csv: try emit(tables().map { $0.delimited(.csv) }.joined(separator: "\n"), in: context)
        case .tsv: try emit(tables().map { $0.delimited(.tsv) }.joined(separator: "\n"), in: context)
        case .xlsx: try emit(SpreadsheetWorkbook(sheets: tables().enumerated().map { $1.sheet(number: $0 + 1) }).data(), in: context)
        }
    }

    /// Writes a table that a SpectrumCore export builds: `table` is asked for CSV,
    /// TSV, or TSV for an XLSX sheet named `sheetName`. Only for csv, tsv and xlsx.
    func emitTable(_ sheetName: String, in context: CLIContext, _ table: (DelimitedFormat) -> String) throws {
        try emit(try (format.tableFile ?? .csv).data(sheetName: sheetName, table), in: context)
    }

    /// Several such tables: one sheet each, or for CSV/TSV one after another.
    func emitTables(_ sheets: [(name: String, table: (DelimitedFormat) -> String)], in context: CLIContext) throws {
        try emit(try (format.tableFile ?? .csv).data(sheets: sheets), in: context)
    }
}

enum FileWriting {
    /// Writes atomically, creating missing parent folders.
    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

/// Reads `key=value` words, as in `--component "gaussian center=1650 fwhm=20"`.
struct KeyValueWords {
    var bare: [String] = []
    var pairs: [(key: String, value: String)] = []

    init(_ text: String) {
        for word in text.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
            if let equals = word.firstIndex(of: "=") {
                pairs.append((String(word[..<equals]).lowercased(), String(word[word.index(after: equals)...])))
            } else {
                bare.append(String(word))
            }
        }
    }
}

/// Number formatting for tables and messages.
enum Format {
    /// Up to `digits` significant figures, without trailing zeros.
    static func number(_ value: Double, digits: Int = 6) -> String {
        guard value.isFinite else { return value.isNaN ? "nan" : (value > 0 ? "inf" : "-inf") }
        if value == 0 { return "0" }
        let magnitude = abs(value)
        if magnitude >= 1e-4 && magnitude < 1e9 {
            let decimals = max(0, digits - 1 - Int(floor(log10(magnitude))))
            var text = String(format: "%.\(decimals)f", value)
            if text.contains(".") {
                while text.hasSuffix("0") { text.removeLast() }
                if text.hasSuffix(".") { text.removeLast() }
            }
            return text
        }
        return String(format: "%.\(digits - 1)e", value)
    }

    static func optional(_ value: Double?, digits: Int = 6) -> String {
        value.map { number($0, digits: digits) } ?? ""
    }

    static func range(_ range: ClosedRange<Double>) -> String {
        "\(number(range.lowerBound))–\(number(range.upperBound))"
    }
}
