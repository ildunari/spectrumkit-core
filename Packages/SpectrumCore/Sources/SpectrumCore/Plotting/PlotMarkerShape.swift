import Foundation

/// The symbol a spectrum sets for its samples (`TraceMarker`), as figure paths. The
/// screen and every export draw markers from these, so a square in a PDF is the
/// square on screen. Unlike the sample dots (`PlotSamplePoints`), a marker that is
/// set is always drawn; where samples crowd closer than a marker's size, only one
/// per marker width is kept (``thinned(_:spacing:)``), so a dense spectrum shows
/// evenly spaced markers rather than a solid band.
public enum PlotMarkerShape {
    /// The outline of a filled marker `size` points across, centered on `center`
    /// (circle, square, triangle, diamond); empty for a cross and for none.
    public static func outline(_ marker: TraceMarker, center: PlotPoint, size: Double) -> [PlotPoint] {
        let r = size / 2
        let c = center
        switch marker {
        case .none, .cross:
            return []
        case .circle:
            return (0..<16).map { step in
                let angle = Double(step) * .pi / 8
                return PlotPoint(x: c.x + r * cos(angle), y: c.y + r * sin(angle))
            }
        case .square:
            // A little smaller than the circle, so the two read as the same size.
            let h = r * 0.89
            return [PlotPoint(x: c.x - h, y: c.y - h), PlotPoint(x: c.x + h, y: c.y - h), PlotPoint(x: c.x + h, y: c.y + h), PlotPoint(x: c.x - h, y: c.y + h)]
        case .triangle:
            // Pointing up, its centroid on the sample.
            let h = r * 1.15
            return [PlotPoint(x: c.x, y: c.y - h), PlotPoint(x: c.x + h * 0.866, y: c.y + h * 0.5), PlotPoint(x: c.x - h * 0.866, y: c.y + h * 0.5)]
        case .diamond:
            let h = r * 1.12
            return [PlotPoint(x: c.x, y: c.y - h), PlotPoint(x: c.x + h * 0.8, y: c.y), PlotPoint(x: c.x, y: c.y + h), PlotPoint(x: c.x - h * 0.8, y: c.y)]
        }
    }

    /// The stroke width of a cross `size` points across.
    public static func crossLineWidth(size: Double) -> Double { max(1, size / 4.5) }

    /// Markers at each of `centers` (view coordinates) as one element: a fill for
    /// solid shapes, a stroke for a cross (×); nil for none or no centers.
    public static func element(_ marker: TraceMarker, centers: [PlotPoint], size: Double, paint: FigurePaint) -> FigureElement? {
        guard marker.isVisible, !centers.isEmpty, size > 0 else { return nil }
        if marker == .cross {
            let r = size / 2 * 0.8
            var path = FigurePath()
            for c in centers {
                path.addLine(from: PlotPoint(x: c.x - r, y: c.y - r), to: PlotPoint(x: c.x + r, y: c.y + r))
                path.addLine(from: PlotPoint(x: c.x - r, y: c.y + r), to: PlotPoint(x: c.x + r, y: c.y - r))
            }
            return .stroke(path, paint, FigureStroke(width: crossLineWidth(size: size), isRound: true))
        }
        return .fill(FigurePath(subpaths: centers.map { outline(marker, center: $0, size: size) }, isClosed: true), paint)
    }

    /// `points` (view coordinates, in sample order) keeping the first and then each
    /// one at least `spacing` from the last one kept, so markers never pile up.
    public static func thinned(_ points: [PlotPoint], spacing: Double) -> [PlotPoint] {
        guard spacing > 0, var last = points.first else { return points }
        var kept = [last]
        let limit = spacing * spacing
        for point in points.dropFirst() {
            let dx = point.x - last.x, dy = point.y - last.y
            if dx * dx + dy * dy >= limit {
                kept.append(point)
                last = point
            }
        }
        return kept
    }
}
