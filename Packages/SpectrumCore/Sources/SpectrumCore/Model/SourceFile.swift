import Foundation

/// A record of one imported file.
///
/// The file's original bytes are kept unchanged in the project document's
/// `originals/` folder, named by this record's `id`, so a later decoder version can
/// re-read them. This struct holds only the description; the bytes travel separately
/// (see `Project.originals` and `ProjectArchive`).
public struct SourceFile: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    /// The file name the user imported, for display and export.
    public var fileName: String
    public var format: SourceFormat
    public var importDate: Date
    /// Version of the decoder that produced the spectra, so the app can offer to
    /// re-import when a decoder is fixed.
    public var decoderVersion: String
    /// Size of the original in bytes, checked against the stored original on open.
    public var byteCount: Int
    /// Free-form metadata from the file (instrument, resolution, scans, ...).
    public var metadata: [String: String]

    public init(
        id: UUID = UUID(),
        fileName: String,
        format: SourceFormat,
        importDate: Date = Date(),
        decoderVersion: String,
        byteCount: Int,
        metadata: [String: String] = [:]
    ) {
        self.id = id
        self.fileName = fileName
        self.format = format
        self.importDate = importDate
        self.decoderVersion = decoderVersion
        self.byteCount = byteCount
        self.metadata = metadata
    }
}

/// The kind of file a spectrum came from.
///
/// Stored as a plain string so a file saved by a newer app with a format this
/// version does not know still opens; the unknown name is kept as is.
public struct SourceFormat: Sendable, Hashable, Codable, RawRepresentable, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let csv: SourceFormat = "csv"
    public static let tsv: SourceFormat = "tsv"
    public static let perkinElmerSP: SourceFormat = "perkinelmer-sp"
    public static let galacticSPC: SourceFormat = "galactic-spc"
    public static let brukerOPUS: SourceFormat = "bruker-opus"
    public static let thermoOMNIC: SourceFormat = "thermo-omnic"
    public static let jcampDX: SourceFormat = "jcamp-dx"
    public static let renishawWDF: SourceFormat = "renishaw-wdf"
    public static let princetonSPE: SourceFormat = "princeton-spe"
    public static let andorSIF: SourceFormat = "andor-sif"
}

extension Project {
    /// The file the entry with `id` was imported from, as the person had it: its
    /// name and the bytes kept in the project. nil for a combined entry, or when
    /// the project holds no bytes for the file.
    public func originalFile(ofEntry id: UUID) -> (fileName: String, bytes: Data)? {
        guard let sourceID = entry(id: id)?.sourceFileID,
              let source = sourceFiles.first(where: { $0.id == sourceID }),
              let bytes = originals[sourceID] else { return nil }
        return (source.fileName, bytes)
    }
}
