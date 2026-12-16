import Foundation

// The plot title, the axis titles, the fonts the plot style picks for each kind of
// text, and the margins around the plot that keep all of it inside the figure.
// The screen (`PlotLayout`), the app's exports and the command line size the plot
// frame with ``plotFrame(width:height:plotStyle:sceneFamily:measure:panels:)``, so
// a larger tick font or a title moves the axes in the same way everywhere.
extension PlotFigureBuilder {
    /// Measures a string's width in a font, in points. The app measures with the
    /// real font; without one, ``estimatedMeasure`` uses `FigureFont.estimatedWidth`.
    public typealias TextMeasure = @Sendable (String, FigureFont) -> Double

    /// Widths from `FigureFont.estimatedWidth`, for the command line and tests.
    public static let estimatedMeasure: TextMeasure = { $1.estimatedWidth(of: $0) }

    // MARK: Fonts

    /// Tick labels: the style's tick font with same-width digits, or 10 pt.
    var tickLabelFont: FigureFont {
        plotStyle.tickLabelFont.map { FigureFont($0, monospacedDigits: true) } ?? .tickLabel
    }

    /// Axis titles: the style's font, or 11 pt medium.
    var axisTitleFont: FigureFont { Self.axisTitleFont(plotStyle) }

    static func axisTitleFont(_ style: PlotStyleSettings) -> FigureFont {
        style.axisTitleFont.map { FigureFont($0) } ?? .axisTitle
    }

    /// The plot title: the axis title font two points larger, at least semibold.
    static func titleFont(_ style: PlotStyleSettings) -> FigureFont {
        var font = axisTitleFont(style)
        font.size += 2
        if font.weight == .regular || font.weight == .medium { font.weight = .semibold }
        return font
    }

    /// Legend names: the style's legend font, or 10 pt.
    public var legendFont: FigureFont {
        plotStyle.legendFont.map { FigureFont($0) } ?? FigureLegend.font
    }

    /// Text notes: the style's note font, or 11 pt.
    var noteFont: FigureFont {
        plotStyle.noteFont.map { FigureFont($0) } ?? FigureFont(size: 11)
    }

    // MARK: Titles

    /// Whether the axis titles are drawn.
    var showsAxisTitles: Bool { plotStyle.showsAxisTitles != false }

    /// The x title drawn: the person's, or the unit's.
    public var shownXAxisTitle: String { plotStyle.xAxisTitle ?? xAxisTitle }

    /// The y title drawn, with the tick labels' multiplier appended either way.
    public var shownYAxisTitle: String { Self.yAxisTitle(plotStyle.yAxisTitle ?? yAxisTitle, exponent: yLabelExponent) }

    func axisTitles() -> [FigureElement] {
        guard showsAxisTitles else { return [] }
        let font = axisTitleFont
        // Cut with an ellipsis to the figure's width (x) and height (y), so a long
        // custom title never runs off the canvas.
        let xTitle = shownXAxisTitle, yTitle = shownYAxisTitle
        let xFitted = FigureLegend.fitted(xTitle, width: measured(xTitle, font), limit: max(width - 2 * Self.outerMargin, 0), font: font)
        let yFitted = FigureLegend.fitted(yTitle, width: measured(yTitle, font), limit: max(height - 2 * Self.outerMargin, 0), font: font)
        let xCenter = Self.clampedCenter((plotFrame.minX + plotFrame.width / 2), halfWidth: measured(xFitted, font) / 2, span: width)
        let yCenter = Self.clampedCenter(plotFrame.minY + plotFrame.height / 2, halfWidth: measured(yFitted, font) / 2, span: height)
        return [
            .text(FigureText(
                xFitted,
                at: PlotPoint(x: xCenter, y: height - Self.outerMargin),
                anchor: .bottom,
                font: font,
                paint: FigurePaint(style.axisTitleColor)
            )),
            .text(FigureText(
                yFitted,
                at: PlotPoint(x: Self.outerMargin, y: yCenter),
                anchor: .top,
                font: font,
                paint: FigurePaint(style.axisTitleColor),
                rotation: -90
            )),
        ]
    }

    /// The plot title centered over the axes box, when the style shows one.
    func titleElements() -> [FigureElement] {
        guard let title = plotStyle.visibleTitle else { return [] }
        let font = Self.titleFont(plotStyle)
        // Cut to the figure's width so a long title never runs off it.
        let room = max(width - 2 * Self.outerMargin, 0)
        let fitted = FigureLegend.fitted(title, width: measured(title, font), limit: room, font: font)
        let center = Self.clampedCenter((plotFrame.minX + plotFrame.width / 2), halfWidth: min(measured(fitted, font), room) / 2, span: width)
        return [.text(FigureText(
            fitted,
            at: PlotPoint(x: center, y: plotFrame.minY - Self.titleGap),
            anchor: .bottom,
            font: font,
            paint: FigurePaint(style.axisTitleColor)
        ))]
    }

