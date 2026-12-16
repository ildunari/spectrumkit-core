import Foundation

/// Converts between absorbance and percent transmittance: A = 2 − log₁₀(%T).
public enum YAxisConversion {
    /// %T values at or below zero have no absorbance; they are clamped to this floor,
    /// which corresponds to A = 6.
    public static let minimumTransmittancePercent = 1e-4

    public static func absorbance(fromTransmittancePercent percent: Double) -> Double {
        2 - log10(max(percent, minimumTransmittancePercent))
    }

    public static func transmittancePercent(fromAbsorbance absorbance: Double) -> Double {
        pow(10, 2 - absorbance)
    }

    /// Whether values in `from` can be shown in `to`. Only absorbance and %T convert
    /// into each other; arbitrary intensity, reflectance and Kubelka–Munk values have
    /// no defined relation to them.
    public static func canConvert(from: YUnit, to: YUnit) -> Bool {
        let related: Set<YUnit> = [.absorbance, .transmittancePercent]
        return from == to || (related.contains(from) && related.contains(to))
    }

    /// Converts a whole array, or returns nil when the units are not convertible.
    public static func convert(_ values: [Double], from: YUnit, to: YUnit) -> [Double]? {
        guard canConvert(from: from, to: to) else { return nil }
        switch (from, to) {
        case (.absorbance, .transmittancePercent):
            return values.map(transmittancePercent(fromAbsorbance:))
        case (.transmittancePercent, .absorbance):
            return values.map(absorbance(fromTransmittancePercent:))
        default:
            return values
        }
    }
}
