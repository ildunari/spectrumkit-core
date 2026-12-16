import Foundation

/// The legend box: series swatches and names from `origin` (top-leading). Inside
/// the plot it is one column, as on screen; beside the plot
/// (`PlotFigureBuilder.placeLegend`) it runs in as many columns as fit, and the
/// entries past those collapse into an "N more" line, as the on-screen legend's
/// overflow does. ``layout()`` places every entry, so the SVG writer and the app's
/// painter draw the same box; the spacing constants match the on-screen legend.
public struct FigureLegend: Sendable, Hashable {
    public struct Item: Sendable, Hashable {
        public var name: String
        public var styleIndex: Int
        /// The swatch's color and dash pattern, from the trace's style.
        public var color: FigureColor
        public var dash: [Double]
        /// The trace's marker, drawn in the middle of the swatch; nil for none.
        public var marker: TraceMarker?

        public init(name: String, styleIndex: Int) {
            self.init(name: name, style: TraceStyle(styleIndex: styleIndex))
        }

        public init(name: String, style: TraceStyle) {
            self.name = name
            self.styleIndex = style.styleIndex
            self.color = style.figureColor
            // Scaled for the swatch's own width, not the trace's.
            self.dash = style.dashPattern(forWidth: FigureLegend.swatchLineWidth)
            self.marker = style.visibleMarker
        }
    }

    public var origin: PlotPoint
    public var items: [Item]
    /// Each name's measured width, when the app measured them; a backend that
    /// cannot measure text (SVG) sizes the box from these instead of estimates.
    public var nameWidths: [Double]?
    /// Entries in each column; nil lists every entry in one column (the box inside
    /// the plot).
    public var rowsPerColumn: Int?
    /// The most columns the box may use. Entries that do not fit in
    /// `rowsPerColumn × columns` places collapse into an "N more" line in the last one.
    public var columns: Int
    /// The widest a name is drawn; a longer name is cut with an ellipsis.
    public var textLimit: Double
    /// The names' font: the plot style's legend font, or ``font``.
    public var font: FigureFont

    /// The default legend font, macOS `.caption`.
    public static let font = FigureFont.caption
    public static let horizontalPadding = 8.0
    public static let verticalPadding = 6.0
    public static let rowSpacing = 3.0
    /// Between the columns of a legend beside the plot.
    public static let columnSpacing = 12.0
    public static let swatchSize = (width: 18.0, height: 8.0)
    public static let swatchGap = 6.0
    public static let cornerRadius = 6.0
    public static let maximumWidth = 260.0
    public static let swatchLineWidth = 2.0
    /// Nearly opaque, like the on-screen material, so marker labels do not show through.
    public static let backgroundOpacity = 0.95
    /// The widest name a one-column box of ``maximumWidth`` holds.
    public static let standardTextLimit = maximumWidth - horizontalPadding * 2 - swatchSize.width - swatchGap

    public init(origin: PlotPoint, items: [Item], nameWidths: [Double]? = nil, rowsPerColumn: Int? = nil, columns: Int = 1, textLimit: Double = FigureLegend.standardTextLimit, font: FigureFont = FigureLegend.font) {
        self.font = font
        self.origin = origin
        self.items = items
        self.nameWidths = nameWidths?.count == items.count ? nameWidths : nil
        self.rowsPerColumn = rowsPerColumn.map { max($0, 1) }
        self.columns = max(columns, 1)
        self.textLimit = max(textLimit, 0)
    }

    /// The names' full widths: measured when known, otherwise estimated.
    var fullNameWidths: [Double] {
        nameWidths ?? items.map { font.estimatedWidth(of: $0.name) }
    }

    /// The names' widths as a backend that cannot measure text should use them:
    /// measured when known, otherwise estimated, each cut to the box's text limit.
    public var layoutNameWidths: [Double] {
        fullNameWidths.map { min($0, textLimit) }
    }

    /// Row height: the caption line box (taller than the swatch).
    public static var rowHeight: Double { rowHeight(font: font) }

    /// Row height for names in `font`: its line box, never shorter than the swatch.
    public static func rowHeight(font: FigureFont) -> Double { max(font.lineHeight, swatchSize.height) }

    /// This legend's row height, from its font.
    public var rowHeight: Double { Self.rowHeight(font: font) }

    /// The one-column box size for names of the given widths.
    public static func boxSize(nameWidths: [Double], font: FigureFont = FigureLegend.font) -> (width: Double, height: Double) {
        let widest = nameWidths.max() ?? 0
        let width = min(horizontalPadding * 2 + swatchSize.width + swatchGap + widest, maximumWidth)
        return (width, height(rows: nameWidths.count, font: font))
    }

    /// The box height for `rows` rows.
    public static func height(rows: Int, font: FigureFont = FigureLegend.font) -> Double {
        let rows = Double(max(rows, 0))
        return verticalPadding * 2 + rows * rowHeight(font: font) + max(rows - 1, 0) * rowSpacing
    }

