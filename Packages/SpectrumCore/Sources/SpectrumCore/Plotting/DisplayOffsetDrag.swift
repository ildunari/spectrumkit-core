import Foundation

/// The maths of the plot's Arrange tool and the View menu's offset commands: a drag
/// on a trace moves its `DisplayOffset`, a Shift-drag scales its y, and Spread
/// Spectra Evenly steps each spectrum above the one before. All values are in the
/// plot's display units, as `DisplayOffset` is.
public enum DisplayOffsetDrag {
    /// How many points of vertical drag double (up) or halve (down) the y scale.
    public static let pointsPerDoubling = 80.0
    /// The y scale a Shift-drag stays within, so a trace never collapses or flips.
    public static let yScaleRange = 0.01...100.0

    /// `start` moved by a drag of (`dx`, `dy`) in data units.
    public static func moved(_ start: DisplayOffset, dx: Double, dy: Double) -> DisplayOffset {
        DisplayOffset(
            dx: start.dx + (dx.isFinite ? dx : 0),
            dy: start.dy + (dy.isFinite ? dy : 0),
            yScale: start.yScale,
            xUnit: start.xUnit,
            yUnit: start.yUnit
        )
    }

    /// The factor a Shift-drag of `upward` points (positive up) multiplies y by:
    /// 2 every ``pointsPerDoubling`` points up, ½ as far down.
    public static func scaleFactor(forUpwardDrag upward: Double) -> Double {
        guard upward.isFinite else { return 1 }
        return pow(2, upward / pointsPerDoubling)
    }

    /// `start` with its y scale multiplied by `factor` (the result kept inside
    /// ``yScaleRange``), keeping the data value `anchorY` where it is drawn now,
    /// so the spectrum's baseline stays put while its bands grow or shrink.
    public static func scaled(_ start: DisplayOffset, by factor: Double, anchorY: Double) -> DisplayOffset {
        guard factor.isFinite, factor > 0, anchorY.isFinite else { return start }
        let magnitude = min(max(abs(start.yScale) * factor, yScaleRange.lowerBound), yScaleRange.upperBound)
        let scale = start.yScale < 0 ? -magnitude : magnitude
        let anchorDrawn = anchorY * start.yScale + start.dy
        return DisplayOffset(
            dx: start.dx, dy: anchorDrawn - anchorY * scale, yScale: scale,
            xUnit: start.xUnit, yUnit: start.yUnit
        )
    }

    /// The y value a Shift-drag scales around: a spectrum's baseline, which is its
    /// lowest value, or its highest for transmittance, which dips from 100 %.
    public static func scaleAnchor(yRange: ClosedRange<Double>, dipsDown: Bool) -> Double {
        dipsDown ? yRange.upperBound : yRange.lowerBound
    }

    /// Spread Spectra Evenly: each spectrum's y shift set so they stand one above
    /// the next, in order, by 60 % of the tallest drawn span (as the Offset layout
    /// steps them); x shifts and y scales are kept. `spans` are the data y spans,
    /// `current` each spectrum's offset now (nil for none).
    public static func spread(spans: [Double], current: [DisplayOffset?]) -> [DisplayOffset] {
        let offsets = spans.indices.map { current.indices.contains($0) ? current[$0] ?? .identity : .identity }
        let drawn = zip(spans, offsets).map { span, offset in span.isFinite ? abs(span * offset.yScale) : 0 }
        let steps = PlotStacking.offsets(forYSpans: drawn, fraction: 0.6)
        return zip(offsets, steps).map { offset, step in
            DisplayOffset(dx: offset.dx, dy: step, yScale: offset.yScale, xUnit: offset.xUnit, yUnit: offset.yUnit)
        }
    }
}
