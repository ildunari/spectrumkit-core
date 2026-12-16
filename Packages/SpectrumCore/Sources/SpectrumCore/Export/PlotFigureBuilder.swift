import Foundation

/// Builds the plot's drawing (grid, axes, tick labels, traces, axis titles, and for
/// exports the legend, peak markers, fit curves and band labels) as a `FigureScene`.
/// The app's on-screen trace layer and every export format draw from this one
/// builder; the screen draws the fit and band layers as views of their own, from the
/// same layout helpers (docs/design/plot.md, Export).
public struct PlotFigureBuilder: Sendable {
    public struct Trace: Sendable {
        public var name: String
        public var x: [Double]
        /// Already in the display unit.
        public var y: [Double]
        public var order: SampleOrder
        /// Picks the color and, past seven series, the dash pattern.
        public var styleIndex: Int
        /// A shaded band around the trace (a replicate mean's SD or confidence band),
        /// on the trace's x values and in its display unit.
        public var band: TraceBand?
        /// The trace already reduced on a fixed grid (`MinMaxDecimator.GridDecimation`),
        /// drawn instead of decimating every point when its buckets suit the panel:
        /// the screen sets it while the view moves. Exports leave it nil.
        public var gridDecimation: MinMaxDecimator.GridDecimation?
        /// Stroke width in points at the Normal thickness. The window draws selected
        /// spectra wider (``emphasizedLineWidth``); exports keep the normal width.
        /// The builder's ``PlotFigureBuilder/lineWidth`` shifts every trace by the
        /// same amount (``strokeWidth(for:)``), so a selected trace stays wider at
        /// any thickness.
        public var lineWidth: Double
        /// A color the person set for the spectrum; nil uses the series color.
        public var color: RGBAColor?
        /// A line pattern the person set; nil uses the series pattern.
        public var dash: LineDash?
        /// The line's opacity. The window plot fades a trace while a processing
        /// preview is drawn over it, so a dashed series and its dashed preview
        /// differ in strength as well as in pattern.
        public var opacity: Double = 1
        /// What the legend calls the trace (`SpectrumEntry.legendTitle`); nil uses ``name``.
        public var legendName: String?
        /// The spectrum's display-only shift and scale (`SpectrumEntry.displayOffset`);
        /// nil draws it where its data is. The builder adds the arrangement's step
        /// on top (``PlotFigureBuilder/transform(_:)``).
        public var displayOffset: DisplayOffset?
        /// A symbol at each sample (`SpectrumEntry.marker`); nil or `.none` draws none.
        public var marker: TraceMarker?
        /// The marker's size in points; nil uses `TraceStyle.defaultMarkerSize`.
        public var markerSize: Double?

        public init(name: String, x: [Double], y: [Double], order: SampleOrder, styleIndex: Int, band: TraceBand? = nil, lineWidth: Double = PlotFigureBuilder.traceLineWidth, color: RGBAColor? = nil, dash: LineDash? = nil) {
            self.name = name
            self.x = x
            self.y = y
            self.order = order
            self.styleIndex = styleIndex
            self.band = band
            self.lineWidth = lineWidth
            self.color = color
            self.dash = dash
        }

        /// The trace's color, pattern and marker (its width is ``lineWidth``).
        public var style: TraceStyle {
            TraceStyle(styleIndex: styleIndex, color: color, dash: dash, width: lineWidth, marker: marker, markerSize: markerSize)
        }

        /// The name the legend shows.
        public var legendTitle: String { legendName ?? name }

        func value(atX target: Double) -> Double? {
            SpectrumSampling.value(atX: target, x: x, y: y, order: order)
        }
    }

    /// The lower and upper edge of a band at each x of its trace.
    public struct TraceBand: Sendable, Hashable {
        public var lower: [Double]
        public var upper: [Double]

        public init(lower: [Double], upper: [Double]) {
            self.lower = lower
            self.upper = upper
        }
    }

    /// How opaque a trace's band is: light enough that the line and other traces
    /// read through it.
    public static let bandOpacity = 0.22

    public struct Panel: Sendable {
        public var mapping: PlotMapping
        public var traceIndices: [Int]

