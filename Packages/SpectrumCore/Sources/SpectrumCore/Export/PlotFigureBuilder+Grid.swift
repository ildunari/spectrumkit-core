import Foundation

// The frame, ticks, tick labels and grid, and the plot area's background fill. The
// grid follows the plot style (`PlotStyleSettings`): its pattern, its color and,
// when the person fixed one, its step. A fixed step puts a grid line and a tick on
// every multiple of it and labels only as many of them as have room, so a fine
// grid does not pile labels on each other.
extension PlotFigureBuilder {
    /// One axis's ticks and grid lines.
    public struct AxisGrid: Sendable, Hashable {
        /// The ticks that carry a label.
        public var labelled: AxisTicks
        /// Every grid line: the labelled ticks, plus with a fixed step the
        /// unlabelled multiples between them.
        public var lines: [Double]
        /// With a fixed step, the unlabelled multiples, drawn as short ticks; nil
        /// places minor ticks between the labelled ones as usual.
        public var fixedMinor: [Double]?

        public init(labelled: AxisTicks, lines: [Double]? = nil, fixedMinor: [Double]? = nil) {
            self.labelled = labelled
            self.lines = lines ?? labelled.values
            self.fixedMinor = fixedMinor
        }
    }

    /// Dash pattern for grid lines in a style, in points: dots of one point, or
    /// four-point dashes.
    public static func gridDash(_ style: GridStyle?) -> [Double] {
        switch style ?? .solid {
        case .solid: []
        case .dotted: [1, 2]
        case .dashed: [4, 3]
        }
    }

    /// The grid's color: the person's, or the asset grid color.
    var gridColor: FigureColor { plotStyle.gridColor.map(FigureColor.literal) ?? .grid }

    /// The x ticks and grid of the bottom panel's window.
    func xAxisGrid(mapping: PlotMapping) -> AxisGrid {
        let width = plotFrame.width
        let auto = NiceTicks.ticks(in: mapping.viewport.x, targetCount: max(4, Int(width / 90)), minimumCount: width >= 200 ? 4 : 2, maximumCount: max(2, Int(width / 40)))
        guard let step = plotStyle.gridSpacing?.x else { return AxisGrid(labelled: auto) }
        // Labels need their own width apart, judged from the widest automatic one.
        let font = tickLabelFont
        let widest = auto.values.map { measured(Self.tickLabel($0, digits: auto.fractionDigits), font) }.max() ?? 30
        return Self.fixedGrid(step: step, range: mapping.viewport.x, length: mapping.frame.width, labelGap: widest + 14) ?? AxisGrid(labelled: auto)
    }

    /// A panel's y ticks and grid.
    func yAxisGrid(for mapping: PlotMapping) -> AxisGrid {
        let auto = Self.yTicks(for: mapping)
        guard let step = plotStyle.gridSpacing?.y else { return AxisGrid(labelled: auto) }
        return Self.fixedGrid(step: step, range: mapping.viewport.y, length: mapping.frame.height, labelGap: tickLabelFont.lineHeight + 6) ?? AxisGrid(labelled: auto)
    }

    /// The most grid lines a fixed step may draw across an axis; past it (or closer
    /// than three points apart) the axis keeps its automatic ticks.
    static let maximumFixedGridLines = 1000

    /// Grid lines on every multiple of `step` inside `range`, with a label on every
    /// n-th multiple so labels stand at least `labelGap` points apart. Nil when the
    /// step is unusable for an axis `length` points long.
    static func fixedGrid(step: Double, range: ClosedRange<Double>, length: Double, labelGap: Double) -> AxisGrid? {
        let span = range.upperBound - range.lowerBound
        guard step.isFinite, step > 0, span > 0, span.isFinite, length > 0 else { return nil }
        let spacing = step / span * length
        let first = (range.lowerBound / step - 1e-9).rounded(.up), last = (range.upperBound / step + 1e-9).rounded(.down)
        // Past 2^52 consecutive multiples are no longer distinct doubles (k + 1 == k),
        // so a narrow window far from zero keeps its automatic ticks.
        guard spacing >= 3, last >= first, last - first < Double(maximumFixedGridLines),
              abs(first) < 4e15, abs(last) < 4e15 else { return nil }
        let every = max(1, Int((labelGap / spacing).rounded(.up)))
        var lines: [Double] = [], labelled: [Double] = [], minor: [Double] = []
        var k = first
        while k <= last {
            let value = k * step
            lines.append(value)
            // Multiples of `every` steps, so labels land on round values of the step.
            if Int(k.truncatingRemainder(dividingBy: Double(every))) == 0 { labelled.append(value) } else { minor.append(value) }
            k += 1
        }
        if labelled.isEmpty, let middle = lines.dropFirst(lines.count / 2).first {
            labelled = [middle]
            minor.removeAll { $0 == middle }
        }
        let labelStep = step * Double(every)
        return AxisGrid(labelled: AxisTicks(values: labelled, step: labelStep, fractionDigits: fractionDigits(for: labelStep)), lines: lines, fixedMinor: minor)
    }

    /// The fewest decimals that print every multiple of `step` exactly (at most
    /// ``maximumFractionDigits``).
    static func fractionDigits(for step: Double) -> Int {
        for digits in 0...maximumFractionDigits {
            let scaled = step * pow(10, Double(digits))
            // A step that would print as 0 needs more digits however close it is.
            if abs(scaled) >= 0.5, abs(scaled - scaled.rounded()) <= 1e-6 * abs(scaled) { return digits }
        }
        return maximumFractionDigits
    }

    // MARK: Drawing

