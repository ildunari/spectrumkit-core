import Foundation

// Markers a person set on a spectrum (`TraceMarker`), drawn on its samples in the
// panel, through the trace's display offset like the line itself.
extension PlotFigureBuilder {
    /// The trace's markers on its samples inside the window, or nil when it has
    /// none set. Always drawn when set: samples that would land closer than the
    /// marker's own size to the last one drawn are skipped instead
    /// (`PlotMarkerShape.thinned`), so a dense spectrum gets evenly spaced markers.
    func markerElement(_ trace: Trace, mapping: PlotMapping, transform: TraceTransform) -> FigureElement? {
        let style = trace.style
        guard let marker = style.visibleMarker else { return nil }
        let size = style.resolvedMarkerSize
        let count = min(trace.x.count, trace.y.count)
        let window = transform.dataXRange(in: mapping.viewport.x)
        // Kept a marker's width inside the frame's edges, so one half cut by the
        // clip still reads.
        let frame = mapping.frame
        let slack = size
        var centers: [PlotPoint] = []
        for index in MinMaxDecimator.visibleIndices(x: trace.x, count: count, xRange: window, order: trace.order) {
            let x = trace.x[index], y = trace.y[index]
            guard x.isFinite, y.isFinite else { continue }
            let point = mapping.viewPoint(transform.point(x: x, y: y))
            guard point.x >= frame.minX - slack, point.x <= frame.maxX + slack,
                  point.y >= frame.minY - slack, point.y <= frame.maxY + slack else { continue }
            centers.append(point)
        }
        // A gap of a marker's width between markers, never less than two points.
        let kept = PlotMarkerShape.thinned(centers, spacing: max(size * Self.markerSpacingFactor, 2))
        return PlotMarkerShape.element(marker, centers: kept, size: size, paint: FigurePaint(style.figureColor, opacity: trace.opacity))
    }

    /// Markers stand at least this many marker sizes apart.
    public static let markerSpacingFactor = 1.5
}