        public init(mapping: PlotMapping, traceIndices: [Int]) {
            self.mapping = mapping
            self.traceIndices = traceIndices
        }
    }

    public struct PeakMark: Sendable, Hashable {
        public var traceIndex: Int
        public var x: Double
        public var fwhm: ClosedRange<Double>?

        public init(traceIndex: Int, x: Double, fwhm: ClosedRange<Double>? = nil) {
            self.traceIndex = traceIndex
            self.x = x
            self.fwhm = fwhm
        }
    }

    public var width: Double
    public var height: Double
    /// The area inside the axes; panels sit within it.
    public var plotFrame: PlotRect
    public var panels: [Panel]
    public var traces: [Trace]
    /// Per-trace vertical shift (Offset and Waterfall arrangements).
    public var offsets: [Double]
    /// Per-trace horizontal shift in the axis' data units (Waterfall); empty draws
    /// none. Traces are drawn in order, so the Waterfall's first is at the back.
    public var xOffsets: [Double] = []
    /// Fills under each trace with the plot's background, down to the bottom of the
    /// panel, so a trace drawn later hides those behind it (Waterfall's fill).
    public var fillsUnderTraces = false
    public var showsGrid: Bool
    public var xAxisTitle: String
    public var yAxisTitle: String
    /// Device pixels per point. Grid lines snap to device pixels when set (screen
    /// and PNG); nil leaves vector output unsnapped.
    public var pixelScale: Double?
    /// Grid line width in points. The screen draws a one-device-pixel hairline
    /// (`1 / displayScale`); exports keep 1 pt so printed grids stay visible.
    public var gridLineWidth = 1.0
    /// Screen look, or the journal look exports can pick (`FigureStyle`).
    public var style: FigureStyle = .screen
    /// Pixel columns per point the traces are decimated to. Higher keeps more detail
    /// for vector output that may be zoomed.
    public var decimationScale: Double
    /// Legend position (top-leading corner), or nil for no legend in the scene. The
    /// screen draws its legend as a view instead.
    public var legendOrigin: PlotPoint?
    /// Each trace name's width measured by an app that can measure text, in trace
    /// order. Without it the legend box is sized from `FigureFont.estimatedWidth`,
    /// which runs wide for SF Pro, so the SVG box overhung its text.
    public var legendNameWidths: [Double]?
    /// Set by ``placeLegend(corner:)`` when the legend goes in columns beside the
    /// plot (`PlotFigureBuilder+Legend.swift`); nil keeps the one-column box.
    public var legendColumns: LegendColumns?
    public var peaks: [PeakMark]
    /// Fills the whole figure first; off for a transparent background.
    public var fillsBackground: Bool
    /// A fit drawn over its trace (`PlotFigureBuilder+Fit.swift`); exports only.
    public var fit: FitLayer?
    /// Band regions shaded behind the traces (`PlotFigureBuilder+Bands.swift`).
    public var bandShades: [BandShade] = []
    /// Group badges along the top of the plot and matched-peak numbers.
    public var bandLabels: BandLabels?
    /// Draws a key naming each lettered group inside the plot, in the corner the
    /// traces cross least (`PlotFigureBuilder+BandKey.swift`).
    public var showsBandKey = false
    /// Each band name's measured width, in ``BandLabels/bands`` order; without
    /// them the key box is sized from `FigureFont.estimatedWidth`.
    public var bandKeyNameWidths: [Double]?
    /// Places the band key must not cover, such as structure cards pinned in the plot.
    public var bandKeyAvoiding: [PlotRect] = []
    /// Structure cards in the plot's empty space (`PlotFigureBuilder+Structures.swift`).
    public var structures: [StructureCard] = []
    /// Saved annotations, already resolved onto the figure's x axis.
    public var textNotes: [TextNote] = []
    /// The project's title, axis titles, grid, background and fonts
    /// (`ViewSettings.plotStyle`); empty draws the defaults.
    public var plotStyle = PlotStyleSettings()
    /// Measures text in the fonts it is drawn in. The app sets it for exports, so a
    /// note's plate fits its text in any font; nil estimates (`FigureFont.estimatedWidth`).
    public var textMeasure: TextMeasure?
    /// Fills the plot area with the style's background color, when it has one. The
    /// screen always does; an export only when the person includes it.
    public var drawsPlotBackground = true

