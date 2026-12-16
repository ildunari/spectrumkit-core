import Foundation

/// The plot's x axis: which unit it is drawn in, and each spectrum's x values
/// converted onto it.
///
/// Overlaid spectra in different x units (cm⁻¹, nm, µm) are converted point by point
/// onto one axis (`XAxisConversion`), so a band at 1000 cm⁻¹ and the same band at
/// 10 µm land in the same place. Points that have no value in the axis unit (an x of
/// zero or below converted between wavenumber and wavelength) are left out and
/// counted, so the plot can say so.
///
/// A converted spectrum whose range lies far from the data stored in the axis unit
/// (a luminescence spectrum at 500 nm is 20,000 cm⁻¹, beside FTIR data at
/// 4000–400 cm⁻¹) is not drawn at all (`liesFarOutside`): converting it would
/// stretch the axis until the other spectra are squeezed against one edge. The
/// notice names it, and selecting it puts the axis in its own unit.
public struct PlotXDisplay: Sendable, Equatable {
    /// The x values on the axis, with the y value of each point kept.
    public let x: [Double]
    public let y: [Double]
    /// The unit `x` is in.
    public let unit: XUnit
    /// Points that could not be converted and were left out.
    public let droppedCount: Int

    /// The axis unit for spectra stored in `units`: `preferred` (the focused
    /// spectrum's unit) when a plotted spectrum uses it, else the first spectrum's,
    /// else cm⁻¹ for an empty plot.
    public static func axisUnit(for units: [XUnit], preferred: XUnit? = nil) -> XUnit {
        if let preferred, units.contains(preferred) { return preferred }
        return units.first ?? .wavenumber
    }

    /// `x` and `y` with x converted from `source` to `axis`; nil when no point
    /// converts (nothing left to draw).
    public static func resolve(x: [Double], y: [Double], from source: XUnit, to axis: XUnit) -> PlotXDisplay? {
        guard source != axis else { return PlotXDisplay(x: x, y: y, unit: axis, droppedCount: 0) }
        var keptX: [Double] = []
        var keptY: [Double] = []
        keptX.reserveCapacity(x.count)
        keptY.reserveCapacity(y.count)
        for (value, intensity) in zip(x, y) {
            guard let converted = XAxisConversion.convert(value, from: source, to: axis) else { continue }
            keptX.append(converted)
            keptY.append(intensity)
        }
        guard !keptX.isEmpty else { return nil }
        return PlotXDisplay(x: keptX, y: keptY, unit: axis, droppedCount: x.count - keptX.count)
    }

    /// How far outside the axis-unit data a converted spectrum may start, as a share
    /// of that data's width, and still be drawn beside it. Adjacent ranges (NIR in nm
    /// next to mid-IR in cm⁻¹) stay together; distant ones are left out.
    public static let nearGapShare = 0.5
    /// How many times wider than the axis-unit data the axis may become to take in a
    /// converted spectrum. Mid-IR at 4000–400 cm⁻¹ with NIR at 800–2500 nm
    /// (4000–12,500 cm⁻¹) is about 3.4 times; FTIR data put on the axis of a
    /// 540–900 nm spectrum, through a NIR spectrum that touches both, would be
    /// dozens of times and squeeze the focused one against an edge.
    public static let maximumWidening = 4.0

    /// The x range covered by the spectra stored in the axis unit, from their
    /// `ranges`; nil when none is.
    public static func axisDataRange(_ ranges: [ClosedRange<Double>]) -> ClosedRange<Double>? {
        guard let low = ranges.map(\.lowerBound).min(), let high = ranges.map(\.upperBound).max() else { return nil }
        return low...high
    }

    /// Whether a spectrum converted onto the axis, covering `range` there, lies so far
    /// from `axisData` (the range of the spectra stored in the axis unit) that drawing
    /// both would squeeze one of them against an edge: the gap between the ranges is
    /// wider than `nearGapShare` of `axisData`'s width, or taking it in would make the
    /// axis more than `maximumWidening` times as wide. `drawn` is the range of the
    /// converted spectra already accepted, so two spectra on opposite sides cannot
    /// each pass while together they widen the axis past the limit. False when no
    /// spectrum is stored in the axis unit.
    public static func liesFarOutside(
        _ range: ClosedRange<Double>, axisData: ClosedRange<Double>?, drawn: ClosedRange<Double>? = nil
    ) -> Bool {
        guard let data = axisData else { return false }
        // Data at one x value (a single point) has no width; 5 % of its position
        // stands in, so a range just beside it is not "far". At x = 0 that is zero
        // too, and the candidate's own width (or 1) stands in.
        var width = data.upperBound - data.lowerBound
        if width <= 0 { width = 0.05 * max(abs(data.lowerBound), abs(data.upperBound)) }
        if width <= 0 { width = max(range.upperBound - range.lowerBound, 1) }
        let gap = max(range.lowerBound - data.upperBound, data.lowerBound - range.upperBound)
        if gap > nearGapShare * width { return true }
        let all = [range, data] + (drawn.map { [$0] } ?? [])
        let combined = all.map(\.upperBound).max()! - all.map(\.lowerBound).min()!
        return combined > maximumWidening * width
    }

    /// "Wavenumber (cm⁻¹)", "Wavelength (nm)", "Raman shift (cm⁻¹)" and so on.
    public static func axisTitle(for unit: XUnit) -> String {
        "\(unit.quantity) (\(unit.symbol))"
    }

    /// One line naming spectra drawn in another unit than they are stored in, any
    /// points left out, and spectra left out because they lie far outside the axis
    /// data; nil when every spectrum is stored in the axis unit. `converted` pairs
    /// each converted spectrum's name with its stored unit and the number of points
    /// dropped; `outside` names the spectra not drawn (`liesFarOutside`).
    public static func notice(
        converted: [(name: String, stored: XUnit, dropped: Int)], outside: [(name: String, stored: XUnit)] = [], axis: XUnit
    ) -> String? {
        var lines: [String] = []
        if !converted.isEmpty {
            let names = converted.map { "\($0.name) (\($0.stored.symbol))" }.joined(separator: ", ")
            var line = "Converted to \(axis.symbol): \(names)."
            let dropped = converted.filter { $0.dropped > 0 }
            if !dropped.isEmpty {
                let parts = dropped.map { "\($0.dropped) \($0.dropped == 1 ? "point" : "points") of \($0.name)" }
                line += " Hidden, with no value in \(axis.symbol): \(parts.joined(separator: ", "))."
            }
            lines.append(line)
        }
        if !outside.isEmpty {
            let names = outside.map { "\($0.name) (\($0.stored.symbol))" }.joined(separator: ", ")
            let pronoun = outside.count == 1 ? "it" : "one"
            lines.append("Not drawn, far outside the \(axis.symbol) range of the other spectra: \(names). "
                + "Select \(pronoun) alone to plot it on its own axis.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
}