    /// The most rows a box of `height` holds, at least one.
    public static func rows(fitting height: Double, font: FigureFont = FigureLegend.font) -> Int {
        max(1, Int(((height - verticalPadding * 2 + rowSpacing) / (rowHeight(font: font) + rowSpacing)).rounded(.down)))
    }

    // MARK: Layout

    public struct Layout: Sendable, Hashable {
        public struct Entry: Sendable, Hashable {
            /// The item's index in ``FigureLegend/items``.
            public var item: Int
            /// The swatch line's leading end, on the row's middle.
            public var swatchStart: PlotPoint
            /// The row's top and the name's leading edge.
            public var textOrigin: PlotPoint
            /// The name as drawn: cut with an ellipsis past the text limit.
            public var name: String
            public var textWidth: Double
        }

        /// The "N more" line standing for the entries with no room.
        public struct Overflow: Sendable, Hashable {
            public var text: String
            public var hiddenCount: Int
            /// The row's top and the text's leading edge, where a swatch would end.
            public var textOrigin: PlotPoint
            public var textWidth: Double
        }

        /// The box, background and all.
        public var frame: PlotRect
        public var entries: [Entry]
        public var overflow: Overflow?
    }

    /// Where each swatch and name goes: column by column, top to bottom, the
    /// columns kept the same length. Past `rowsPerColumn × columns` places, the
    /// last place holds "N more" instead.
    public func layout() -> Layout {
        let count = items.count
        let rows = rowsPerColumn ?? max(count, 1)
        let capacity = rows * columns
        let shown = count <= capacity ? count : capacity - 1
        let hidden = count - shown
        let places = shown + (hidden > 0 ? 1 : 0)
        let usedColumns = max(1, (places + rows - 1) / rows)
        let rowsInUse = max(0, (places + usedColumns - 1) / usedColumns)

        let full = fullNameWidths
        let widths = layoutNameWidths
        let overflowText = hidden > 0 ? "\(hidden) more" : nil
        let overflowWidth = overflowText.map { min(font.estimatedWidth(of: $0), textLimit) } ?? 0
        let rowHeight = self.rowHeight
        let textOffset = Self.swatchSize.width + Self.swatchGap

        var entries: [Layout.Entry] = []
        var overflow: Layout.Overflow?
        var left = origin.x + Self.horizontalPadding
        for column in 0..<usedColumns {
            let range = (column * rowsInUse)..<min((column + 1) * rowsInUse, places)
            guard !range.isEmpty else { break }
            var widest = 0.0
            for place in range {
                let top = origin.y + Self.verticalPadding + Double(place - range.lowerBound) * (rowHeight + Self.rowSpacing)
                let textOrigin = PlotPoint(x: left + textOffset, y: top)
                if place < shown {
                    let name = Self.fitted(items[place].name, width: full[place], limit: textLimit, font: font)
                    entries.append(Layout.Entry(
                        item: place,
                        swatchStart: PlotPoint(x: left, y: top + rowHeight / 2),
                        textOrigin: textOrigin,
                        name: name,
                        textWidth: widths[place]
                    ))
                    widest = max(widest, widths[place])
                } else if let overflowText {
                    overflow = Layout.Overflow(text: overflowText, hiddenCount: hidden, textOrigin: textOrigin, textWidth: overflowWidth)
                    widest = max(widest, overflowWidth)
                }
            }
            left += textOffset + widest + Self.columnSpacing
        }
        let contentWidth = left - Self.columnSpacing - (origin.x + Self.horizontalPadding)
        let width = rowsPerColumn == nil
            ? min(Self.horizontalPadding * 2 + max(contentWidth, textOffset), Self.maximumWidth)
            : Self.horizontalPadding * 2 + max(contentWidth, textOffset)
        let frame = PlotRect(x: origin.x, y: origin.y, width: width, height: Self.height(rows: rowsInUse, font: font))
        return Layout(frame: frame, entries: entries, overflow: overflow)
    }

    /// `name` cut with an ellipsis so it is no wider than `limit`, judged by the
    /// estimate scaled to its full `width` (measured when the app measured it).
    static func fitted(_ name: String, width: Double, limit: Double, font: FigureFont = FigureLegend.font) -> String {
        guard width > limit + 0.5 else { return name }
        let estimate = font.estimatedWidth(of: name)
        let scale = estimate > 0 ? width / estimate : 1
        var characters = Array(name)
        while !characters.isEmpty, font.estimatedWidth(of: String(characters) + "…") * scale > limit {
            characters.removeLast()
        }
        while characters.last == " " { characters.removeLast() }
        return String(characters) + "…"
    }
}

extension FigureLegend {
    /// The marker drawn in the middle of an item's swatch, or nil without one: a
    /// little smaller than on the trace, so it fits the row.
    public func swatchMarker(_ entry: Layout.Entry) -> FigureElement? {
        let item = items[entry.item]
        guard let marker = item.marker else { return nil }
        let center = PlotPoint(x: entry.swatchStart.x + Self.swatchSize.width / 2, y: entry.swatchStart.y)
        let size = min(TraceStyle.defaultMarkerSize + 1, rowHeight)
        return PlotMarkerShape.element(marker, centers: [center], size: size, paint: FigurePaint(item.color))
    }
}