    /// The plot area filled with the style's background color, behind everything
    /// in it; one fill per panel, so a stacked plot's gaps stay the figure's.
    func plotBackgroundElements() -> [FigureElement] {
        if drawsPlotBackground, let color = plotStyle.backgroundColor {
            return panels.map { .fill(.rect($0.mapping.frame), FigurePaint(.literal(color))) }
        }
        // The Waterfall fill is painted in the figure background's color, so the plot
        // area takes it too: the filled shapes then merge with the area around them.
        guard fillsUnderTraces else { return [] }
        return panels.map { .fill(.rect($0.mapping.frame), FigurePaint(.background)) }
    }

    func frameAndGrid(panel: Panel, xTicks: AxisGrid) -> [FigureElement] {
        let mapping = panel.mapping
        let frame = mapping.frame
        let yGrid = yAxisGrid(for: mapping)
        let yTicks = yGrid.labelled
        let exponent = yLabelExponent
        var elements: [FigureElement] = []

        if showsGrid, style.drawsGrid {
            var grid = FigurePath()
            for value in xTicks.lines {
                let x = aligned(mapping.viewX(value), width: gridLineWidth)
                grid.addLine(from: PlotPoint(x: x, y: frame.minY), to: PlotPoint(x: x, y: frame.maxY))
            }
            for value in yGrid.lines {
                let y = aligned(mapping.viewY(value), width: gridLineWidth)
                grid.addLine(from: PlotPoint(x: frame.minX, y: y), to: PlotPoint(x: frame.maxX, y: y))
            }
            elements.append(.stroke(grid, FigurePaint(gridColor), FigureStroke(width: gridLineWidth, dash: Self.gridDash(plotStyle.gridStyle))))
        }

        // Tick marks outside the frame (inside it in the publication style; minor
        // ones shorter), then the frame itself.
        let tickSign = style.ticksPointInward ? -1.0 : 1.0
        let axisPaint = FigurePaint(style.axisColor)
        let tickFont = tickLabelFont
        var ticks = FigurePath()
        for value in xTicks.labelled.values {
            let x = aligned(mapping.viewX(value))
            ticks.addLine(from: PlotPoint(x: x, y: frame.maxY), to: PlotPoint(x: x, y: frame.maxY + tickSign * Self.majorTickLength))
        }
        let xMinor = xTicks.fixedMinor ?? Self.minorTickValues(xTicks.labelled, in: mapping.viewport.x, length: frame.width)
        for value in xMinor {
            let x = aligned(mapping.viewX(value))
            ticks.addLine(from: PlotPoint(x: x, y: frame.maxY), to: PlotPoint(x: x, y: frame.maxY + tickSign * Self.minorTickLength))
        }
        let yMinor = yGrid.fixedMinor ?? Self.minorTickValues(yTicks, in: mapping.viewport.y, length: frame.height)
        for value in yMinor {
            let y = aligned(mapping.viewY(value))
            ticks.addLine(from: PlotPoint(x: frame.minX - tickSign * Self.minorTickLength, y: y), to: PlotPoint(x: frame.minX, y: y))
        }
        for value in yTicks.values {
            let y = aligned(mapping.viewY(value))
            ticks.addLine(from: PlotPoint(x: frame.minX - tickSign * Self.majorTickLength, y: y), to: PlotPoint(x: frame.minX, y: y))
            elements.append(.text(FigureText(
                Self.yTickLabel(value, ticks: yTicks, exponent: exponent),
                at: PlotPoint(x: frame.minX - 7, y: y),
                anchor: .trailing,
                font: tickFont,
                paint: FigurePaint(style.tickLabelColor)
            )))
        }
        elements.append(.stroke(ticks, axisPaint, FigureStroke(width: 1)))
        elements.append(frameElement(frame))
        return elements
    }

    /// The 1 pt frame drawn just inside the plot area, its edges on device pixels.
    /// The Waterfall's fill draws it again over the filled shapes.
    func frameElement(_ frame: PlotRect) -> FigureElement {
        let left = aligned(frame.minX + 0.5), right = aligned(frame.maxX - 0.5)
        let top = aligned(frame.minY + 0.5), bottom = aligned(frame.maxY - 0.5)
        let inset = PlotRect(x: left, y: top, width: right - left, height: bottom - top)
        return .stroke(.rect(inset), FigurePaint(style.axisColor), FigureStroke(width: 1))
    }

    func xLabels(mapping: PlotMapping, ticks: AxisGrid) -> [FigureElement] {
        let font = tickLabelFont
        return ticks.labelled.values.map { value in
            .text(FigureText(
                Self.tickLabel(value, digits: ticks.labelled.fractionDigits),
                at: PlotPoint(x: mapping.viewX(value), y: mapping.frame.maxY + 7),
                anchor: .top,
                font: font,
                paint: FigurePaint(style.tickLabelColor)
            ))
        }
    }

    /// Every tick label the figure draws, y then x, for sizing the margins
    /// around the plot (``frameInsets(plotStyle:sceneFamily:yLabels:xLabels:measure:)``).
    public func tickLabelStrings() -> (y: [String], x: [String]) {
        guard let bottom = panels.last else { return ([], []) }
        let exponent = yLabelExponent
        let y = panels.flatMap { panel in
            let ticks = yAxisGrid(for: panel.mapping).labelled
            return ticks.values.map { Self.yTickLabel($0, ticks: ticks, exponent: exponent) }
        }
        let xTicks = xAxisGrid(mapping: bottom.mapping).labelled
        let x = xTicks.values.map { Self.tickLabel($0, digits: xTicks.fractionDigits) }
        return (y, x)
    }
}
