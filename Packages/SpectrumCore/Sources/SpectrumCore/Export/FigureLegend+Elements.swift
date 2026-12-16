import Foundation

extension FigureLegend {
    /// The legend as plain scene elements: the rounded plate, a swatch line (and its
    /// marker) and a name per entry, and the overflow note. For backends that draw
    /// the scene's primitives themselves (the PDF writer and the command line's
    /// bitmap painter); the SVG writer and the app's painter draw the same
    /// ``layout()`` in their own way.
    public func elements() -> [FigureElement] {
        let layout = layout()
        var result: [FigureElement] = [
            .fill(.roundedRect(layout.frame, cornerRadius: Self.cornerRadius), FigurePaint(.background, opacity: Self.backgroundOpacity)),
        ]
        let middle = FigureAnchor(x: 0, y: 0.5)
        for entry in layout.entries {
            let item = items[entry.item]
            let start = entry.swatchStart
            let swatch = FigurePath.line(from: start, to: PlotPoint(x: start.x + Self.swatchSize.width, y: start.y))
            result.append(.stroke(swatch, FigurePaint(item.color), FigureStroke(width: Self.swatchLineWidth, dash: item.dash, isRound: true)))
            if let marker = swatchMarker(entry) { result.append(marker) }
            result.append(.text(FigureText(entry.name, at: PlotPoint(x: entry.textOrigin.x, y: start.y), anchor: middle, font: font, paint: FigurePaint(.text))))
        }
        if let overflow = layout.overflow {
            let at = PlotPoint(x: overflow.textOrigin.x, y: overflow.textOrigin.y + rowHeight / 2)
            result.append(.text(FigureText(overflow.text, at: at, anchor: middle, font: font, paint: FigurePaint(.secondaryText))))
        }
        return result
    }
}
