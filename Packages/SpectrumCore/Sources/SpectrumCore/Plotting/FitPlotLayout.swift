import Foundation

/// Placement and scaling the plot's fit layer uses, shared by the on-screen layer
/// (`PlotFitLayer`) and figure export (`PlotFigureBuilder.FitLayer`), so the two
/// put the C1, C2 … badges and the residual strip in the same places.
///
/// Works in view coordinates, `y` growing downward.
public enum FitPlotLayout {
    public struct Badge: Sendable, Hashable {
        /// The component's index; its label is this plus one.
        public var number: Int
        public var rect: PlotRect

        public init(number: Int, rect: PlotRect) {
            self.number = number
            self.rect = rect
        }
    }

    /// Height of a badge, and its width for a one- or two-digit number, for the
    /// caption2 bold label at the default text size; `scale` grows them with the
    /// text size. Sizes rather than measured text, so the badges can be placed
    /// without drawing.
    public static let badgeHeight = 15.0
    public static func badgeWidth(number: Int) -> Double { number < 9 ? 20 : 26 }
    /// Gap between a component's top and its badge.
    public static let badgeGap = 9.0

    /// A component's short label, "C1" for the first. Band badges use letters and
    /// peak numbers plain numbers, so the sets of markers never read as the same.
    public static func badgeLabel(number: Int) -> String { "C\(number)" }

    /// A fit value in the plot's unit; nil where it has no value there (A ≤ … for %T).
    public static func display(_ value: Double, from fitUnit: YUnit, to displayUnit: YUnit) -> Double? {
        guard fitUnit != displayUnit, YAxisConversion.canConvert(from: fitUnit, to: displayUnit) else { return value }
        let converted = YAxisConversion.convert([value], from: fitUnit, to: displayUnit)?.first
        return converted.flatMap { $0.isFinite ? $0 : nil }
    }

    /// Each component's badge: above its top (below for a dip), inside the plot
    /// frame, and moved past badges already placed: away from the curve while that
    /// stays inside the frame, else the other way.
    public static func badges(
        components: [FitComponent], baseline: FitBaselineResult?, fitUnit: YUnit, displayUnit: YUnit,
        mapping: PlotMapping, shift: Double, scale: Double = 1
    ) -> [Badge] {
        badges(components: components, baseline: baseline, fitUnit: fitUnit, displayUnit: displayUnit, mapping: mapping, transform: TraceTransform(dy: shift), scale: scale)
    }

    /// ``badges(components:baseline:fitUnit:displayUnit:mapping:shift:scale:)`` for a
    /// trace drawn through `transform` (display offset and arrangement step).
    public static func badges(
        components: [FitComponent], baseline: FitBaselineResult?, fitUnit: YUnit, displayUnit: YUnit,
        mapping: PlotMapping, transform: TraceTransform, scale: Double = 1
    ) -> [Badge] {
        let frame = mapping.frame
        var placed: [Badge] = []
        for (number, component) in components.enumerated() {
            guard let center = component.values[.center], mapping.viewport.x.contains(transform.x(center)),
                  let amplitude = component.values[.height] else { continue }
            let base = baseline?.value(at: center) ?? 0
            guard let top = display(base + amplitude, from: fitUnit, to: displayUnit),
                  let bottom = display(base, from: fitUnit, to: displayUnit) else { continue }
            let tip = mapping.viewPoint(transform.point(x: center, y: top))
            let up = mapping.viewY(transform.y(bottom)) >= tip.y
            let width = badgeWidth(number: number) * scale, height = badgeHeight * scale
            var rect = PlotRect(x: tip.x - width / 2, y: up ? tip.y - height - badgeGap : tip.y + badgeGap, width: width, height: height)
            rect.x = min(max(rect.minX, frame.minX + 2), frame.maxX - rect.width - 2)
            rect.y = min(max(rect.minY, frame.minY + 2), frame.maxY - rect.height - 2)
            rect.y = freeY(for: rect, away: up ? -1 : 1, in: frame, avoiding: placed.map(\.rect))
            placed.append(Badge(number: number, rect: rect))
        }
        return placed
    }

    /// The nearest top edge, stepping one badge at a time from `rect` in direction
    /// `away` (-1 up) and then the other way, where the badge is inside `frame` and
    /// clear of `others`. Keeps `rect`'s place when no step is free.
    static func freeY(for rect: PlotRect, away: Double, in frame: PlotRect, avoiding others: [PlotRect]) -> Double {
        let step = rect.height + 2
        let lowest = frame.minY + 2, highest = frame.maxY - rect.height - 2
        for direction in [away, -away] {
            var candidate = rect
            while candidate.minY >= lowest - 1e-9, candidate.minY <= highest + 1e-9 {
                if !others.contains(where: { intersects($0, candidate, margin: 1) }) { return candidate.minY }
                candidate.y += direction * step
            }
        }
        return rect.minY
    }

    /// 1 when the residual fits its strip, else the largest of 0.5, 0.2, 0.1, 0.05 …
    /// that makes it fit, so the label stays a round number.
    public static func residualFactor(largest: Double, room: Double) -> Double {
        guard largest > room, largest > 0 else { return 1 }
        var factor = 1.0
        let steps = [0.5, 0.2, 0.1]
        var decade = 1.0
        while true {
            for step in steps {
                factor = step * decade
                if largest * factor <= room { return factor }
            }
            decade /= 10
            if decade < 1e-6 { return factor }
        }
    }

    /// Half the height of the residual strip in a panel `frameHeight` tall, and the
    /// zero line's distance above the panel's bottom edge.
    public static func residualStrip(frameHeight: Double) -> (half: Double, zeroInset: Double) {
        let half = min(frameHeight * 0.08, 30)
        return (half, half + 4)
    }

    /// True when `a`, grown by `margin` on every side, overlaps `b`.
    static func intersects(_ a: PlotRect, _ b: PlotRect, margin: Double) -> Bool {
        a.minX - margin < b.maxX && b.minX < a.maxX + margin && a.minY - margin < b.maxY && b.minY < a.maxY + margin
    }
}
