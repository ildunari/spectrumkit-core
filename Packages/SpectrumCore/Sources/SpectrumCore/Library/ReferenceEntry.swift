import Foundation

/// One known spectrum in the reference library: what the sample is, its spectrum,
/// and where the data came from. Entries live outside any project
/// (docs/data-model.md, Reference library), so a sample can be searched against the
/// same collection from every project.
public struct ReferenceEntry: Sendable, Hashable, Codable, Identifiable {
    /// Format of one entry file. A file with a higher number was written by a newer
    /// SpectrumKit and is reported, not read.
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    /// Stable id, also the file name: lowercase letters, digits, dots and hyphens.
    /// Bundled entries use readable ids ("seed.aspirin-tablet"); entries a user adds
    /// get a UUID.
    public var id: String
    /// What the sample is, as a person would name it ("Aspirin (commercial tablet)").
    public var name: String
    /// Other names the search box should find it by ("acetylsalicylic acid").
    public var synonyms: [String]
    public var category: ReferenceCategory
    /// Structure of the compound, or of the repeat unit for a polymer (with `*`
    /// for the attachment points). Nil when no single structure describes the
    /// sample, as for wool or a blend.
    public var smiles: String?
    public var casNumber: String?
    /// The spectrum exactly as imported; its id is set to a value derived from
    /// the entry id so it stays the same across launches.
    public var spectrum: Spectrum
    public var provenance: ReferenceProvenance
    public var notes: String
    /// SHA-256 of the spectrum's values and units (``ReferenceEntry/hash(of:)``).
    /// A project that compared against this entry records it, and loading checks
    /// it, so a hand-edited file shows up instead of silently changing results.
    public var contentHash: String

    public init(
        id: String,
        name: String,
        synonyms: [String] = [],
        category: ReferenceCategory = .other,
        smiles: String? = nil,
        casNumber: String? = nil,
        spectrum: Spectrum,
        provenance: ReferenceProvenance,
        notes: String = ""
    ) throws(ReferenceLibraryError) {
        guard Self.isValidID(id) else { throw .invalidID(id) }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw .missingName }
        formatVersion = Self.currentFormatVersion
        self.id = id
        self.name = trimmedName
        self.synonyms = synonyms
        self.category = category
        self.smiles = smiles.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        self.casNumber = casNumber
        // The spectrum's own id and name follow the entry, so search hits and
        // plotted references are stable and labelled by what the sample is.
        let stable = try? Spectrum(
            id: Self.spectrumID(for: id), name: trimmedName,
            xValues: spectrum.xValues, yValues: spectrum.yValues,
            xUnit: spectrum.xUnit, yUnit: spectrum.yUnit
        )
        self.spectrum = stable ?? spectrum
        self.provenance = provenance
        self.notes = notes
        contentHash = Self.hash(of: spectrum)
    }

    /// The entry rebuilt through the initializer, so the checks and derived
    /// fields it sets hold even after the public properties were changed or the
    /// entry was decoded: a valid id, a non-blank name, and a spectrum whose id
    /// and name follow the entry's. The content hash is recomputed, so check
    /// ``hashMatches`` first where an edited spectrum must be caught.
    public func normalized() throws(ReferenceLibraryError) -> ReferenceEntry {
        try ReferenceEntry(
            id: id, name: name, synonyms: synonyms, category: category, smiles: smiles,
            casNumber: casNumber, spectrum: spectrum, provenance: provenance, notes: notes
        )
    }

    /// Whether the stored hash still matches the spectrum.
    public var hashMatches: Bool {
        contentHash == Self.hash(of: spectrum)
    }

    /// SHA-256 over the units and every x and y value as little-endian IEEE-754
    /// doubles, in stored order. Names and metadata are left out, so renaming an
    /// entry does not change the hash a project recorded.
    public static func hash(of spectrum: Spectrum) -> String {
        var hasher = SHA256Digest.Hasher()
        hasher.update(Array("\(spectrum.xUnit.rawValue)|\(spectrum.yUnit.rawValue)|".utf8))
        for values in [spectrum.xValues, spectrum.yValues] {
            for value in values {
                withUnsafeBytes(of: value.bitPattern.littleEndian) { hasher.update($0) }
            }
        }
        return hasher.hex()
    }

    /// Ids are file names, so they are kept to characters that are safe everywhere
    /// and cannot climb out of the library folder.
    public static func isValidID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 120, !id.hasPrefix("."), !id.hasSuffix(".") else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "-" || scalar == "."
        }
    }

    /// A fresh id for an entry a user adds.
    public static func newUserID() -> String {
        "user." + UUID().uuidString.lowercased()
    }

    /// Lowercase, hyphenated id text from a name ("Poly(acrylic acid)" → "poly-acrylic-acid").
    public static func slug(_ text: String) -> String {
        var result = ""
        for scalar in text.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else if !result.isEmpty, !result.hasSuffix("-") {
                result += "-"
            }
        }
        while result.hasSuffix("-") { result.removeLast() }
        return result
    }

    /// A UUID derived from the entry id, so the spectrum keeps one id across
    /// launches without storing a second identifier.
    static func spectrumID(for entryID: String) -> UUID {
        var digest = SHA256Digest.digest(Array("reference-spectrum|\(entryID)".utf8))
        digest[6] = (digest[6] & 0x0F) | 0x50 // version 5 style
        digest[8] = (digest[8] & 0x3F) | 0x80 // RFC 4122 variant
        let b = digest
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// Text the library search box matches against.
    public var searchableText: String {
        ([name] + synonyms + [category.rawValue, casNumber ?? "", provenance.sampleDescription ?? ""]).joined(separator: " ").lowercased()
    }
}

