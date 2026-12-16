import Foundation

/// The fields of the form that adds a spectrum to the reference library, or edits
/// one of the user's own references, as typed. Shared by the Mac's Add sheet and the
/// iPhone and iPad form, so both ask for the same details and save the same record.
///
/// Published data asks for its link, license and the credit the license requires
/// (the fields ``ReferenceProvenanceCheck`` checks), so a saved reference is never
/// reported incomplete; the user's own measurement needs only a name.
public struct ReferenceDraft: Sendable, Hashable {
    public var name = ""
    public var category = ReferenceCategory.other
    /// Other names, separated by semicolons or new lines. Commas are kept inside a
    /// name, since chemical names use them ("1,4-dioxane", "polyamide 6,6").
    public var synonyms = ""
    public var smiles = ""
    public var isPublished = false
    public var source = ""
    public var sourceURL = ""
    public var license = ""
    public var licenseLink = ""
    public var attribution = ""
    public var instrument = ""
    public var technique = ""
    public var notes = ""

    /// Licenses offered in the pickers; any other SPDX id can be typed.
    public static let licenses = ["CC-BY-4.0", "CC0-1.0", "CC-BY-SA-4.0", "CC-BY-NC-4.0", "ODC-BY-1.0", "PDDL-1.0"]

    /// The source a user's own measurement records.
    public static let ownMeasurement = "Own measurement"

    public init(name: String = "", smiles: String = "") {
        self.name = name
        self.smiles = smiles
    }

    /// The form filled in from a saved reference, for editing it.
    public init(editing entry: ReferenceEntry) {
        let p = entry.provenance
        name = entry.name
        category = entry.category
        synonyms = entry.synonyms.joined(separator: Self.synonymSeparator)
        smiles = entry.smiles ?? ""
        // Published as `ReferenceProvenanceCheck` reads it: a link or a license.
        isPublished = Self.isPublished(p)
        source = isPublished ? p.source : ""
        sourceURL = p.sourceURL ?? ""
        license = p.license ?? ""
        licenseLink = p.licenseURL ?? ""
        attribution = p.attribution ?? ""
        instrument = p.instrument ?? ""
        technique = p.technique ?? ""
        notes = entry.notes
    }

    /// What published data still lacks, as the footer names it: the same fields
    /// ``ReferenceProvenanceCheck`` asks for. Empty for the user's own measurement.
    public var missingPublished: [String] {
        guard isPublished else { return [] }
        var missing: [String] = []
        if Self.trimmed(source).isEmpty { missing.append("source") }
        if Self.trimmed(sourceURL).isEmpty {
            missing.append("link")
        } else if ReferenceProvenance.openableLink(sourceURL) == nil {
            missing.append("link as a DOI or web address")
        }
        if Self.trimmed(license).isEmpty {
            missing.append("license")
        } else if resolvedLicenseURL == nil {
            missing.append("license link")
        }
        if needsCredit, Self.trimmed(attribution).isEmpty { missing.append("credit the license asks for") }
        return missing
    }

    /// Public-domain dedications ask for no credit; every other license does.
    public var needsCredit: Bool {
        !ReferenceProvenanceCheck.noCreditLicenses.contains(Self.trimmed(license))
    }

    /// The license link typed, else the known address of the license id.
    public var resolvedLicenseURL: String? {
        Self.optional(licenseLink).flatMap(ReferenceProvenance.openableLink) ?? Self.licenseURL(Self.trimmed(license))
    }

    /// Whether the form can be saved: a name, and for published data every detail.
    public var isComplete: Bool {
        !Self.trimmed(name).isEmpty && missingPublished.isEmpty
    }

    /// How the form joins a saved reference's other names.
    public static let synonymSeparator = "; "

    public var synonymList: [String] {
        synonyms.split(whereSeparator: { $0 == ";" || $0.isNewline }).map { Self.trimmed(String($0)) }.filter { !$0.isEmpty }
    }