    /// Trace stroke width, from the plot's line thickness (`PlotLineThickness`).
    public var lineWidth: Double = PlotFigureBuilder.traceLineWidth
    /// Dots on each sample where they stand at least 4 pt apart (`PlotSamplePoints`).
    public var showsSamplePoints = false
    /// Joins trace segments with bevels instead of round joins: cheaper to stroke
    /// and indistinguishable at four points per pixel. The screen sets it while the
    /// view moves; at rest and in exports the joins stay round.
    public var bevelsTraceJoins = false
    /// Decimals in peak position labels: the axis unit's `XUnit.positionFractionDigits`
    /// (whole cm⁻¹ and nm, thousandths of an eV).
    public var peakLabelDigits = 0

    public static let traceLineWidth = 1.25
    /// The width of a selected spectrum in the window, so it stands out from the rest.
    public static let emphasizedLineWidth = 2.5

    public init(
        width: Double,
        height: Double,
        plotFrame: PlotRect,
        panels: [Panel],
        traces: [Trace],
        offsets: [Double] = [],
        showsGrid: Bool = true,
        xAxisTitle: String,
        yAxisTitle: String,
        pixelScale: Double? = nil,
        decimationScale: Double = 2,
        legendOrigin: PlotPoint? = nil,
        peaks: [PeakMark] = [],
        fillsBackground: Bool = false
    ) {
        self.width = width
        self.height = height
        self.plotFrame = plotFrame
        self.panels = panels
        self.traces = traces
        self.offsets = offsets
        self.showsGrid = showsGrid
        self.xAxisTitle = xAxisTitle
        self.yAxisTitle = yAxisTitle
        self.pixelScale = pixelScale
        self.decimationScale = decimationScale
        self.legendOrigin = legendOrigin
        self.peaks = peaks
        self.fillsBackground = fillsBackground
    }

    /// Series beyond seven reuse the hues with a dash pattern (DESIGN.md §3).
    public static let seriesHueCount = ColorReference.seriesPaletteCount

    public static func dash(forStyle index: Int) -> [Double] {
        let patterns: [[Double]] = [[], [6, 3], [2, 2], [8, 3, 2, 3]]
        return patterns[(index / seriesHueCount) % patterns.count]
    }

    public static func traceStroke(forStyle index: Int, width: Double = traceLineWidth) -> FigureStroke {
        FigureStroke(width: width, dash: dash(forStyle: index), isRound: true)
    }

    public func build() -> FigureScene {
        var elements: [FigureElement] = []
        if fillsBackground {
            elements.append(.fill(.rect(PlotRect(x: 0, y: 0, width: width, height: height)), FigurePaint(.background)))
        }
        guard let firstPanel = panels.first else { return FigureScene(width: width, height: height, elements: elements, fontFamily: style.fontFamily) }

        let xTicks = xAxisGrid(mapping: firstPanel.mapping)
        let labelsPanels = panels.count > 1
        // Behind the grid and traces, as on screen.
        elements += plotBackgroundElements()
        elements += bandShadeElements()
        for (index, panel) in panels.enumerated() {
            elements += frameAndGrid(panel: panel, xTicks: xTicks)
            elements.append(tracesElement(panel: panel))
            // The fill paints over the frame's edges, so the frame goes on again.
            if fillsUnderTraces { elements.append(frameElement(panel.mapping.frame)) }
            if labelsPanels, let label = panelLabel(panel: panel) { elements.append(label) }
            if index == panels.count - 1 { elements += xLabels(mapping: panel.mapping, ticks: xTicks) }
        }
        elements += titleElements()
        elements += axisTitles()
        // Fit over the traces, then analysis markers and notes, the legend, the band overlays
        // and the structure cards, in the screen's layer order (PlotView,
        // DetailArea): band numbers sit on top of the legend there too.
        elements += fitElements()
        elements += peakMarks()
        elements += textNoteElements()
        if let legend = exportLegend() { elements.append(.legend(legend)) }
        elements += bandLabelElements()
        elements += structureElements()
        return FigureScene(width: width, height: height, elements: elements, fontFamily: style.fontFamily)
    }

