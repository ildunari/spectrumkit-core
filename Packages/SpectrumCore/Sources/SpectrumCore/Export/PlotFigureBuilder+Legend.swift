import Foundation

// Where an exported figure's legend goes. A legend that fits stays the one-column
// box in a top corner of the plot, as on screen. One too big for that (about a
// dozen spectra and up on the default figure, judged from the names' measured
// size) moves to a strip beside the plot, in as many columns as the strip holds;
// the axes box narrows to make room, so the figure keeps its size and shape.
// When even the strip is full, the last place reads "N more", like the on-screen
// legend's overflow (docs/design/plot.md, Export).
extension PlotFigureBuilder {
    /// How a legend beside the plot is laid out (`FigureLegend`).
    public struct LegendColumns: Sendable, Hashable {
        public var rowsPerColumn: Int
        public var columns: Int
        public var textLimit: Double

        public init(rowsPerColumn: Int, columns: Int, textLimit: Double) {
            self.rowsPerColumn = rowsPerColumn
            self.columns = columns
            self.textLimit = textLimit
        }
    }

    /// The top corner of the plot a legend that fits there takes.
    public enum LegendCorner: Sendable, Hashable {
        case leading, trailing
    }

    /// The gap between the plot frame and a legend inside it (`PlotView`'s inset).
    public static let legendInset = 8.0
    /// The gap between the axes box and a legend beside it.
    public static let legendStripGap = 12.0
    /// The most of the figure's width a legend beside the plot may take.
    public static let legendStripMaximumFraction = 0.4
    /// A legend stays inside the plot while its box is no taller than this share of
    /// the axes box and no wider than ``legendInsideMaximumWidthFraction``, so it
    /// never hides most of the traces.
    public static let legendInsideMaximumHeightFraction = 0.75
    public static let legendInsideMaximumWidthFraction = 0.5

    /// ``legendNameWidths`` when there is one per trace.
    var measuredLegendWidths: [Double]? {
        guard let widths = legendNameWidths, widths.count == traces.count else { return nil }
        return widths
    }

    /// The one-column legend box's size, from the measured names or estimates.
    public func insideLegendBoxSize() -> (width: Double, height: Double) {
        let font = legendFont
        let widths = measuredLegendWidths ?? traces.map { font.estimatedWidth(of: $0.legendTitle) }
        return FigureLegend.boxSize(nameWidths: widths.map { min($0, FigureLegend.standardTextLimit) }, font: font)
    }

    /// Whether the one-column legend fits in a top corner of the plot: inside the
    /// frame with its inset, and within the height and width shares above.
    public func legendFitsInsidePlot() -> Bool {
        let box = insideLegendBoxSize()
        let inset = Self.legendInset
        return box.height + 2 * inset <= plotFrame.height && box.width + 2 * inset <= plotFrame.width
            && box.height <= plotFrame.height * Self.legendInsideMaximumHeightFraction
            && box.width <= plotFrame.width * Self.legendInsideMaximumWidthFraction
    }

    /// Places the legend for an export: in `corner` of the plot when it fits there
    /// (``legendFitsInsidePlot()``), otherwise beside the plot, narrowing the axes
    /// box and every panel. Call it after the panels are set and before anything
    /// reads their frames (peak headroom, structure placement).
    public mutating func placeLegend(corner: LegendCorner = .leading) {
        legendColumns = nil
        guard !traces.isEmpty else { legendOrigin = nil; return }
        if legendFitsInsidePlot() {
            let box = insideLegendBoxSize()
            let x = corner == .leading ? plotFrame.minX + Self.legendInset : plotFrame.maxX - Self.legendInset - box.width
            legendOrigin = PlotPoint(x: x, y: plotFrame.minY + Self.legendInset)
            return
        }
        placeLegendBeside()
    }

    /// The legend in a strip right of the axes box, between it and the figure's
    /// right margin, as tall as the axes box. Uses the fewest columns that list
    /// every spectrum, or as many as fit within ``legendStripMaximumFraction`` of
    /// the width with the rest counted in "N more".
    mutating func placeLegendBeside() {
        let gap = Self.legendStripGap
        let pageRight = width - max(width - plotFrame.maxX, 0)
        let widest = min(width * Self.legendStripMaximumFraction, pageRight - plotFrame.minX - gap - 1)
        let textLimit = min(FigureLegend.standardTextLimit, widest - FigureLegend.horizontalPadding * 2 - FigureLegend.swatchSize.width - FigureLegend.swatchGap)
        let font = legendFont
        let rows = FigureLegend.rows(fitting: plotFrame.height, font: font)
        let items = traces.map { FigureLegend.Item(name: $0.legendTitle, style: $0.style) }
        let needed = (traces.count + rows - 1) / rows
        var columns = 1
        var box = PlotRect(x: 0, y: 0, width: 0, height: 0)
        for candidate in stride(from: needed, through: 1, by: -1) {
            let legend = FigureLegend(origin: PlotPoint(x: 0, y: 0), items: items, nameWidths: measuredLegendWidths, rowsPerColumn: rows, columns: candidate, textLimit: textLimit, font: font)
            box = legend.layout().frame
            columns = candidate
            if box.width <= widest { break }
        }
        let plotWidth = max(pageRight - box.width - gap - plotFrame.minX, 1)
        narrowPlot(to: plotWidth)
        legendOrigin = PlotPoint(x: plotFrame.maxX + gap, y: plotFrame.minY)
        legendColumns = LegendColumns(rowsPerColumn: rows, columns: columns, textLimit: textLimit)
    }

    /// Narrows the axes box to `newWidth` from its left edge, scaling each panel's
    /// frame with it; heights stay.
    mutating func narrowPlot(to newWidth: Double) {
        let old = plotFrame
        guard old.width > 0 else { return }
        let scale = newWidth / old.width
        plotFrame.width = newWidth
        panels = panels.map { panel in
            var panel = panel
            let frame = panel.mapping.frame
            panel.mapping.frame = PlotRect(x: old.minX + (frame.minX - old.minX) * scale, y: frame.y, width: frame.width * scale, height: frame.height)
            return panel
        }
    }

    /// The legend as the scene draws it, or nil without one.
    func exportLegend() -> FigureLegend? {
        guard let legendOrigin, !traces.isEmpty else { return nil }
        let items = traces.map { FigureLegend.Item(name: $0.legendTitle, style: $0.style) }
        guard let columns = legendColumns else {
            return FigureLegend(origin: legendOrigin, items: items, nameWidths: measuredLegendWidths, font: legendFont)
        }
        return FigureLegend(origin: legendOrigin, items: items, nameWidths: measuredLegendWidths, rowsPerColumn: columns.rowsPerColumn, columns: columns.columns, textLimit: columns.textLimit, font: legendFont)
    }

    /// The legend box as the export draws it, so badges under it drop below it as
    /// they drop below the legend and groups card on screen, and structure cards
    /// keep clear of it.
    public func legendRect() -> PlotRect? {
        exportLegend()?.layout().frame
    }

    /// Whether the legend sits beside the plot rather than over it.
    public var legendIsBesidePlot: Bool { legendColumns != nil && legendOrigin != nil }
}
