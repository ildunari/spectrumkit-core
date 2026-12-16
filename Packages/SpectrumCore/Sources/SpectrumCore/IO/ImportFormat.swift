import Foundation

/// The kinds of file SpectrumCore's readers import, with their extensions. This is
/// the one list the app's open panel, its batch folder expansion and its error
/// messages, and the command line's `formats` listing take extensions from, so a
/// format added here reaches all of them. The contents still decide which reader
/// runs; extensions only choose which files to offer and pick up.
public enum ImportFormat: String, CaseIterable, Sendable {
    case perkinElmerSP
    case brukerOPUS
    case thermoOMNIC
    case galacticSPC
    case jcampDX
    case renishawWDF
    case princetonSPE
    case andorSIF
    /// CSV, TSV and other delimited text tables, read by ``CSVImporter``.
    case table

    /// Lower-case extensions an open panel offers. OPUS files are numbered, so only
    /// the usual numbers are listed; ``matches(fileExtension:)`` accepts any number.
    public var fileExtensions: [String] {
        switch self {
        case .perkinElmerSP: [PerkinElmerSPReader.fileExtension]
        case .brukerOPUS: (0...9).map { "\($0)" } + (0...20).map { $0 < 10 ? "00\($0)" : "0\($0)" }
        case .thermoOMNIC: ThermoOMNICReader.fileExtensions
        case .galacticSPC: [GalacticSPCReader.fileExtension]
        case .jcampDX: JCAMPDXReader.fileExtensions
        case .renishawWDF: [RenishawWDFReader.fileExtension]
        case .princetonSPE: [PrincetonSPEReader.fileExtension]
        case .andorSIF: [AndorSIFReader.fileExtension]
        case .table: ["csv", "tsv", "txt", "dat", "prn", "asc", "tab", "dpt"]
        }
    }

    /// Whether a file with this extension is of this kind, ignoring case.
    public func matches(fileExtension ext: String) -> Bool {
        let ext = ext.lowercased()
        switch self {
        case .brukerOPUS: return BrukerOPUSReader.isOPUSExtension(ext)
        default: return fileExtensions.contains(ext)
        }
    }

    /// The kind a file extension names, ignoring case; nil when nothing reads it.
    public init?(fileExtension ext: String) {
        guard let format = Self.allCases.first(where: { $0.matches(fileExtension: ext) }) else { return nil }
        self = format
    }

    /// Whether some reader imports files with this extension, ignoring case.
    public static func isImportable(fileExtension ext: String) -> Bool {
        ImportFormat(fileExtension: ext) != nil
    }
}
