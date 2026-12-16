import Foundation

// The band-rule catalog (D09, docs/data-model.md "Band rules"): one rule per
// functional group, each listing the IR bands that group is expected to show and
// the sources those ranges come from. The catalog ships as JSON so it can be
// reviewed and extended without touching code. The scoring that turns picked peaks
// into tentative assignments is in BandRuleScorer.swift and documented in SCORING.md.

/// A whole rule catalog as stored in JSON.
public struct BandRuleCatalog: Sendable, Hashable, Codable {
    /// Version of the JSON layout. A catalog with a newer version than
    /// ``BandRuleCatalog/supportedFormatVersion`` is rejected rather than guessed at.
    public var formatVersion: Int
    /// Version of the rule content, for showing which catalog produced an assignment.
    public var catalogVersion: String
    /// Whether a chemist has reviewed the ranges and the licensing of the sources.
    /// The first catalog is a draft (D10: "reference and redistribution review still required").
    public var reviewStatus: String
    /// Every source a rule may cite, by id.
    public var sources: [BandRuleSource]
    public var rules: [BandRule]

    public static let supportedFormatVersion = 1

    public init(
        formatVersion: Int = BandRuleCatalog.supportedFormatVersion,
        catalogVersion: String,
        reviewStatus: String,
        sources: [BandRuleSource],
        rules: [BandRule]
    ) {
        self.formatVersion = formatVersion
        self.catalogVersion = catalogVersion
        self.reviewStatus = reviewStatus
        self.sources = sources
        self.rules = rules
    }

    public func rule(id: String) -> BandRule? {
        rules.first { $0.id == id }
    }

    public func source(id: String) -> BandRuleSource? {
        sources.first { $0.id == id }
    }
}

/// A book or paper that band ranges are taken from.
public struct BandRuleSource: Sendable, Hashable, Codable, Identifiable {
    /// Short id that rules cite, such as "silverstein2014".
    public var id: String
    /// Full citation as it would appear in a reference list.
    public var citation: String
    public var doi: String?

    public init(id: String, citation: String, doi: String? = nil) {
        self.id = id
        self.citation = citation
        self.doi = doi
    }
}

/// One functional group and the bands it is expected to show.
public struct BandRule: Sendable, Hashable, Codable, Identifiable {
    /// Stable id stored in ``BandAssignment/ruleID``; never reuse one for a different group.
    public var id: String
    /// Name shown on labels and in the band report, such as "Ester C=O".
    public var group: String
    /// Rough family used to group rows in the Labels pane ("carbonyl", "nitrogen", ...).
    public var category: String
    /// SMARTS pattern for the group, so RDKit can highlight its atoms in a structure (D18).
    public var smarts: String
    public var bands: [ExpectedBand]
    /// Rules that explain the same primary band differently, such as ketone vs ester
    /// C=O. When both match the same peak, the weaker one is marked ambiguous.
    public var conflicts: [String]
    public var references: [BandRuleReference]
    public var notes: String?
    /// How likely the group is in a typical sample before its bands are looked at,
    /// from 0 to 1. Omitted means ``BandScoringOptions/prior``. Set lower for groups
    /// that are rare in the samples this app is used on (nitro, azide, thiol), so a
    /// chance pair of fingerprint peaks does not make them look likely.
    public var prior: Double?

    public init(
        id: String,
        group: String,
        category: String,
        smarts: String,
        bands: [ExpectedBand],
        conflicts: [String] = [],
        references: [BandRuleReference],
        notes: String? = nil,
        prior: Double? = nil
    ) {
        self.id = id
        self.group = group
        self.category = category
        self.smarts = smarts
        self.bands = bands
        self.conflicts = conflicts
        self.references = references
        self.notes = notes
        self.prior = prior
    }

    public var primaryBands: [ExpectedBand] { bands.filter { $0.role == .primary } }
    public var supportingBands: [ExpectedBand] { bands.filter { $0.role == .supporting } }
}

/// A citation of one source, with where in it the ranges are.
public struct BandRuleReference: Sendable, Hashable, Codable {
    /// Id of a ``BandRuleSource`` in the same catalog.
    public var source: String
    /// Chapter, section or table, such as "Ch. 2, esters".
    public var locator: String?

    public init(source: String, locator: String? = nil) {
        self.source = source
        self.locator = locator
    }
}

/// One band a rule expects to see.
public struct ExpectedBand: Sendable, Hashable, Codable {
    public enum Role: String, Sendable, Hashable, Codable {
        /// Must be present for the rule to match at all.
        case primary
        /// Raises confidence when present; its absence lowers it.
        case supporting
    }

    /// How strong the band usually is relative to the strongest band in a spectrum.
    public enum Strength: String, Sendable, Hashable, Codable {
        case strong, medium, weak
        /// Strength depends on the molecule; any strength is accepted.
        case variable
    }

    /// How wide the band usually is.
    public enum Width: String, Sendable, Hashable, Codable {
        case sharp, broad
        /// Width is not part of the evidence.
        case any
    }

    public var role: Role
    /// Expected wavenumber range in cm⁻¹, low to high.
    public var range: ClosedRange<Double>
    /// What vibration this is, such as "C=O stretch".
    public var label: String
    public var strength: Strength
    public var width: Width
    /// How much this band counts toward confidence. Defaults to 1 for primary bands
    /// and 0.5 for supporting ones.
    public var weight: Double

    public init(
        role: Role,
        range: ClosedRange<Double>,
        label: String,
        strength: Strength = .variable,
        width: Width = .any,
        weight: Double? = nil
    ) {
        self.role = role
        self.range = range
        self.label = label
        self.strength = strength
        self.width = width
        self.weight = weight ?? (role == .primary ? 1 : 0.5)
    }

    private enum CodingKeys: String, CodingKey {
        case role, range, label, strength, width, weight
    }

    /// `range` is stored as a two-number array `[low, high]`, which reads better in
    /// the hand-edited catalog than Swift's default `ClosedRange` coding.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let role = try c.decode(Role.self, forKey: .role)
        let bounds = try c.decode([Double].self, forKey: .range)
        guard bounds.count == 2, bounds.allSatisfy(\.isFinite), bounds[0] <= bounds[1] else {
            throw DecodingError.dataCorruptedError(
                forKey: .range, in: c,
                debugDescription: "A band range must be [low, high] in cm⁻¹ with low ≤ high, got \(bounds)"
            )
        }
        self.init(
            role: role,
            range: bounds[0]...bounds[1],
            label: try c.decode(String.self, forKey: .label),
            strength: try c.decodeIfPresent(Strength.self, forKey: .strength) ?? .variable,
            width: try c.decodeIfPresent(Width.self, forKey: .width) ?? .any,
            weight: try c.decodeIfPresent(Double.self, forKey: .weight)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(role, forKey: .role)
        try c.encode([range.lowerBound, range.upperBound], forKey: .range)
        try c.encode(label, forKey: .label)
        try c.encode(strength, forKey: .strength)
        try c.encode(width, forKey: .width)
        try c.encode(weight, forKey: .weight)
    }
}
