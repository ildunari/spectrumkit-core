import Foundation

/// The broad sampling technique of a spectrum, read conservatively from the
/// free-text `ReferenceProvenance.technique`. ATR and transmission spectra of the
/// same material differ in relative band intensities (ATR penetration depth grows
/// with wavelength) and Raman is a different measurement altogether, so a
/// comparison reports whether the two sides were measured the same way.
///
/// Anything that does not name exactly one family is `unknown`, and unknown stays
/// unknown: it is never guessed from the data, the source or the ordinate unit
/// (FasTEX diamond-ATR spectra are stored as transmittance, for example).
public enum TechniqueFamily: String, Sendable, Hashable, Codable, CaseIterable {
    case atr
    case transmission
    case raman
    case unknown

    public var displayName: String {
        switch self {
        case .atr: "ATR"
        case .transmission: "Transmission"
        case .raman: "Raman"
        case .unknown: "Unknown"
        }
    }

    /// The family a technique text names. Nil or blank text, text that says the
    /// technique is not stated, and text naming more than one family (or none) are
    /// all `unknown`. Words are matched whole, so "matrix" is not ATR.
    public init(technique text: String?) {
        guard let text else { self = .unknown; return }
        let lowered = text.lowercased()
        let words = Set(lowered.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        guard !words.isEmpty else { self = .unknown; return }
        // "Not stated", "unknown", "unspecified": the source does not say.
        let negated = lowered.contains("not stated") || lowered.contains("not specified")
            || !words.isDisjoint(with: ["unknown", "unspecified", "unstated"])
        guard !negated else { self = .unknown; return }
        var found: Set<TechniqueFamily> = []
        if words.contains("atr") || lowered.contains("attenuated total reflect") { found.insert(.atr) }
        // "Transmittance" is an ordinate unit, not a geometry, so it does not count.
        if !words.isDisjoint(with: ["transmission", "kbr", "pellet", "nujol"]) { found.insert(.transmission) }
        if words.contains("raman") { found.insert(.raman) }
        self = found.count == 1 ? found.first! : .unknown
    }

    /// An unknown value from a newer file reads as `unknown` instead of failing.
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = TechniqueFamily(rawValue: raw) ?? .unknown
    }
}

/// How a reference's technique relates to the query's.
public enum TechniqueCompatibility: String, Sendable, Hashable, Codable {
    /// Both are known and the same family.
    case same
    /// Both are known and differ: band intensities (or the measurement itself)
    /// are not directly comparable.
    case different
    /// The query's or the reference's technique is not known.
    case unknown

    public static func of(query: TechniqueFamily, reference: TechniqueFamily) -> TechniqueCompatibility {
        guard query != .unknown, reference != .unknown else { return .unknown }
        return query == reference ? .same : .different
    }
}

/// What a comparison does with references measured another way.
public enum TechniquePolicy: String, Sendable, Hashable, Codable, CaseIterable {
    /// Rank every reference and flag each one's compatibility. A reference of a
    /// different known technique stays listed but cannot be the decided candidate.
    case report
    /// Leave out references of a different known technique; unknown ones stay.
    case excludeDifferent
    /// Keep only references of the query's own technique. Unknown references are
    /// left out too, which only happens when the person asks for this policy; the
    /// result still counts what was left out.
    case requireSame

    public var identifier: String {
        switch self {
        case .report: "report"
        case .excludeDifferent: "exclude-different"
        case .requireSame: "require-same"
        }
    }

    public init?(identifier: String) {
        guard let policy = Self.allCases.first(where: { $0.identifier == identifier }) else { return nil }
        self = policy
    }

    /// Whether a reference with this compatibility is searched at all.
    func keeps(_ compatibility: TechniqueCompatibility) -> Bool {
        switch self {
        case .report: true
        case .excludeDifferent: compatibility != .different
        case .requireSame: compatibility == .same
        }
    }
}

/// The stated resolutions of the query and a reference, side by side. Comparison
/// interpolates both spectra onto one grid, and interpolation never restores
/// resolution: features narrower than the coarser of the two cannot be compared,
/// however fine the grid.
public struct ResolutionComparison: Sendable, Hashable, Codable {
    public enum Status: String, Sendable, Hashable, Codable {
        /// Both stated and within a factor of 1.5 of each other.
        case similar
        /// The reference was recorded at a coarser (larger) resolution.
        case referenceCoarser
        /// The query was recorded at a coarser resolution.
        case queryCoarser
        /// One or both are not stated.
        case unknown
    }

    /// cm⁻¹, as given for the query; nil when not given.
    public var query: Double?
    /// cm⁻¹, from the reference's provenance; nil when the source does not state it.
    public var reference: Double?
    public var status: Status
    /// The coarser of the stated resolutions (the only one when just one is
    /// stated): the comparison cannot rest on finer detail than this. Nil when
    /// neither is stated.
    public var limiting: Double?
    /// Spacing of the common comparison grid, cm⁻¹.
    public var gridStep: Double
    /// True when the grid is finer than the limiting resolution: the extra points
    /// are interpolated, not measured. Nil when the limiting resolution is unknown.
    public var gridFinerThanResolution: Bool?

    /// Factor within which two resolutions count as similar.
    public static let similarRatio = 1.5

    public init(query: Double?, reference: Double?, gridStep: Double) {
        let query = query.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let reference = reference.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.query = query
        self.reference = reference
        self.gridStep = gridStep
        limiting = [query, reference].compactMap { $0 }.max()
        gridFinerThanResolution = limiting.map { gridStep < $0 }
        guard let query, let reference else {
            status = .unknown
            return
        }
        let ratio = max(query, reference) / min(query, reference)
        status = ratio <= Self.similarRatio ? .similar : (reference > query ? .referenceCoarser : .queryCoarser)
    }
}