    /// Where the spectrum came from, as saved. The original file, the processing
    /// applied before adding and the date are kept from the reference being edited,
    /// or set by the caller for a new one.
    public func provenance(originalFile: String?, changes: String?, addedDate: Date?) -> ReferenceProvenance {
        let licenseID = isPublished ? Self.optional(license) : nil
        return ReferenceProvenance(
            origin: .user,
            source: isPublished ? (Self.optional(source) ?? "Published data") : Self.ownMeasurement,
            sourceURL: isPublished ? ReferenceProvenance.openableLink(sourceURL) : nil,
            license: licenseID,
            licenseURL: licenseID == nil ? nil : resolvedLicenseURL,
            attribution: isPublished ? Self.optional(attribution) : nil,
            instrument: Self.optional(instrument),
            technique: Self.optional(technique),
            originalFile: originalFile,
            changes: changes,
            addedDate: addedDate
        )
    }

    /// The reference with this form's details and its own id and spectrum. Details
    /// the form does not show (CAS number, resolution, sample description, original
    /// file, changes, date added) are kept as they were. The spectrum is untouched,
    /// so the content hash a project recorded still matches.
    public func applied(to entry: ReferenceEntry) throws(ReferenceLibraryError) -> ReferenceEntry {
        var provenance = provenance(
            originalFile: entry.provenance.originalFile, changes: entry.provenance.changes,
            addedDate: entry.provenance.addedDate
        )
        if !isPublished, !Self.isPublished(entry.provenance) {
            // An own measurement keeps the source and credit it was saved with
            // ("Lab A measurement" from `spectrumkit library add --source`).
            provenance.source = entry.provenance.source
            provenance.attribution = entry.provenance.attribution
        }
        provenance.resolution = entry.provenance.resolution
        provenance.sampleDescription = entry.provenance.sampleDescription
        // Names saved with a semicolon of their own (from a file made elsewhere)
        // stay as they were unless the field was changed.
        let unchanged = synonyms == entry.synonyms.joined(separator: Self.synonymSeparator)
        return try ReferenceEntry(
            id: entry.id, name: name, synonyms: unchanged ? entry.synonyms : synonymList, category: category,
            smiles: Self.optional(smiles), casNumber: entry.casNumber, spectrum: entry.spectrum,
            provenance: provenance, notes: Self.trimmed(notes)
        )
    }

    /// Whether a saved reference is published data: it has a source link or a
    /// license, the test ``ReferenceProvenanceCheck`` uses.
    public static func isPublished(_ provenance: ReferenceProvenance) -> Bool {
        optional(provenance.sourceURL ?? "") != nil || optional(provenance.license ?? "") != nil
    }

    /// The license text's address for the common SPDX ids.
    public static func licenseURL(_ id: String) -> String? {
        switch id.uppercased() {
        case "CC0-1.0": "https://creativecommons.org/publicdomain/zero/1.0/"
        case "CC-BY-4.0": "https://creativecommons.org/licenses/by/4.0/"
        case "CC-BY-SA-4.0": "https://creativecommons.org/licenses/by-sa/4.0/"
        case "CC-BY-NC-4.0": "https://creativecommons.org/licenses/by-nc/4.0/"
        case "ODC-BY-1.0": "https://opendatacommons.org/licenses/by/1-0/"
        case "PDDL-1.0": "https://opendatacommons.org/licenses/pddl/1-0/"
        default: nil
        }
    }

    /// The license link after the license changed from `old` to `new`: a link that
    /// was filled in for the previous license follows the new one, and a link the
    /// user typed for a custom license is kept.
    public static func licenseLink(_ link: String, afterLicenseChangeFrom old: String, to new: String) -> String {
        let previous = licenseURL(trimmed(old))
        if trimmed(link).isEmpty || trimmed(link) == previous {
            return licenseURL(trimmed(new)) ?? ""
        }
        return link
    }

    public static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func optional(_ text: String) -> String? {
        let value = trimmed(text)
        return value.isEmpty ? nil : value
    }
}
