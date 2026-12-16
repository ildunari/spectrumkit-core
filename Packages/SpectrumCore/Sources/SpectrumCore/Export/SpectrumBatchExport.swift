import Foundation

// "Export Each Spectrum": many spectra to a folder, one file each, named from a
// template. The app's File menu and `spectrumkit export` both call this, so a
// folder exported either way has the same files and names.

/// Writes each spectrum to its own file in CSV, TSV, JCAMP-DX or XLSX.
public enum SpectrumBatchExport {
    public enum Format: String, Sendable, Hashable, CaseIterable, Codable {
        case csv, tsv, jcamp, xlsx

        public var fileExtension: String {
            switch self {
            case .csv, .tsv, .xlsx: rawValue
            case .jcamp: JCAMPDXWriter.fileExtension
            }
        }

        public var title: String {
            switch self {
            case .csv: DelimitedFormat.csv.title
            case .tsv: DelimitedFormat.tsv.title
            case .jcamp: "JCAMP-DX"
            case .xlsx: TableFileFormat.xlsx.title
            }
        }
    }

    /// One spectrum to write, with what its file name and notes need.
    public struct Item: Sendable, Hashable {
        public var spectrum: Spectrum
        /// The processing steps that made `spectrum`; JCAMP-DX notes the enabled ones.
        /// Empty for original data.
        public var history: [ProcessingStep]
        /// The file the spectrum was imported from, for the `{source}` token.
        public var sourceFileName: String?

        public init(spectrum: Spectrum, history: [ProcessingStep] = [], sourceFileName: String? = nil) {
            self.spectrum = spectrum
            self.history = history
            self.sourceFileName = sourceFileName
        }
    }

    public struct Options: Sendable, Hashable {
        public var format: Format
        /// The file name without extension. Tokens: `{name}` (the spectrum's name),
        /// `{index}` (its 1-based position, zero-padded to the widest index, so
        /// files sort in order), `{source}` (the imported file's name without its
        /// extension, or the spectrum's name when there is none). Anything else is
        /// kept as typed, then made safe for a file name.
        public var nameTemplate: String
        /// Converts y where possible, as the other spectrum exports do.
        public var yUnit: YUnit?
        /// How `%T <= 0` points are handled when converting to absorbance. Defaults
        /// to `.clip` (matching plot display); pass `.fail` to reject them.
        public var nonPositiveTransmittance: ExportNonPositiveTransmittancePolicy

        public init(
            format: Format = .csv,
            nameTemplate: String = Self.defaultTemplate,
            yUnit: YUnit? = nil,
            nonPositiveTransmittance: ExportNonPositiveTransmittancePolicy = .clip
        ) {
            self.format = format
            self.nameTemplate = nameTemplate
            self.yUnit = yUnit
            self.nonPositiveTransmittance = nonPositiveTransmittance
        }

        public static let defaultTemplate = "{name}"
    }

    public enum Error: Swift.Error, Equatable, LocalizedError {
        case unknownToken(String)
        case nothingToExport

        public var errorDescription: String? {
            switch self {
            case .unknownToken(let token): "The file name template has {\(token)}; use {name}, {index} or {source}."
            case .nothingToExport: "There are no spectra to export."
            }
        }
    }

    public static let tokens = ["name", "index", "source"]

    /// The file names for `items`, in order: the template filled in, made safe for
    /// a file name, with the format's extension. Names never repeat, ignoring
    /// case, and never match one in `taken` (files already in the folder): the
    /// second "Sample.csv" becomes "Sample 2.csv".
    public static func fileNames(for items: [Item], options: Options, taken: Set<String> = []) throws -> [String] {
        let bases = try baseNames(for: items, options: options)
        let ext = "." + options.format.fileExtension
        var namer = UniqueFileNamer(taken: taken)
        return bases.map { namer.name(base: $0, extension: ext) { _ in true } }
    }

    /// One file per item, named by ``fileNames(for:options:taken:)``.
    public static func files(for items: [Item], options: Options, taken: Set<String> = []) throws -> [ExportedBinaryFile] {
        guard !items.isEmpty else { throw Error.nothingToExport }
        let names = try fileNames(for: items, options: options, taken: taken)
        return try zip(items, names).map { item, name in
            ExportedBinaryFile(fileName: name, data: try data(for: item, options: options))
        }
    }

