import Foundation

/// Editable fitting inputs, separate from the last completed scientific result.
/// Keyed by entry ID so spectrum-ID repair cannot change the draft's owner.
public struct FitDraft: Sendable, Hashable, Codable {
    public static let currentFormatVersion = 1
    public var entryID: UUID
    public var range: ClosedRange<Double>?
    public var components: [FitComponent]
    public var baseline: FitBaseline
    public var lastBaseline: FitBaselineResult?
    public var xUnit: XUnit?
    /// Unit in which component heights and baseline values were established.
    /// Nil for legacy drafts, whose original y unit is unknown.
    public var yUnit: YUnit?
    /// Input on which the draft coordinates were established. In particular, an
    /// unknown-unit legacy draft cannot be reinterpreted after processing changes.
    public var inputRevision: EffectiveRevision?

    public init(entryID: UUID, range: ClosedRange<Double>? = nil, components: [FitComponent] = [],
                baseline: FitBaseline = .linear, lastBaseline: FitBaselineResult? = nil,
                xUnit: XUnit? = nil, yUnit: YUnit? = nil, inputRevision: EffectiveRevision? = nil) {
        self.entryID = entryID
        self.range = range
        self.components = components
        self.baseline = baseline
        self.lastBaseline = lastBaseline
        self.xUnit = xUnit
        self.yUnit = yUnit
        self.inputRevision = inputRevision
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, entryID, range, components, baseline, lastBaseline, xUnit, yUnit, inputRevision
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .formatVersion)
        guard version == Self.currentFormatVersion else {
            throw DecodingError.dataCorruptedError(forKey: .formatVersion, in: c,
                debugDescription: "Unsupported fit draft format \(version); update SpectrumKit to preserve this draft.")
        }
        entryID = try c.decode(UUID.self, forKey: .entryID)
        range = try c.decodeIfPresent(ClosedRange<Double>.self, forKey: .range)
        components = try c.decode([FitComponent].self, forKey: .components)
        baseline = try c.decode(FitBaseline.self, forKey: .baseline)
        lastBaseline = try c.decodeIfPresent(FitBaselineResult.self, forKey: .lastBaseline)
        xUnit = try c.decodeIfPresent(XUnit.self, forKey: .xUnit)
        yUnit = try c.decodeIfPresent(YUnit.self, forKey: .yUnit)
        inputRevision = try c.decodeIfPresent(EffectiveRevision.self, forKey: .inputRevision)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentFormatVersion, forKey: .formatVersion)
        try c.encode(entryID, forKey: .entryID)
        try c.encodeIfPresent(range, forKey: .range)
        try c.encode(components, forKey: .components)
        try c.encode(baseline, forKey: .baseline)
        try c.encodeIfPresent(lastBaseline, forKey: .lastBaseline)
        try c.encodeIfPresent(xUnit, forKey: .xUnit)
        try c.encodeIfPresent(yUnit, forKey: .yUnit)
        try c.encodeIfPresent(inputRevision, forKey: .inputRevision)
    }
}
