import Foundation
import SpectrumCore

/// A validation sheet: one header row, then one row per spectrum. Columns are found
/// by name (case, spaces, `_` and `-` ignored): `spectrum` (or `name`), `reference`
/// (or `concentration`), and optional `sample_id` (or `sample`), `batch`, `day`,
/// `instrument`. Tab, semicolon and comma files work as for `--concentrations`.
struct QuantifyValidationSheet {
    struct Row {
        var name: String
        var reference: Double?
        var design: QuantSampleDesign
    }

    var path: String
    var rows: [String: Row] = [:]

    static func normalized(_ header: String) -> String {
        header.lowercased().filter { !" _-".contains($0) }
    }

    init(path: String, requireReference: Bool, in context: CLIContext) throws {
        self.path = path
        var text = String(decoding: try Data(contentsOf: context.url(for: path)), as: UTF8.self)
        // Spreadsheet apps often save CSV with a byte-order mark; it would stick to the first header.
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let table = ConcentrationOptions.rows(of: text).map { $0.map { $0.trimmingCharacters(in: .whitespaces) } }
        guard let header = table.first else { throw CLIError("\(path) is empty.") }
        func column(_ names: [String]) -> Int? {
            header.firstIndex { names.contains(Self.normalized($0)) }
        }
        guard let nameColumn = column(["spectrum", "name"]) else {
            throw CLIError("\(path) needs a header row with a \"spectrum\" column.")
        }
        let referenceColumn = column(["reference", "concentration", "ref"])
        if requireReference && referenceColumn == nil {
            throw CLIError("\(path) needs a \"reference\" column with the independent reference concentrations.")
        }
        let sample = column(["sampleid", "sample"]), batch = column(["batch"])
        let day = column(["day"]), instrument = column(["instrument"])
        for (number, fields) in table.enumerated().dropFirst() {
            func field(_ index: Int?) -> String? { index.flatMap { $0 < fields.count ? fields[$0] : nil } }
            guard let name = field(nameColumn), !name.isEmpty else {
                throw CLIError("\(path), row \(number + 1): no spectrum name.")
            }
            var reference: Double?
            if requireReference {
                let raw = field(referenceColumn) ?? ""
                guard let value = Double(raw.replacingOccurrences(of: ",", with: ".")), value.isFinite else {
                    throw CLIError("\(path), row \(number + 1): reference \"\(raw)\" is not a number.")
                }
                reference = value
            }
            guard rows[name] == nil else { throw CLIError("\(path) lists \"\(name)\" twice.") }
            rows[name] = Row(name: name, reference: reference, design: QuantSampleDesign(
                sampleID: field(sample), batch: field(batch), day: field(day), instrument: field(instrument)))
        }
    }

    /// The row for a spectrum: its name, then its file name without and with the extension.
    func row(for item: LoadedSpectrum) -> Row? {
        if let row = rows[item.name] { return row }
        if let file = item.source?.file {
            return rows[(file as NSString).deletingPathExtension] ?? rows[file]
        }
        return nil
    }

    /// A spectrum's name and, when known, the file it came from, for error messages.
    static func label(_ item: LoadedSpectrum) -> String {
        guard let file = item.source?.file else { return "\"\(item.name)\"" }
        return "\"\(item.name)\" (\(file))"
    }

    /// Each item's row; every item needs one and every row must be used.
    func match(_ items: [LoadedSpectrum], calibrationHint: Bool = false) throws -> [Row] {
        // Each row is one declaration; using it twice would count it twice in every metric.
        var used: [String: String] = [:]
        let matched = try items.map { item in
            guard let row = row(for: item) else {
                let hint = calibrationHint
                    ? " If this is a calibration spectrum, repeat --calibration before each file or pass a folder."
                    : ""
                throw CLIError("\(path) has no row for \"\(item.name)\".\(hint)")
            }
            if let first = used.updateValue(Self.label(item), forKey: row.name) {
                throw CLIError("\(path) row \"\(row.name)\" matches two inputs, \(first) and \(Self.label(item)); give each spectrum its own row.")
            }
            return row
        }
        let unused = rows.keys.filter { used[$0] == nil }.sorted()
        guard unused.isEmpty else {
            throw CLIError("\(path) lists spectra that are not among the inputs: \(unused.joined(separator: ", ")).")
        }
        return matched
    }
}
