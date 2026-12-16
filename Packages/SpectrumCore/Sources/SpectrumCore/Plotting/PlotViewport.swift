import Foundation

/// The visible data window: which x and y values the plot area shows.
///
/// Zooming and panning produce new viewports; the spectra themselves never change.
public struct PlotViewport: Sendable, Hashable {
    public var x: ClosedRange<Double>
    public var y: ClosedRange<Double>

    /// Creates a viewport. A zero-width range (a flat trace, or a single point) is
    /// widened so the mapping never divides by zero, and a range too wide for its span
    /// to fit in a Double is narrowed so the span stays finite.
    public init(x: ClosedRange<Double>, y: ClosedRange<Double>) {
        self.x = Self.nonDegenerate(Self.finiteSpan(Self.nonDegenerate(x)))
        self.y = Self.nonDegenerate(Self.finiteSpan(Self.nonDegenerate(y)))
    }

    public var xSpan: Double { x.upperBound - x.lowerBound }
    public var ySpan: Double { y.upperBound - y.lowerBound }

    /// A viewport that shows the given data ranges with a margin above and below
    /// (`yPadding` is a fraction of the y span). The x range is shown edge to edge,
    /// as spectroscopy plots usually are.
    public static func fitting(x: ClosedRange<Double>, y: ClosedRange<Double>, yPadding: Double = 0.05) -> PlotViewport {
        let y = nonDegenerate(y)
        let pad = (y.upperBound - y.lowerBound) * yPadding
        // Values near the top of Double's range overflow when padded; show them unpadded.
        guard (y.lowerBound - pad).isFinite, (y.upperBound + pad).isFinite else { return PlotViewport(x: x, y: y) }
        return PlotViewport(x: x, y: (y.lowerBound - pad)...(y.upperBound + pad))
    }

    /// Zooms around a fixed data point, which stays at the same place on screen.
    /// A factor above 1 zooms in (the span shrinks by that factor); below 1 zooms out.
    public func zoomed(xFactor: Double = 1, yFactor: Double = 1, around anchor: PlotPoint) -> PlotViewport {
        PlotViewport(
            x: Self.scale(x, by: xFactor, around: anchor.x),
            y: Self.scale(y, by: yFactor, around: anchor.y)
        )
    }

    /// Moves the window by a distance in data units.
    public func panned(dx: Double, dy: Double = 0) -> PlotViewport {
        PlotViewport(
            x: (x.lowerBound + dx)...(x.upperBound + dx),
            y: (y.lowerBound + dy)...(y.upperBound + dy)
        )
    }

    /// Keeps the x window inside `limits` (normally the data's full x range) and no
    /// narrower than `minimumXSpan`, so zooming and panning cannot lose the spectrum.
    /// The y range is left alone: users may want room above a peak.
    public func clampingX(to limits: ClosedRange<Double>, minimumXSpan: Double) -> PlotViewport {
        let fullSpan = limits.upperBound - limits.lowerBound
        let span = min(max(xSpan, minimumXSpan), fullSpan)
        guard span > 0 else { return self }
        var lower = x.lowerBound + (xSpan - span) / 2
        lower = min(max(lower, limits.lowerBound), limits.upperBound - span)
        return PlotViewport(x: lower...(lower + span), y: y)
    }

    /// This window with the locked axes (`AxisLock.ranges`) put back: a nil range
    /// leaves that axis as it is. Applied after any zoom, pan or Show All Data, so
    /// a locked axis never moves.
    public func locking(x lockedX: ClosedRange<Double>?, y lockedY: ClosedRange<Double>?) -> PlotViewport {
        guard lockedX != nil || lockedY != nil else { return self }
        return PlotViewport(x: lockedX ?? x, y: lockedY ?? y)
    }

    private static func scale(_ range: ClosedRange<Double>, by factor: Double, around anchor: Double) -> ClosedRange<Double> {
        guard factor.isFinite, factor > 0, factor != 1 else { return range }
        let lower = anchor - (anchor - range.lowerBound) / factor
        let upper = anchor + (range.upperBound - anchor) / factor
        return lower...upper
    }

    /// Clamps both bounds to half of Double's range when `upper - lower` overflows
    /// (for example `-greatestFiniteMagnitude...greatestFiniteMagnitude`).
    static func finiteSpan(_ range: ClosedRange<Double>) -> ClosedRange<Double> {
        guard !(range.upperBound - range.lowerBound).isFinite else { return range }
        let limit = Double.greatestFiniteMagnitude / 2
        let lower = min(max(range.lowerBound, -limit), limit)
        let upper = max(min(range.upperBound, limit), lower)
        return lower...upper
    }