    /// Writes one file per item into `folder` (created if missing) without
    /// replacing any file, and returns them under the names they were written with.
    /// Names are chosen as ``fileNames(for:options:taken:)`` chooses them, with
    /// `taken` the names already in the folder (``NoOverwriteWriting/existingNames(in:)``),
    /// and each file is created only if nothing has its name yet (an exclusive
    /// create), so a file that appeared after `taken` was read (another export
    /// writing the same names, say) is kept and this one takes the next number.
    /// Every file is built before the first is written, so one that cannot be
    /// built writes nothing.
    public static func write(_ items: [Item], options: Options, into folder: URL, taken: Set<String>) throws -> [ExportedBinaryFile] {
        guard !items.isEmpty else { throw Error.nothingToExport }
        let bases = try baseNames(for: items, options: options)
        let contents = try items.map { try data(for: $0, options: options) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = "." + options.format.fileExtension
        var namer = UniqueFileNamer(taken: taken)
        return try zip(bases, contents).map { base, data in
            let name = try namer.name(base: base, extension: ext) { candidate in
                try NoOverwriteWriting.create(data, at: folder.appendingPathComponent(candidate))
            }
            return ExportedBinaryFile(fileName: name, data: data)
        }
    }

    /// Bounded-memory folder export used by the app and CLI. All payloads are
    /// staged one at a time before publishing, so an encoding failure writes no
    /// output files. Only one encoded payload is retained at once; the return value
    /// contains names only. A disk error while publishing can leave complete files
    /// already published, just as `write` does. Existing files are claimed with an
    /// exclusive create unless replacement was explicitly requested.
    public static func writeFiles(
        _ items: [Item], options: Options, into folder: URL, taken: Set<String>, overwrite: Bool = false
    ) throws -> [String] {
        guard !items.isEmpty else { throw Error.nothingToExport }
        let bases = try baseNames(for: items, options: options)
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("SpectrumKitExport-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            try data(for: item, options: options).write(to: staging.appendingPathComponent(String(index)))
        }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var namer = UniqueFileNamer(taken: overwrite ? [] : taken)
        var names: [String] = []
        names.reserveCapacity(items.count)
        for (index, base) in bases.enumerated() {
            try Task.checkCancellation()
            let payload = try Data(contentsOf: staging.appendingPathComponent(String(index)))
            let name = try namer.name(base: base, extension: "." + options.format.fileExtension) { candidate in
                let destination = folder.appendingPathComponent(candidate)
                if overwrite {
                    try payload.write(to: destination, options: .atomic)
                    return true
                }
                return try NoOverwriteWriting.create(payload, at: destination)
            }
            names.append(name)
            try FileManager.default.removeItem(at: staging.appendingPathComponent(String(index)))
        }
        return names
    }

    /// Each item's name before any number and the extension: the template filled
    /// in and made safe for a file name.
    static func baseNames(for items: [Item], options: Options) throws -> [String] {
        try validate(options.nameTemplate)
        let width = String(items.count).count
        return items.enumerated().map { index, item in
            let filled = fill(options.nameTemplate, item: item, index: index + 1, width: width)
            return ExportFileName.sanitized(filled, fallback: ExportFileName.sanitized(item.spectrum.name, fallback: "Spectrum"))
        }
    }

    /// One spectrum's file contents, as the spectra export writes a single spectrum.
    public static func data(for item: Item, options: Options) throws -> Data {
        let table = SpectrumTableExport.Options(
            format: .tsv, layout: .combined, yUnit: options.yUnit,
            nonPositiveTransmittance: options.nonPositiveTransmittance
        )
        switch options.format {
        case .csv, .tsv:
            var text = table
            text.format = options.format == .csv ? .csv : .tsv
            return try SpectrumTableExport.exportFiles(for: [item.spectrum], options: text).first?.data ?? Data()
        case .xlsx:
            return try SpectrumTableExport.workbook(for: [item.spectrum], options: table, sheetPerSpectrum: true)
        case .jcamp:
            let jcamp = JCAMPDXWriter.Item(item.spectrum, notes: JCAMPDXWriter.historyNotes(item.history))
            let file = try JCAMPDXWriter.exportFiles(
                for: [jcamp], layout: .separateFiles,
                options: .init(yUnit: options.yUnit, nonPositiveTransmittance: options.nonPositiveTransmittance)
            )
            return file.first?.data ?? Data()
        }
    }

    static func validate(_ template: String) throws {
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            guard let close = rest[open...].firstIndex(of: "}") else { return }
            let token = String(rest[rest.index(after: open)..<close])
            guard tokens.contains(token.lowercased()) else { throw Error.unknownToken(token) }
            rest = rest[rest.index(after: close)...]
        }
    }

    static func fill(_ template: String, item: Item, index: Int, width: Int) -> String {
        let number = String(index)
        let padded = String(repeating: "0", count: max(0, width - number.count)) + number
        let source = item.sourceFileName.map { ($0 as NSString).deletingPathExtension }.flatMap { $0.isEmpty ? nil : $0 } ?? item.spectrum.name
        var result = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            result += rest[..<open]
            switch rest[rest.index(after: open)..<close].lowercased() {
            case "name": result += item.spectrum.name
            case "index": result += padded
            case "source": result += source
            default: result += rest[open...close]
            }
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }
}
