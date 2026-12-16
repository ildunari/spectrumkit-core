import Foundation

// Structure drawings in an exported figure: the small cards `StructureThumbnailsLayer`
// places in the plot's empty space, each with its RDKit drawing (group highlights
// and their letters included) over the structure's name. RDKit runs only in the
// app, so the app draws each molecule and picks each card's place with the screen's
// own placement; the builder lays out the card the way `StructureThumbnail` does.

/// A picture kept as SVG text, such as an RDKit structure drawing. Backends draw it
/// into `rect`, scaled from its own canvas; SVG export embeds it as vector paths.
public struct FigureImage: Sendable, Hashable {
    public var rect: PlotRect
    /// A complete SVG document.
    public var svg: String
    /// The document's own canvas size, which `rect` scales to.
    public var canvasWidth: Double
    public var canvasHeight: Double

    public init(rect: PlotRect, svg: String, canvasWidth: Double, canvasHeight: Double) {
        self.rect = rect
        self.svg = svg
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
    }
}

extension PlotFigureBuilder {
    /// One structure card in the plot.
    public struct StructureCard: Sendable, Hashable {
        /// The card's top-center in view points, as `StructureThumbnailsLayer` places it.
        public var top: PlotPoint
        public var name: String
        /// The molecule drawn at ``drawingSize`` as SVG; nil when it could not be
        /// drawn, which shows ``missingDrawingText`` in its place.
        public var svg: String?

        public init(top: PlotPoint, name: String, svg: String?) {
            self.top = top
            self.name = name
            self.svg = svg
        }

        // Sizes the on-screen thumbnail uses (`StructureThumbnailsLayer.cardSize`,
        // `StructureThumbnail`): a 92 × 58 drawing and a caption2 name, stacked 2 pt
        // apart and centered in a 104 × 84 card with 8 pt corners.
        public static let cardSize = (width: 104.0, height: 84.0)
        public static let drawingSize = (width: 92.0, height: 58.0)
        public static let nameGap = 2.0
        public static let horizontalPadding = 6.0
        public static let cornerRadius = 8.0
        public static let nameFont = FigureFont(size: 10, weight: .medium)
        /// Shown in place of a drawing RDKit could not make, as the plot's card says.
        public static let missingDrawingText = "No Drawing"

        /// The name cut with "…" to the card's width, as the one-line label truncates it.
        public static func fittedName(_ name: String) -> String {
            let text = name.isEmpty ? "Untitled" : name
            let limit = cardSize.width - horizontalPadding * 2
            guard nameFont.estimatedWidth(of: text) > limit else { return text }
            var cut = text
            while !cut.isEmpty, nameFont.estimatedWidth(of: cut + "…") > limit { cut.removeLast() }
            return cut.trimmingCharacters(in: .whitespaces) + "…"
        }
    }

    /// Each card's opaque box with a faint border, its drawing and its name. Drawn
    /// last, over the band labels, as the thumbnails overlay the plot on screen.
    func structureElements() -> [FigureElement] {
        var elements: [FigureElement] = []
        let size = StructureCard.cardSize
        let drawing = StructureCard.drawingSize
        let nameHeight = StructureCard.nameFont.lineHeight
        let contentHeight = drawing.height + StructureCard.nameGap + nameHeight
        for card in structures {
            let box = PlotRect(x: card.top.x - size.width / 2, y: card.top.y, width: size.width, height: size.height)
            elements.append(.fill(.roundedRect(box, cornerRadius: StructureCard.cornerRadius), FigurePaint(.background)))
            let border = PlotRect(x: box.x + 0.5, y: box.y + 0.5, width: box.width - 1, height: box.height - 1)
            elements.append(.stroke(.roundedRect(border, cornerRadius: StructureCard.cornerRadius - 0.5), FigurePaint(.axis, opacity: 0.5), FigureStroke(width: 1)))
            let contentTop = box.y + (size.height - contentHeight) / 2
            if let svg = card.svg {
                let rect = PlotRect(x: card.top.x - drawing.width / 2, y: contentTop, width: drawing.width, height: drawing.height)
                elements.append(.image(FigureImage(rect: rect, svg: svg, canvasWidth: drawing.width, canvasHeight: drawing.height)))
            } else {
                // The screen's "No Drawing" placeholder, so the figure does not pass an
                // unreadable structure off as an empty one.
                elements.append(.text(FigureText(
                    StructureCard.missingDrawingText,
                    at: PlotPoint(x: card.top.x, y: contentTop + drawing.height / 2),
                    anchor: .center,
                    font: StructureCard.nameFont,
                    paint: FigurePaint(.secondaryText)
                )))
            }
            elements.append(.text(FigureText(
                StructureCard.fittedName(card.name),
                at: PlotPoint(x: card.top.x, y: contentTop + drawing.height + StructureCard.nameGap + nameHeight / 2),
                anchor: .center,
                font: StructureCard.nameFont,
                paint: FigurePaint(.text)
            )))
        }
        return elements
    }
}

extension FigureImage {
    /// The SVG ready to nest inside another document: the XML declaration, any
    /// doctype and comments before the root element are dropped.
    public var embeddableSVG: String {
        guard let start = svg.range(of: "<svg") else { return "" }
        return String(svg[start.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