    // MARK: Panels

    /// Names the trace in a stacked panel, in its color, at the panel's top-left.
    private func panelLabel(panel: Panel) -> FigureElement? {
        guard let index = panel.traceIndices.first else { return nil }
        let trace = traces[index]
        let frame = panel.mapping.frame
        // Named and set as the legend names it, a step heavier.
        var font = legendFont
        if font.weight == .regular { font.weight = .medium }
        return .text(FigureText(
            trace.legendTitle,
            at: PlotPoint(x: frame.minX + 8, y: frame.minY + 5),
            anchor: .topLeading,
            font: font,
            paint: FigurePaint(trace.style.figureColor)
        ))
    }

    // MARK: Traces

    private func tracesElement(panel: Panel) -> FigureElement {
        let mapping = panel.mapping
        let columns = Int(mapping.frame.width * decimationScale)
        var children: [FigureElement] = []
        for index in panel.traceIndices {
            let trace = traces[index]
            let transform = transform(index)
            let window = transform.dataXRange(in: mapping.viewport.x)
            let points = decimated(trace, mapping: mapping, columns: columns, window: window)
            guard !points.isEmpty else { continue }
            let drawn = points.map { mapping.viewPoint(transform.point(x: $0.x, y: $0.y)) }
            // Before everything of its own, so the trace's band and line stay on top.
            if fillsUnderTraces, drawn.count > 1 { children.append(underFill(drawn, in: mapping.frame)) }
            if let band = trace.band {
                // Under its own line, so the mean stays on top.
                let edges = MinMaxDecimator.envelope(x: trace.x, lower: band.lower, upper: band.upper, xRange: window, columns: columns, order: trace.order)
                if edges.upper.count > 1 {
                    let outline = (edges.upper + edges.lower.reversed()).map { mapping.viewPoint(transform.point(x: $0.x, y: $0.y)) }
                    children.append(.fill(FigurePath(subpaths: [outline], isClosed: true), FigurePaint(trace.style.figureColor, opacity: Self.bandOpacity)))
                }
            }
            let path = FigurePath(subpaths: [drawn])
            // The person's color and pattern (`TraceStyle`), at the plot's thickness;
            // a thick line stretches its dashes so the gaps stay open.
            let width = strokeWidth(for: trace)
            // Dashes scale with the width drawn, so a pattern stays open at any thickness.
            var stroke = FigureStroke(width: width, dash: trace.style.dashPattern(forWidth: width), isRound: true)
            stroke.bevelsJoins = bevelsTraceJoins
            children.append(.stroke(path, FigurePaint(trace.style.figureColor, opacity: trace.opacity), stroke))
            // A marker the person set replaces the automatic sample dots.
            if let markers = markerElement(trace, mapping: mapping, transform: transform) {
                children.append(markers)
            } else if showsSamplePoints, let dots = sampleDots(trace, mapping: mapping, transform: transform) {
                children.append(dots)
            }
        }
        return .clipped(mapping.frame, children)
    }

    /// The opaque shape under a trace: its points closed down to the bottom of the
    /// panel, in the plot area's color, so what a later trace passes over is hidden.
    func underFill(_ drawn: [PlotPoint], in frame: PlotRect) -> FigureElement {
        let bottom = frame.maxY + 1
        var outline = drawn
        outline.append(PlotPoint(x: drawn[drawn.count - 1].x, y: bottom))
        outline.append(PlotPoint(x: drawn[0].x, y: bottom))
        let paint = drawsPlotBackground ? plotStyle.backgroundColor.map { FigurePaint(.literal($0)) } : nil
        return .fill(FigurePath(subpaths: [outline], isClosed: true), paint ?? FigurePaint(.background))
    }

    /// A trace's stroke width: the plot's thickness, plus whatever the trace adds
    /// over the normal width (a selected spectrum's emphasis).
    func strokeWidth(for trace: Trace) -> Double {
        max(0.25, lineWidth + trace.lineWidth - Self.traceLineWidth)
    }

