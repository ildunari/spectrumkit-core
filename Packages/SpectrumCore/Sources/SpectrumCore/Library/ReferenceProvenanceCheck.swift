import Foundation

/// The metadata a reference needs before its matches can be trusted and, for
/// published data, before it may be redistributed.
public enum ReferenceProvenanceCheck {
    /// Licenses that allow SpectrumKit to ship a spectrum to everyone. Anything
    /// else (non-commercial, no-derivatives, share-alike, unknown) stays out of
    /// the bundled set; users can still add such data to their own library.
    public static let bundleableLicenses: Set<String> = ["CC0-1.0", "CC-BY-4.0", "PDDL-1.0", "ODC-BY-1.0", "MIT", "BSD-3-Clause"]

    /// Public-domain dedications, which ask for no credit.
    public static let noCreditLicenses: Set<String> = ["CC0-1.0", "PDDL-1.0"]

    /// Each problem as a sentence; empty when the entry is complete.
    /// Fewer points than this are too few to compare reliably.
    public static let fewestPoints = 50

    public static func problems(_ entry: ReferenceEntry) -> [String] {
        var problems: [String] = []
        let p = entry.provenance
        func blank(_ value: String?) -> Bool { (value ?? "").trimmingCharacters(in: .whitespaces).isEmpty }

        if blank(p.source) { problems.append("No source: say which dataset or measurement this is.") }
        if !entry.hashMatches { problems.append(ReferenceLibraryError.hashMismatch(id: entry.id).description) }
        if entry.spectrum.pointCount < fewestPoints { problems.append("Only \(entry.spectrum.pointCount) points: too few to compare reliably.") }

        // Published data must say where it came from and on what terms.
        if p.origin == .bundled || !blank(p.license) || !blank(p.sourceURL) {
            if blank(p.sourceURL) { problems.append("No source URL for published data.") }
            if blank(p.license) { problems.append("No license for published data.") }
            if !blank(p.license), blank(p.licenseURL) { problems.append("No license URL.") }
            if !blank(p.license), !noCreditLicenses.contains(p.license ?? ""), blank(p.attribution) {
                problems.append("No attribution, which the license requires.")
            }
        }
        if p.origin == .bundled {
            if let license = p.license, !bundleableLicenses.contains(license) {
                problems.append("License \(license) does not allow bundling; bundled references must be one of \(bundleableLicenses.sorted().joined(separator: ", ")).")
            }
            if blank(p.sampleDescription) { problems.append("No sample description.") }
            if blank(p.originalFile) { problems.append("No original file: say which file (and column or row) the values came from.") }
            if blank(p.technique) { problems.append("No sampling technique (ATR, transmission, ...).") }
            if blank(p.instrument) { problems.append("No instrument.") }
        }
        return problems
    }
}
