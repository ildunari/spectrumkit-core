import Foundation
import SpectrumCore

/// Acquisition dates for the `quality baseline` and `quality trend` inputs: a
/// declared `file,date` CSV first, then each file's own `date` metadata.
struct QCDates {
    /// Keyed by the CSV's first column as written.
    private var declared: [String: QCAcquisitionTime] = [:]
    private var used: Set<String> = []

    init() {}

    /// Reads `file,date` lines. A first line whose date column holds no digit is a
    /// header (`file,date`); any other date that does not parse is an error, since a
    /// declared date must not be silently dropped.
    init(csv text: String, name: String) throws {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for (number, line) in lines.enumerated() {
            guard let comma = line.lastIndex(of: ",") else {
                throw CLIError("\(name) line \(number + 1): expected file,date.")
            }
            let file = Self.unquote(String(line[..<comma]))
            let date = Self.unquote(String(line[line.index(after: comma)...]))
            guard let time = QCAcquisitionTime(parsing: date) else {
                if number == 0, !date.contains(where: \.isNumber) { continue }
                throw CLIError("\(name) line \(number + 1): \"\(date)\" is not an ISO date (2026-10-17 or 2026-10-17T09:30).")
            }
            guard declared[file] == nil else { throw CLIError("\(name) lists \(file) twice.") }
            declared[file] = time
        }
    }

    static func load(_ path: String?, in context: CLIContext) throws -> QCDates {
        guard let path else { return QCDates() }
        let url = context.url(for: path)
        guard let data = FileManager.default.contents(atPath: url.path), let text = String(data: data, encoding: .utf8) else {
            throw CLIError("Cannot read the dates file \(path).")
        }
        return try QCDates(csv: text, name: path)
    }

    /// The date for `item`: the CSV row naming its path, file name or spectrum name,
    /// else its file's metadata, else unknown.
    mutating func date(for item: LoadedSpectrum, in set: InputSet) -> (QCAcquisitionTime?, QCDateSource) {
        let file = item.fileIndex.map { set.files[$0] }
        var keys = [file?.path, file?.fileName, file?.path.map { URL(fileURLWithPath: $0).lastPathComponent }, item.source?.file, item.name]
            .compactMap { $0 }
        keys += keys.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        if let key = keys.first(where: { declared[$0] != nil }) {
            used.insert(key)
            return (declared[key], .declared)
        }
        // A spectra JSON input has an empty file-level dictionary and keeps each
        // spectrum's own metadata on the item, so both are read; the item wins.
        let metadata = (file?.sourceFile.metadata ?? [:]).merging(item.source?.metadata ?? [:]) { _, own in own }
        if let time = QCAcquisitionTime.fromMetadata(metadata) { return (time, .metadata) }
        return (nil, .unknown)
    }

    /// CSV rows that named no input, for a warning.
    var unused: [String] { declared.keys.filter { !used.contains($0) }.sorted() }

    private static func unquote(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespaces)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
        return value
    }
}