    /// The points to draw for one trace: cut from its grid reduction when that has
    /// buckets no wider than about a column (`gridBucketWidth` rounds up by at most
    /// √2), else decimated on the panel's columns.
    /// `window` is the data x range the panel shows of this trace (its view window
    /// less the trace's x shift); nil is the view window.
    func decimated(_ trace: Trace, mapping: PlotMapping, columns: Int, window: ClosedRange<Double>? = nil) -> [PlotPoint] {
        let window = window ?? mapping.viewport.x
        if let grid = trace.gridDecimation, columns > 0,
           grid.bucketWidth <= mapping.viewport.xSpan / Double(columns) * 1.5 {
            return grid.points(in: window)
        }
        return MinMaxDecimator.decimate(x: trace.x, y: trace.y, xRange: window, columns: columns, order: trace.order)
    }

    /// A dot on each sample inside the window, when they stand far enough apart.
    func sampleDots(_ trace: Trace, mapping: PlotMapping, transform: TraceTransform = .identity) -> FigureElement? {
        let count = min(trace.x.count, trace.y.count)
        let window = transform.dataXRange(in: mapping.viewport.x)
        let limit = PlotSamplePoints.gatherLimit(plotWidth: mapping.frame.width)
        var inside: [Int] = []
        // The visible range holds one neighbour past each edge; only samples inside
        // the window count. Stops as soon as there are too many for dots.
        for index in MinMaxDecimator.visibleIndices(x: trace.x, count: count, xRange: window, order: trace.order) where window.contains(trace.x[index]) {
            inside.append(index)
            if inside.count > limit { return nil }
        }
        // Judged on where the samples land on screen, not the panel width over
        // their count.
        guard PlotSamplePoints.areShown(screenX: inside.map { mapping.viewX(transform.x(trace.x[$0])) }) else { return nil }
        // From the trace's own width, so a wide or selected trace does not cover them.
        let radius = PlotSamplePoints.radius(lineWidth: strokeWidth(for: trace))
        let dots = inside.map { index in
            PlotSamplePoints.dot(center: mapping.viewPoint(transform.point(x: trace.x[index], y: trace.y[index])), radius: radius)
        }
        return .fill(FigurePath(subpaths: dots, isClosed: true), FigurePaint(trace.style.figureColor, opacity: trace.opacity))
    }

    // MARK: Helpers

    /// The arrangement's vertical step for a trace (Offset), without its display offset.
    func shift(_ index: Int) -> Double {
        offsets.indices.contains(index) ? offsets[index] : 0
    }

    /// The arrangement's horizontal step for a trace (Waterfall).
    func xShift(_ index: Int) -> Double {
        xOffsets.indices.contains(index) ? xOffsets[index] : 0
    }

    /// Where a trace is drawn: its display offset plus the arrangement's step. Every
    /// layer that marks a point on the trace goes through this.
    public func transform(_ index: Int) -> TraceTransform {
        TraceTransform(offset: traces.indices.contains(index) ? traces[index].displayOffset : nil, shift: shift(index), xShift: xShift(index))
    }

    /// Moves a line's center so both edges of a `width` pt line fall on device
    /// pixel boundaries, so it draws crisp instead of smeared over a partial pixel
    /// on each side. A 1 pt line at 2x covers exactly two pixels; a hairline
    /// (`1 / scale`) covers one.
    func aligned(_ value: Double, width: Double = 1) -> Double {
        guard let pixelScale else { return value }
        let scale = max(pixelScale, 1)
        let pixels = max((width * scale).rounded(), 1)
        return ((value * scale - pixels / 2).rounded() + pixels / 2) / scale
    }

    static func yTicks(for mapping: PlotMapping) -> AxisTicks {
        let height = mapping.frame.height
        return NiceTicks.ticks(in: mapping.viewport.y, targetCount: max(3, Int(height / 48)), minimumCount: height >= 72 ? 3 : 2, maximumCount: max(2, Int(height / 18)))
    }

