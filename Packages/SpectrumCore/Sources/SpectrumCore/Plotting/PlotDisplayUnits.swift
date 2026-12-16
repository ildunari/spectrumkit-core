import Foundation

/// A spectrum's y values as the plot shows them, and the unit they are really in.
///
/// The window asks for absorbance or %T. A spectrum whose unit cannot be converted
/// (arbitrary intensity), or whose converted values a `Double` cannot hold (%T from
/// A ≈ −1000 is 10¹⁰⁰²), is shown as stored, in its own unit, so the plot never
/// labels raw numbers with a unit they are not in and never fits a view to infinity.
public struct PlotYDisplay: Sendable, Equatable {
    /// Why a spectrum is not shown in the requested unit.
    public enum Issue: Sendable, Equatable {
        /// The stored unit has no defined relation to the requested one.
        case notConvertible
        /// Converting gave values too large for a `Double`.
        case outOfRange
    }

    /// Finite values to draw.
    public let values: [Double]
    /// The unit `values` are in: the requested one, or the stored one when `issue` is set.
    public let unit: YUnit
    public let issue: Issue?

    public init(values: [Double], unit: YUnit, issue: Issue?) {
        self.values = values
        self.unit = unit
        self.issue = issue
    }

    /// Converts `values` from `source` to `requested` when that is defined and finite.
    public static func resolve(_ values: [Double], from source: YUnit, requested: YUnit) -> PlotYDisplay {
        guard source != requested else { return PlotYDisplay(values: values, unit: source, issue: nil) }
        guard let converted = YAxisConversion.convert(values, from: source, to: requested) else {
            return PlotYDisplay(values: values, unit: source, issue: .notConvertible)
        }
        guard converted.allSatisfy(\.isFinite) else {
            return PlotYDisplay(values: values, unit: source, issue: .outOfRange)
        }
        return PlotYDisplay(values: converted, unit: requested, issue: nil)
    }

    /// A spectrum, or a preview, the plot could not show in the requested unit.
    public struct Note: Sendable, Equatable {
        public let name: String
        public let issue: Issue

        public init(name: String, issue: Issue) {
            self.name = name
            self.issue = issue
        }
    }

    /// One line explaining `notes`, or nil when there is nothing to say. `shownUnits`
    /// are the units every plotted trace is really in. Absorbance is the plot's default
    /// rather than a choice, so under it data with no absorbance scale is only left
    /// unmentioned when every trace shares one unit, which the axis title then names;
    /// mixed with absorbance traces it is explained.
    public static func notice(for notes: [Note], requested: YUnit, shownUnits: [YUnit]) -> String? {
        func names(_ issue: Issue) -> String {
            notes.filter { $0.issue == issue }.map(\.name).joined(separator: ", ")
        }
        var lines: [String] = []
        let overflowed = names(.outOfRange)
        if !overflowed.isEmpty {
            lines.append("\(overflowed): too large to show as \(requested.label), so shown as stored.")
        }
        let unconvertible = names(.notConvertible)
        if !unconvertible.isEmpty, requested != .absorbance || Set(shownUnits).count > 1 {
            lines.append("\(unconvertible): no conversion to \(requested.label), so shown as stored.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// The y axis title for traces shown in `units`: the shared unit's label, the
    /// requested unit's when nothing is plotted, or "Intensity (mixed units)" when the
    /// traces are in different units and no single scale is honest.
    public static func axisTitle(for units: [YUnit], requested: YUnit) -> String {
        let distinct = Set(units)
        if distinct.count > 1 { return "Intensity (mixed units)" }
        return (distinct.first ?? requested).label
    }
}
