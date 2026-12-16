import Foundation

/// One field of a ``QCProfile``: either declared by the user (free text, kept as
/// written) or explicitly unknown. Unknown is a state of its own, never an empty
/// string that reads like a value.
public enum QCProfileValue: Sendable, Hashable, Codable {
    case unknown
    case declared(String)

    /// `nil` or blank text is unknown; anything else is declared, trimmed.
    public init(_ text: String?) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self = trimmed.isEmpty ? .unknown : .declared(trimmed)
    }

    /// The declared text, or nil when unknown.
    public var text: String? {
        if case .declared(let text) = self { return text }
        return nil
    }

    /// The declared text, or "unknown" for display.
    public var label: String { text ?? "unknown" }

    private enum CodingKeys: String, CodingKey { case state, text }
    private enum State: String, Codable { case unknown, declared }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(State.self, forKey: .state) {
        case .unknown: self = .unknown
        case .declared: self = .declared(try c.decode(String.self, forKey: .text))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .unknown: try c.encode(State.unknown, forKey: .state)
        case .declared(let text):
            try c.encode(State.declared, forKey: .state)
            try c.encode(text, forKey: .text)
        }
    }
}

/// What a check-standard baseline is for: the measurement context a later run must
/// share for the comparison to mean anything. Every field is free text the user
/// declares (or leaves unknown); none is read from vendor metadata or checked
/// against it, because imported metadata is incomplete and differs by vendor.
///
/// The profile is recorded with the baseline and printed with every trend, so a
/// reader can see which technique, instrument, resolution and purpose the limits
/// were frozen for. It does not by itself make two runs comparable.
public struct QCProfile: Sendable, Hashable, Codable {
    /// For example "FTIR-ATR, diamond" or "Raman 785 nm".
    public var technique: QCProfileValue
    /// The user's own label for the instrument, for example "Lab A Nicolet".
    public var instrument: QCProfileValue
    /// Nominal resolution as the user states it, for example "4 cm-1".
    public var resolution: QCProfileValue
    /// What the check standard guards, for example "daily polystyrene check".
    public var purpose: QCProfileValue

    public init(
        technique: QCProfileValue = .unknown,
        instrument: QCProfileValue = .unknown,
        resolution: QCProfileValue = .unknown,
        purpose: QCProfileValue = .unknown
    ) {
        self.technique = technique
        self.instrument = instrument
        self.resolution = resolution
        self.purpose = purpose
    }

    /// Names of the fields still unknown, for the report.
    public var unknownFields: [String] {
        [("technique", technique), ("instrument", instrument), ("resolution", resolution), ("purpose", purpose)]
            .filter { $0.1 == .unknown }.map(\.0)
    }
}
