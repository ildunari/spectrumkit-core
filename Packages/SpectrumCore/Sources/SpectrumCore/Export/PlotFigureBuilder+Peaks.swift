import Foundation

// Peak markers: a triangle at each picked peak, its FWHM bar and position label.
extension PlotFigureBuilder {
    /// A triangle pointing at each peak, a FWHM bar, and the position beside it,
    /// as the Analyze tab draws them. Labels that would overlap an earlier one are
    /// left out; the marker stays.
    func peakMarks() -> [FigureElement] {
        guard !peaks.isEmpty else { return [] }
        var elements: [FigureElement] = []
        var placedLabels: [PlotRect] = []
        let font = Self.peakLabelFont
        for panel in panels {
            let mapping = panel.mapping
            let frame = mapping.frame
            var children: [FigureElement] = []
            for peak in peaks where panel.traceIndices.contains(peak.traceIndex) && mapping.viewport.x.contains(transform(peak.traceIndex).x(peak.x)) {
                let trace = traces[peak.traceIndex]
                guard let y = trace.value(atX: peak.x) else { continue }
                let transform = transform(peak.traceIndex)
                let point = mapping.viewPoint(transform.point(x: peak.x, y: y))
                guard point.x >= frame.minX - 1, point.x <= frame.maxX + 1, point.y >= frame.minY - 1, point.y <= frame.maxY + 1 else { continue }
                let color = trace.style.figureColor
                let up = Self.pointsUp(peak, on: trace, viewSpan: mapping.viewport.xSpan) == (transform.yScale >= 0)

                if let fwhm = peak.fwhm, let yl = trace.value(atX: fwhm.lowerBound), let yr = trace.value(atX: fwhm.upperBound) {
                    let bar = FigurePath.line(
                        from: mapping.viewPoint(transform.point(x: fwhm.lowerBound, y: yl)),
                        to: mapping.viewPoint(transform.point(x: fwhm.upperBound, y: yr))
                    )
                    children.append(.stroke(bar, FigurePaint(color, opacity: 0.7), FigureStroke(width: 1)))
                }

                let (tipY, baseY) = Self.peakMarkerYs(point.y, up: up)
                let side = Self.peakMarkerSide
                let triangle = FigurePath(subpaths: [[
                    PlotPoint(x: point.x, y: tipY),
                    PlotPoint(x: point.x - side / 2 - 0.5, y: baseY),
                    PlotPoint(x: point.x + side / 2 + 0.5, y: baseY),
                ]], isClosed: true)
                children.append(.fill(triangle, FigurePaint(color)))

                let label = Self.format(peak.x, digits: peakLabelDigits)
                let rect = Self.peakLabelRect(label, x: point.x, baseY: baseY, up: up, font: font, frame: frame)
                let inside = rect.minX >= frame.minX && rect.maxX <= frame.maxX && rect.minY >= frame.minY && rect.maxY <= frame.maxY
                let overlaps = placedLabels.contains { $0.minX - 2 < rect.maxX && rect.minX < $0.maxX + 2 && $0.minY < rect.maxY && rect.minY < $0.maxY }
                guard inside, !overlaps else { continue }
                placedLabels.append(rect)
                children.append(.text(FigureText(label, at: PlotPoint(x: rect.minX + rect.width / 2, y: rect.minY), anchor: .top, font: font, paint: FigurePaint(.text))))
            }
            if !children.isEmpty { elements.append(.clipped(frame, children)) }
        }
        return elements
    }

    static let peakMarkerSide = 7.0
    static let peakLabelFont = FigureFont(size: 10, monospacedDigits: true)

    /// The marker triangle's tip and base, a small gap off the curve.
    static func peakMarkerYs(_ y: Double, up: Bool) -> (tip: Double, base: Double) {
        let tip = up ? y - 4 : y + 4
        return (tip, up ? tip - peakMarkerSide : tip + peakMarkerSide)
    }

    /// Where a peak's position label goes, beyond the triangle, kept inside the frame horizontally.
    static func peakLabelRect(_ label: String, x: Double, baseY: Double, up: Bool, font: FigureFont, frame: PlotRect) -> PlotRect {
        let size = (width: font.estimatedWidth(of: label), height: font.lineHeight)
        var rect = PlotRect(x: x - size.width / 2, y: up ? baseY - 2 - size.height : baseY + 2, width: size.width, height: size.height)
        rect.x = min(max(rect.minX, frame.minX + 2), frame.maxX - rect.width - 2)
        return rect
    }

    /// Each peak marker's triangle and position label, for layers drawn over them
    /// (the band key) to keep clear of. Labels a crowded figure skips are included.
    func peakMarkRects() -> [PlotRect] {
        var rects: [PlotRect] = []
        for panel in panels {
            let mapping = panel.mapping
            let frame = mapping.frame
            for peak in peaks where panel.traceIndices.contains(peak.traceIndex) && mapping.viewport.x.contains(transform(peak.traceIndex).x(peak.x)) {
                let trace = traces[peak.traceIndex]
                guard let y = trace.value(atX: peak.x) else { continue }
                let transform = transform(peak.traceIndex)
                let point = mapping.viewPoint(transform.point(x: peak.x, y: y))
                // Same visibility rule as `peakMarks()`: off-panel peaks draw nothing.
                guard point.x >= frame.minX - 1, point.x <= frame.maxX + 1, point.y >= frame.minY - 1, point.y <= frame.maxY + 1 else { continue }
                if let fwhm = peak.fwhm, let yl = trace.value(atX: fwhm.lowerBound), let yr = trace.value(atX: fwhm.upperBound) {
                    let a = mapping.viewPoint(transform.point(x: fwhm.lowerBound, y: yl))
                    let b = mapping.viewPoint(transform.point(x: fwhm.upperBound, y: yr))
                    rects.append(PlotRect(x: min(a.x, b.x), y: min(a.y, b.y) - 0.5, width: abs(b.x - a.x), height: abs(b.y - a.y) + 1))
                }
                let up = Self.pointsUp(peak, on: trace, viewSpan: mapping.viewport.xSpan) == (transform.yScale >= 0)
                let (tip, base) = Self.peakMarkerYs(point.y, up: up)
                let half = Self.peakMarkerSide / 2 + 0.5
                rects.append(PlotRect(x: point.x - half, y: min(tip, base), width: 2 * half, height: abs(base - tip)))
                rects.append(Self.peakLabelRect(Self.format(peak.x, digits: peakLabelDigits), x: point.x, baseY: base, up: up, font: Self.peakLabelFont, frame: frame))
            }
        }
        return rects
    }

    /// Whether the marker goes above the curve: true when the peak stands above its
    /// surroundings in the displayed unit (a %T minimum is a maximum in absorbance).
    static func pointsUp(_ peak: PeakMark, on trace: Trace, viewSpan: Double) -> Bool {
        guard let y = trace.value(atX: peak.x) else { return true }
        let reach = peak.fwhm.map { ($0.upperBound - $0.lowerBound) / 2 } ?? viewSpan * 0.01
        let sides = [trace.value(atX: peak.x - reach), trace.value(atX: peak.x + reach)].compactMap { $0 }
        guard !sides.isEmpty else { return true }
        return y >= sides.reduce(0, +) / Double(sides.count)
    }
}
