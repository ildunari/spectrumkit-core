import Foundation

/// How one entry of ``FitComponent/bounds`` is stored.
///
/// A bound with both edges finite is written as `[lower, upper]`, the shape
/// `ClosedRange<Double>` has always used, so files with ordinary bounds are unchanged.
/// A one-sided bound (the Bounds editor's blank edge is ±∞) cannot go into JSON as a
/// number, so it is written as `{"lower": x}` or `{"upper": y}`, with the open edge
/// left out; `{}` is a bound open at both ends.
struct PersistedFitBound: Codable {
    var range: ClosedRange<Double>

    init(_ range: ClosedRange<Double>) {
        self.range = range
    }

    private enum CodingKeys: String, CodingKey {
        case lower, upper
    }

    init(from decoder: any Decoder) throws {
        let lower: Double
        let upper: Double
        if var pair = try? decoder.unkeyedContainer() {
            lower = try pair.decode(Double.self)
            upper = try pair.decode(Double.self)
        } else {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            lower = try c.decodeIfPresent(Double.self, forKey: .lower) ?? -.infinity
            upper = try c.decodeIfPresent(Double.self, forKey: .upper) ?? .infinity
        }
        guard lower <= upper else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Fit bound lower edge \(lower) is above upper edge \(upper)."
            ))
        }
        range = lower...upper
    }

    func encode(to encoder: any Encoder) throws {
        if range.lowerBound.isFinite && range.upperBound.isFinite {
            var pair = encoder.unkeyedContainer()
            try pair.encode(range.lowerBound)
            try pair.encode(range.upperBound)
        } else {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if range.lowerBound.isFinite { try c.encode(range.lowerBound, forKey: .lower) }
            if range.upperBound.isFinite { try c.encode(range.upperBound, forKey: .upper) }
        }
    }
}
