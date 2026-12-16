import Foundation

/// Why a reference entry or library operation failed, written for the person using it.
public enum ReferenceLibraryError: Error, Sendable, Hashable, CustomStringConvertible {
    case invalidID(String)
    case missingName
    case duplicateID(String)
    case notFound(String)
    /// Bundled entries ship with the app and cannot be changed or removed.
    case readOnly(String)
    case newerFormat(file: String, found: Int, supported: Int)
    case malformed(file: String, detail: String)
    /// The file name and the id inside it disagree.
    case idMismatch(file: String, id: String)
    case hashMismatch(id: String)
    case cannotWrite(String)
    /// The library folder exists but could not be listed.
    case cannotRead(String)
    case resourceMissing

    public var description: String {
        switch self {
        case .invalidID(let id):
            "\"\(id)\" is not a valid reference id: use lowercase letters, digits, dots and hyphens, not starting or ending with a dot."
        case .missingName:
            "A reference needs a name."
        case .duplicateID(let id):
            "The library already has a reference with id \"\(id)\"."
        case .notFound(let id):
            "The library has no reference \"\(id)\"."
        case .readOnly(let id):
            "\"\(id)\" ships with SpectrumKit and cannot be changed or removed."
        case .newerFormat(let file, let found, let supported):
            "\(file) was saved by a newer SpectrumKit (format \(found); this version reads up to \(supported))."
        case .malformed(let file, let detail):
            "\(file) is not a reference entry: \(detail)"
        case .idMismatch(let file, let id):
            "\(file) holds the reference \"\(id)\"; the file name and id must match."
        case .hashMismatch(let id):
            "The spectrum in \"\(id)\" no longer matches its recorded content hash, so its values were edited outside SpectrumKit."
        case .cannotWrite(let detail):
            "The reference library could not be saved: \(detail)"
        case .cannotRead(let detail):
            "The reference library could not be read: \(detail)"
        case .resourceMissing:
            "The bundled reference library is missing from the app's resources."
        }
    }
}
