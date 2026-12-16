import Foundation

/// One measured spectrum: paired x and y values plus the units they are in.
///
/// The arrays are kept exactly as imported. Processing steps (baseline,
/// normalization, smoothing) will produce derived spectra rather than editing
/// these values, so the original measurement is always recoverable.
public struct Spectrum: Sendable, Hashable, Identifiable {
    public let id: UUID
    public var name: String
    public let xValues: [Double]
    public let yValues: [Double]
    public let xUnit: XUnit
    public let yUnit: YUnit

    public init(
        id: UUID = UUID(),
        name: String,
        xValues: [Double],
        yValues: [Double],
        xUnit: XUnit = .wavenumber,
        yUnit: YUnit = .absorbance
    ) throws(SpectrumError) {
        guard !xValues.isEmpty else { throw .empty }
        guard xValues.count == yValues.count else {
            throw .mismatchedLengths(x: xValues.count, y: yValues.count)
        }
        guard xValues.allSatisfy(\.isFinite) else { throw .nonFiniteValues(axis: .x) }
        guard yValues.allSatisfy(\.isFinite) else { throw .nonFiniteValues(axis: .y) }

        self.id = id
        self.name = name
        self.xValues = xValues
        self.yValues = yValues
        self.xUnit = xUnit
        self.yUnit = yUnit
    }

    public var pointCount: Int { xValues.count }

    /// Lowest and highest x value, regardless of the order the points were stored in.
    /// FTIR exports often run from high to low wavenumber.
    public var xRange: ClosedRange<Double> {
        // The initializer guarantees at least one finite point.
        xValues.min()!...xValues.max()!
    }

    public var yRange: ClosedRange<Double> {
        yValues.min()!...yValues.max()!
    }
}

// MARK: - Coding

extension Spectrum: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, name, xValues, yValues, xUnit, yUnit
    }

    /// Decoding goes through the validating initializer, so a damaged or hand-edited
    /// project file cannot produce a spectrum with mismatched or non-finite arrays.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        do {
            try self.init(
                id: try container.decode(UUID.self, forKey: .id),
                name: try container.decode(String.self, forKey: .name),
                xValues: try container.decode([Double].self, forKey: .xValues),
                yValues: try container.decode([Double].self, forKey: .yValues),
                xUnit: try container.decode(XUnit.self, forKey: .xUnit),
                yUnit: try container.decode(YUnit.self, forKey: .yUnit)
            )
        } catch let error as SpectrumError {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Invalid spectrum: \(error)",
                underlyingError: error
            ))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(xValues, forKey: .xValues)
        try container.encode(yValues, forKey: .yValues)
        try container.encode(xUnit, forKey: .xUnit)
        try container.encode(yUnit, forKey: .yUnit)
    }
}

public enum SpectrumError: Error, Equatable, Sendable {
    case empty
    case mismatchedLengths(x: Int, y: Int)
    case nonFiniteValues(axis: Axis)

    public enum Axis: Sendable { case x, y }
}

extension Spectrum {
    /// This spectrum under another id. The values were checked when `self` was made.
    func withID(_ newID: UUID) -> Spectrum {
        Spectrum(id: newID, copying: self)
    }

    private init(id: UUID, copying other: Spectrum) {
        self.id = id
        name = other.name
        xValues = other.xValues
        yValues = other.yValues
        xUnit = other.xUnit
        yUnit = other.yUnit
    }
}
