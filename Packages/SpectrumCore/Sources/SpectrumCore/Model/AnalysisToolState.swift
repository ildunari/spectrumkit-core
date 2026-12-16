import Foundation

/// Editable measurement coordinates, never calculated areas, peaks or readouts.
/// Each value retains its original unit, so merely changing the plot's display
/// unit does not rewrite the document or accumulate round-trip conversion error.
public struct AnalysisToolState: Sendable, Hashable, Codable {
    public static let currentFormatVersion = 1

    public struct Range: Sendable, Hashable, Codable {
        public var bounds: ClosedRange<Double>
        public var unit: XUnit

        public init(_ bounds: ClosedRange<Double>, unit: XUnit) {
            self.bounds = bounds
            self.unit = unit
        }
    }

    public struct Cursor: Sendable, Hashable, Codable, Identifiable {
        public var id: Int
        public var x: Double
        public var unit: XUnit

        public init(id: Int, x: Double, unit: XUnit) {
            self.id = id
            self.x = x
            self.unit = unit
        }
    }

    public var range: Range?
    public var cursors: [Cursor]
    /// Never reuse a removed cursor's ID. Clear All explicitly resets this to 1.
    public var nextCursorID: Int

    public init(range: Range? = nil, cursors: [Cursor] = [], nextCursorID: Int = 1) {
        self.range = range
        self.cursors = cursors
        self.nextCursorID = nextCursorID
    }

    /// The historical, untouched state is represented by an absent optional field.
    public var isEmpty: Bool { range == nil && cursors.isEmpty && nextCursorID == 1 }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, range, cursors, nextCursorID
    }

    private var isValid: Bool {
        let validRange = range.map { $0.bounds.lowerBound.isFinite && $0.bounds.upperBound.isFinite
            && $0.bounds.lowerBound < $0.bounds.upperBound } ?? true
        return validRange && nextCursorID > 0 && nextCursorID < Int.max
            && cursors.allSatisfy { $0.id > 0 && $0.id < nextCursorID && $0.x.isFinite }
            && Set(cursors.map(\.id)).count == cursors.count
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .formatVersion)
        guard version == Self.currentFormatVersion else {
            throw DecodingError.dataCorruptedError(forKey: .formatVersion, in: c,
                debugDescription: "Unsupported analysis tool state version \(version).")
        }
        range = try c.decodeIfPresent(Range.self, forKey: .range)
        cursors = try c.decode([Cursor].self, forKey: .cursors)
        nextCursorID = try c.decode(Int.self, forKey: .nextCursorID)
        guard isValid else {
            throw DecodingError.dataCorruptedError(forKey: .cursors, in: c,
                debugDescription: "Analysis coordinates must be finite and cursor IDs unique, positive and below nextCursorID.")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        guard isValid else {
            throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath,
                debugDescription: "Invalid analysis coordinates or cursor identities."))
        }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentFormatVersion, forKey: .formatVersion)
        try c.encodeIfPresent(range, forKey: .range)
        try c.encode(cursors, forKey: .cursors)
        try c.encode(nextCursorID, forKey: .nextCursorID)
    }
}