    /// `center` (the axes box's middle) moved in only as far as a text `halfWidth`
    /// either side needs to stay inside `0…span` less the outer margin.
    static func clampedCenter(_ center: Double, halfWidth: Double, span: Double) -> Double {
        let low = outerMargin + halfWidth, high = span - outerMargin - halfWidth
        guard low <= high else { return span / 2 }
        return min(max(center, low), high)
    }

    // MARK: Margins

    /// The space between the figure's edge and the outermost text.
    static let outerMargin = 4.0
    /// Between the title's baseline box and the top of the axes box.
    static let titleGap = 6.0

    /// The space around the axes box.
    public struct FrameInsets: Sendable, Hashable {
        public var left: Double
        public var right: Double
        public var top: Double
        public var bottom: Double

        public init(left: Double, right: Double, top: Double, bottom: Double) {
            self.left = left
            self.right = right
            self.top = top
            self.bottom = bottom
        }
    }

    /// The narrowest a y label column is taken to be, so the axes do not move for
    /// short labels; with the default fonts it gives the plot's 64 pt left margin.
    static let minimumYLabelWidth = 32.7

    /// The margins around the axes for these labels in the style's fonts: room
    /// for the title above, the x labels and title below, the y labels and title
    /// on the left, and half the last x label on the right. With the default fonts
    /// and short labels this is the screen's 64, 16, 12 and 46 points.
    public static func frameInsets(
        plotStyle: PlotStyleSettings, yLabels: [String] = [], xLabels: [String] = [], measure: TextMeasure = estimatedMeasure
    ) -> FrameInsets {
        let tick = plotStyle.tickLabelFont.map { FigureFont($0, monospacedDigits: true) } ?? .tickLabel
        let axis = axisTitleFont(plotStyle)
        let titles = plotStyle.showsAxisTitles != false
        let widestY = yLabels.map { measure($0, tick) }.max() ?? 0
        let lastX = xLabels.map { measure($0, tick) }.max() ?? 0
        // The top y label is centered on the frame's top edge, half above it.
        var top = max(12, tick.lineHeight / 2 + 2)
        if plotStyle.visibleTitle != nil { top += titleFont(plotStyle).lineHeight + titleGap }
        let bottom = 7 + tick.lineHeight + (titles ? 7.7 + axis.lineHeight + outerMargin : 6)
        // Grown in 6 pt steps, so the axes do not twitch as labels change while zooming.
        let labels = max(widestY, minimumYLabelWidth)
        let left = outerMargin + (titles ? axis.lineHeight + 6 : 0) + minimumYLabelWidth
            + ((labels - minimumYLabelWidth) / 6).rounded(.up) * 6 + 7
        // A label centered on the last tick may reach to 2 pt from the edge.
        let overhang = lastX / 2 + 2
        let right = overhang <= 16 ? 16 : (overhang / 6).rounded(.up) * 6
        return FrameInsets(left: left, right: right, top: top, bottom: bottom)
    }

    /// The axes box for a figure `width × height`, and the panels `panels` lays out
    /// in it: laid out once with the margins the fonts need, then again when the
    /// tick labels drawn there need a wider left or right margin.
    public static func plotFrame(
        width: Double, height: Double, plotStyle: PlotStyleSettings, measure: TextMeasure = estimatedMeasure,
        panels: (PlotRect) -> [Panel]
    ) -> (frame: PlotRect, panels: [Panel]) {
        func frame(_ insets: FrameInsets) -> PlotRect {
            // A small figure with large fonts keeps at least a sliver of axes box
            // inside it: each margin takes at most 45 % of its side.
            let left = min(insets.left, width * 0.45), right = min(insets.right, width * 0.45)
            let top = min(insets.top, height * 0.45), bottom = min(insets.bottom, height * 0.45)
            return PlotRect(x: left, y: top, width: max(width - left - right, 1), height: max(height - top - bottom, 1))
        }
        let first = frameInsets(plotStyle: plotStyle, measure: measure)
        let firstFrame = frame(first)
        let firstPanels = panels(firstFrame)
        var probe = PlotFigureBuilder(width: width, height: height, plotFrame: firstFrame, panels: firstPanels, traces: [], xAxisTitle: "", yAxisTitle: "")
        probe.plotStyle = plotStyle
        let labels = probe.tickLabelStrings()
        let fitted = frameInsets(plotStyle: plotStyle, yLabels: labels.y, xLabels: labels.x, measure: measure)
        guard fitted != first else { return (firstFrame, firstPanels) }
        let fittedFrame = frame(fitted)
        return (fittedFrame, panels(fittedFrame))
    }
}