    /// The power of ten the y labels are divided by, shared by every panel so the
    /// one y title can name it: a multiple of 3 once the largest label would need
    /// six or more digits (100000 and up) or sits below 0.001, else 0. Stacked
    /// panels on different scales (counts over a derivative) get none, since one
    /// multiplier would round the smaller panel's labels to zero.
    var yLabelExponent: Int {
        let exponents = Set(panels.map { panel in
            let ticks = yAxisGrid(for: panel.mapping).labelled
            let exponent = Self.labelExponent(largest: ticks.values.map(abs).max() ?? 0)
            // A narrow span far from zero (1 000 000 ± 0.0000002) would need more
            // decimals after scaling than `format` prints, so its labels stay unscaled.
            return Self.scaledDigits(step: ticks.step, exponent: exponent) > Self.maximumFractionDigits ? 0 : exponent
        })
        return exponents.count == 1 ? exponents.first ?? 0 : 0
    }

    static func labelExponent(largest: Double) -> Int {
        guard largest.isFinite, largest > 0 else { return 0 }
        if largest >= 1e5 || largest < 1e-3 {
            return Int((log10(largest) / 3).rounded(.down)) * 3
        }
        return 0
    }

    /// A y tick label divided by 10^`exponent`, with as many decimals as the
    /// scaled step needs.
    static func yTickLabel(_ value: Double, ticks: AxisTicks, exponent: Int) -> String {
        guard exponent != 0, ticks.step > 0 else { return tickLabel(value, digits: ticks.fractionDigits) }
        return tickLabel(value / pow(10, Double(exponent)), digits: scaledDigits(step: ticks.step, exponent: exponent))
    }

    /// Decimals a tick step needs once divided by 10^`exponent`.
    static func scaledDigits(step: Double, exponent: Int) -> Int {
        guard step > 0, step.isFinite else { return 0 }
        return max(0, -Int(log10(step / pow(10, Double(exponent))).rounded(.down)))
    }

    /// The most decimals `format` prints.
    static let maximumFractionDigits = 12

    /// The y title with the label multiplier appended, "Counts (×10⁶)".
    static func yAxisTitle(_ title: String, exponent: Int) -> String {
        guard exponent != 0 else { return title }
        let superscripts: [Character: Character] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹", "-": "⁻"]
        let power = String(String(exponent).map { superscripts[$0] ?? $0 })
        return "\(title) (×10\(power))"
    }

    static let majorTickLength = 4.0
    static let minorTickLength = 2.0

    /// Unlabelled ticks between the labelled ones: steps of 1 × 10ⁿ split in
    /// five, 2 × 10ⁿ in four and 5 × 10ⁿ in five. None when they would stand
    /// closer than 5 pt (`length` is the axis length in points).
    static func minorTickValues(_ ticks: AxisTicks, in range: ClosedRange<Double>, length: Double) -> [Double] {
        let step = ticks.step
        let span = range.upperBound - range.lowerBound
        guard step > 0, span > 0, length > 0, step.isFinite else { return [] }
        let magnitude = pow(10, log10(step).rounded(.down))
        let divisions = (step / magnitude).rounded() == 2 ? 4.0 : 5.0
        let minor = step / divisions
        guard minor / span * length >= 5, span / minor <= 500 else { return [] }
        var values: [Double] = []
        var k = (range.lowerBound / minor).rounded(.up)
        let last = (range.upperBound / minor).rounded(.down)
        while k <= last {
            // Skip every one that lands on a labelled tick.
            if Int(k.truncatingRemainder(dividingBy: divisions)) != 0 { values.append(k * minor) }
            k += 1
        }
        return values
    }

    /// Tick label text: ``format(_:digits:)`` with a real minus sign (U+2212),
    /// which is as wide as a digit, instead of the shorter hyphen.
    public static func tickLabel(_ value: Double, digits: Int) -> String {
        let text = format(value, digits: digits)
        return text.hasPrefix("-") ? "\u{2212}" + text.dropFirst() : text
    }

    /// Tick and peak label text: fixed decimals, no grouping, never "-0".
    public static func format(_ value: Double, digits: Int) -> String {
        let value = abs(value) < 1e-12 ? 0 : value
        let text = String(format: "%.\(max(0, min(digits, maximumFractionDigits)))f", value)
        // A value that rounds to zero prints without a sign.
        if text.hasPrefix("-"), Double(text) == 0 { return String(text.dropFirst()) }
        return text
    }
}