    static func nonDegenerate(_ range: ClosedRange<Double>) -> ClosedRange<Double> {
        guard range.upperBound - range.lowerBound <= 0 else { return range }
        let half = max(abs(range.lowerBound) * 0.01, 0.5)
        return (range.lowerBound - half)...(range.upperBound + half)
    }
}

/// Converts between data coordinates and view coordinates for one plot area.
public struct PlotMapping: Sendable, Hashable {
    public var viewport: PlotViewport
    /// The plot area in view coordinates (inside the axes).
    public var frame: PlotRect
    /// When true, x decreases from left to right: the FTIR convention for wavenumber.
    public var xReversed: Bool

    public init(viewport: PlotViewport, frame: PlotRect, xReversed: Bool) {
        self.viewport = viewport
        self.frame = frame
        self.xReversed = xReversed
    }

    /// Data units per view point along x. Always positive.
    public var xUnitsPerPoint: Double { viewport.xSpan / max(frame.width, .leastNonzeroMagnitude) }
    /// Data units per view point along y. Always positive.
    public var yUnitsPerPoint: Double { viewport.ySpan / max(frame.height, .leastNonzeroMagnitude) }

    public func viewX(_ x: Double) -> Double {
        let t = Self.fraction(x, in: viewport.x, span: viewport.xSpan)
        return frame.minX + (xReversed ? 1 - t : t) * frame.width
    }

    public func viewY(_ y: Double) -> Double {
        let t = Self.fraction(y, in: viewport.y, span: viewport.ySpan)
        return frame.maxY - t * frame.height
    }

    /// Where `value` sits in `range`, 0 at the lower bound and 1 at the upper. Falls back
    /// to dividing each term first when `value - lower` overflows near Double's limits.
    private static func fraction(_ value: Double, in range: ClosedRange<Double>, span: Double) -> Double {
        let t = (value - range.lowerBound) / span
        guard !t.isFinite, value.isFinite else { return t }
        return value / span - range.lowerBound / span
    }

    public func dataX(_ viewX: Double) -> Double {
        var t = (viewX - frame.minX) / frame.width
        if xReversed { t = 1 - t }
        return viewport.x.lowerBound + t * viewport.xSpan
    }

    public func dataY(_ viewY: Double) -> Double {
        let t = (frame.maxY - viewY) / frame.height
        return viewport.y.lowerBound + t * viewport.ySpan
    }

    public func viewPoint(_ point: PlotPoint) -> PlotPoint {
        PlotPoint(x: viewX(point.x), y: viewY(point.y))
    }

    public func dataPoint(_ point: PlotPoint) -> PlotPoint {
        PlotPoint(x: dataX(point.x), y: dataY(point.y))
    }

    /// The data window covered by a rectangle drawn in view space, such as a zoom box.
    public func viewport(for rect: PlotRect) -> PlotViewport {
        let x1 = dataX(rect.minX), x2 = dataX(rect.maxX)
        let y1 = dataY(rect.maxY), y2 = dataY(rect.minY)
        return PlotViewport(x: min(x1, x2)...max(x1, x2), y: min(y1, y2)...max(y1, y2))
    }

    /// Converts a drag distance in view points into the data-space pan that keeps the
    /// content under the pointer. Dragging right moves the content right.
    public func panDelta(viewDX: Double, viewDY: Double) -> (dx: Double, dy: Double) {
        let dx = viewDX * xUnitsPerPoint * (xReversed ? 1 : -1)
        let dy = viewDY * yUnitsPerPoint
        return (dx, dy)
    }
}

extension PlotViewport {
    /// A viewport `fraction` of the way from `start` to `end`, for animating a zoom
    /// step. Each axis's center moves linearly and its span changes geometrically,
    /// so zooming in or out reads as a steady speed instead of a fast start.
    public static func interpolated(from start: PlotViewport, to end: PlotViewport, fraction: Double) -> PlotViewport {
        let t = min(max(fraction, 0), 1)
        if t == 0 { return start }
        if t == 1 { return end }
        func blend(_ a: ClosedRange<Double>, _ b: ClosedRange<Double>) -> ClosedRange<Double> {
            let spanA = a.upperBound - a.lowerBound, spanB = b.upperBound - b.lowerBound
            // Halved before adding, so bounds near Double's limits don't overflow.
            let centerA = a.lowerBound / 2 + a.upperBound / 2, centerB = b.lowerBound / 2 + b.upperBound / 2
            let span = spanA > 0 && spanB > 0 ? spanA * pow(spanB / spanA, t) : spanA * (1 - t) + spanB * t
            let center = centerA * (1 - t) + centerB * t
            return (center - span / 2)...(center + span / 2)
        }
        return PlotViewport(x: blend(start.x, end.x), y: blend(start.y, end.y))
    }
}