/// Broad kind of sample, for filtering the library.
public enum ReferenceCategory: String, Sendable, Hashable, Codable, CaseIterable {
    case drug
    case excipient
    case polymer
    case biopolymer
    case protein
    case solvent
    case inorganic
    case other

    public var displayName: String {
        switch self {
        case .drug: "Drug"
        case .excipient: "Excipient"
        case .polymer: "Polymer"
        case .biopolymer: "Biopolymer"
        case .protein: "Protein"
        case .solvent: "Solvent"
        case .inorganic: "Inorganic"
        case .other: "Other"
        }
    }

    /// An unknown category from a newer file reads as `.other` instead of failing
    /// the whole entry.
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ReferenceCategory(rawValue: raw) ?? .other
    }
}

/// Where a reference spectrum came from and on what terms it can be used.
public struct ReferenceProvenance: Sendable, Hashable, Codable {
    /// Bundled with SpectrumKit, or added by the user.
    public var origin: ReferenceOrigin
    /// Dataset or publication the spectrum comes from, or "Own measurement".
    public var source: String
    public var sourceURL: String?
    /// SPDX license id ("CC-BY-4.0", "CC0-1.0") for published data; nil for a
    /// user's own measurement, which is not redistributed.
    public var license: String?
    public var licenseURL: String?
    /// Credit the license asks for, as the authors should be cited.
    public var attribution: String?
    public var instrument: String?
    /// Sampling technique: "ATR", "Transmission (KBr pellet)", and so on.
    public var technique: String?
    /// Nominal spectral resolution in cm⁻¹, when the source states it.
    public var resolution: Double?
    /// What was measured, in the source's words.
    public var sampleDescription: String?
    /// File name (and column or row) in the source the values were read from.
    public var originalFile: String?
    /// How the stored values differ from the source; nil means not at all.
    public var changes: String?
    public var addedDate: Date?

    public init(
        origin: ReferenceOrigin,
        source: String,
        sourceURL: String? = nil,
        license: String? = nil,
        licenseURL: String? = nil,
        attribution: String? = nil,
        instrument: String? = nil,
        technique: String? = nil,
        resolution: Double? = nil,
        sampleDescription: String? = nil,
        originalFile: String? = nil,
        changes: String? = nil,
        addedDate: Date? = nil
    ) {
        self.origin = origin
        self.source = source
        self.sourceURL = sourceURL
        self.license = license
        self.licenseURL = licenseURL
        self.attribution = attribution
        self.instrument = instrument
        self.technique = technique
        self.resolution = resolution
        self.sampleDescription = sampleDescription
        self.originalFile = originalFile
        self.changes = changes
        self.addedDate = addedDate
    }
}

extension ReferenceProvenance {
    /// A source link as an address a browser can open: a bare DOI ("10.5281/zenodo.1",
    /// or with a "doi:" prefix) becomes its https://doi.org/ address, and an
    /// absolute http(s) URL is kept. Anything else is nil.
    public static func openableLink(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("doi:") {
            value = String(value.dropFirst(4)).trimmingCharacters(in: .whitespaces)
        }
        if value.hasPrefix("10."), value.contains("/"), !value.contains(where: \.isWhitespace) {
            let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
            return "https://doi.org/" + encoded
        }
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", !(url.host ?? "").isEmpty
        else { return nil }
        return value
    }
}

public enum ReferenceOrigin: String, Sendable, Hashable, Codable, CaseIterable {
    /// Ships with SpectrumKit; read-only.
    case bundled
    /// Added by the user to their own library.
    case user
}
