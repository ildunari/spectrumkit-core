import Foundation

/// Any JSON value, decoded without a schema so it can be written back unchanged.
///
/// The recipe library keeps a recipe (or a version's settings) it cannot decode as
/// one of these, because it came from a newer SpectrumKit or is damaged. Saving the
/// library writes it back as it was instead of dropping it.
public enum RawJSON: Sendable, Hashable, Codable {
    case null
    case bool(Bool)
    case integer(Int64)
    /// A whole number above `Int64.max`, kept exactly rather than rounded.
    case unsignedInteger(UInt64)
    case number(Double)
    case string(String)
    case array([RawJSON])
    case object([String: RawJSON])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(UInt64.self) {
            self = .unsignedInteger(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([RawJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: RawJSON].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .integer(value): try container.encode(value)
        case let .unsignedInteger(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }

    /// The member named `key` of an object, or nil.
    public subscript(key: String) -> RawJSON? {
        if case let .object(members) = self { return members[key] }
        return nil
    }

    public var stringValue: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    /// A whole number, written either way JSON allows (`3` or `3.0`).
    public var intValue: Int? {
        switch self {
        case let .integer(value): Int(exactly: value)
        case let .unsignedInteger(value): Int(exactly: value)
        case let .number(value): Int(exactly: value)
        default: nil
        }
    }

    public var arrayValue: [RawJSON]? {
        if case let .array(value) = self { return value }
        return nil
    }
}
