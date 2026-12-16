import Foundation

/// How the plot shows a processing preview whose result does not share the original
/// spectrum's axes, and the notice line that says so.
///
/// A preview is drawn dashed over the trace it would change, on the same axes. That
/// fails in three ways the plot handles here:
/// - The result's y values have no scale in common with the trace (a derivative or
///   SNV of an absorbance spectrum gives values with no unit). Drawn as stored, a
///   fourth derivative is a flat line at 0 under a spectrum that reaches 1. The
///   preview is scaled to span the trace's y range instead, and the notice says so.
/// - The result is in another y unit that converts (a Reference Correction to %T
///   on an Absorbance plot). It is drawn converted, and the notice names both units.
/// - The result is in an x unit the axis cannot show (Raman Shift from nm, a pixel
///   calibration). Nothing can be drawn, and the notice says to apply the step.
/// - The result's x values convert but land outside the spectrum's x range (a pixel
///   calibration to nm, shown on a Raman shift axis). It would be off screen, so it
///   is not drawn either, and the notice says so.
public enum PlotPreviewDisplay {
    /// Whether a preview gets its own scale: when its values could not be put in the
    /// trace's unit (`converts` false), or when the step makes values with no unit
    /// (`unitless`, ``ProcessingParameters/givesUnitlessValues``) even though both
    /// are stored as arbitrary intensity, as a derivative of raw counts is. A step
    /// that keeps the trace's scale (Scale, Normalize, a baseline) is never stretched,
    /// however small its result.
    public static func needsOwnScale(converts: Bool, unitless: Bool) -> Bool {
        !converts || unitless
    }

    /// `y` stretched and shifted so its 1st percentile lands on `target`'s lower bound
    /// and its 99th on the upper. Values beyond those are clamped to the bounds, so a
    /// few extreme points (the spike a 4th derivative makes at a spectrum's end) don't
    /// squash the rest into a thin band. Values that are all equal go to the middle.
    /// Non-finite values stay as they are.
    public static func fitted(_ y: [Double], onto target: ClosedRange<Double>) -> [Double] {
        let finite = y.filter(\.isFinite).sorted()
        guard let first = finite.first, let last = finite.last else { return y }
        // As many points left out at the top as at the bottom, so one spike at
        // either end is trimmed whatever the count.
        let trimmed = Int((trimmedFraction * Double(finite.count - 1)).rounded())
        var low = finite[trimmed], high = finite[finite.count - 1 - trimmed]
        // Mostly flat with a few outliers: the trimmed span is empty, so use all of it.
        if high <= low { (low, high) = (first, last) }
        guard high > low else {
            let middle = (target.lowerBound + target.upperBound) / 2
            return y.map { $0.isFinite ? middle : $0 }
        }
        let scale = (target.upperBound - target.lowerBound) / (high - low)
        return y.map { value in
            guard value.isFinite else { return value }
            return min(max(target.lowerBound + (value - low) * scale, target.lowerBound), target.upperBound)
        }
    }

    /// The share of points at each end of the value range that ``fitted(_:onto:)``
    /// leaves out when it picks the scale.
    static let trimmedFraction = 0.01

    /// What the notice says about previews, one entry per previewed spectrum.
    public enum Note: Sendable, Equatable {
        /// Drawn on its own scale over the trace.
        case scaled(name: String)
        /// Drawn converted from the result's unit to the trace's.
        case converted(name: String, from: YUnit, to: YUnit)
        /// Not drawn: its x unit has no conversion to the axis.
        case notDrawn(name: String, xUnit: XUnit)
        /// Not drawn: its x values, in `xUnit`, fall outside the trace's x range.
        case outsideRange(name: String, xUnit: XUnit)
    }

    /// One line for `notes`, or nil when there are none. `axis` is the x axis unit.
    public static func notice(for notes: [Note], axis: XUnit) -> String? {
        var scaled: [String] = []
        var converted: [String: [String]] = [:]
        var convertedOrder: [String] = []
        var notDrawn: [String: [String]] = [:]
        var notDrawnOrder: [String] = []
        var outside: [String: [String]] = [:]
        var outsideOrder: [String] = []
        for note in notes {
            switch note {
            case let .scaled(name):
                scaled.append(name)
            case let .converted(name, from, to):
                let key = "\(from.label) shown as \(to.label)"
                if converted[key] == nil { convertedOrder.append(key) }
                converted[key, default: []].append(name)
            case let .notDrawn(name, xUnit):
                let key = "\(xUnit.quantity) (\(xUnit.symbol))"
                if notDrawn[key] == nil { notDrawnOrder.append(key) }
                notDrawn[key, default: []].append(name)
            case let .outsideRange(name, xUnit):
                let key = "\(xUnit.quantity.lowercased()) (\(xUnit.symbol))"
                if outside[key] == nil { outsideOrder.append(key) }
                outside[key, default: []].append(name)
            }
        }
        var lines: [String] = []
        if !scaled.isEmpty {
            lines.append("Preview of \(list(scaled)) is stretched to fit over the spectrum, since its values have no scale in common with it. Apply to see its own values.")
        }
        for key in convertedOrder {
            lines.append("Preview of \(list(converted[key] ?? [])): the result is \(key).")
        }
        for key in notDrawnOrder {
            lines.append("Preview of \(list(notDrawn[key] ?? [])) not drawn: the result is in \(key), which this \(axis.quantity.lowercased()) axis can't show. Apply to see it; Undo goes back.")
        }
        for key in outsideOrder {
            lines.append("Preview of \(list(outside[key] ?? [])) not drawn: the result, in \(key), lands outside this spectrum's x range. Apply to see it; Undo goes back.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    private static func list(_ names: [String]) -> String {
        names.joined(separator: ", ")
    }
}

extension ProcessingParameters {
    /// Whether the step's result is a different quantity with no unit: a derivative
    /// (y per xⁿ) or SNV (standard deviations from the mean). Its preview has no
    /// scale in common with the spectrum it is drawn over (`PlotPreviewDisplay`).
    public var givesUnitlessValues: Bool {
        switch self {
        case .derivative, .snv: true
        default: false
        }
    }

    /// Whether this step's result is the same quantity as `other`'s: both SNV, or
    /// derivatives of the same order. Editing such a step changes the values within
    /// one scale, so its preview is not stretched over the plotted result.
    public func givesSameQuantity(as other: ProcessingParameters) -> Bool {
        switch (self, other) {
        case (.snv, .snv): true
        case let (.derivative(a), .derivative(b)): a.order == b.order
        default: false
        }
    }
}
