import Foundation

// The fit layer of an exported figure: what `PlotFitLayer` draws on screen
// (components, envelope, fitted baseline, fit range, C1 … badges and residual),
// without the drag handles or the selected component's emphasis.

extension PlotFigureBuilder {
    /// Component outlines are dashed: the seven-hue palette shares its hues with the
    /// component colors, so a component over a spectrum of the same hue still reads
    /// as a separate line.
    public static let fitComponentDash: [Double] = [4, 2]

    /// A fit over one trace, in data coordinates in the fit's own unit.
    public struct FitLayer: Sendable, Hashable {
        public var traceIndex: Int
        /// The unit the fit was made in; curves are converted when the plot shows another.
        public var fitUnit: YUnit
        /// The unit the plot shows.
        public var displayUnit: YUnit
        public var range: ClosedRange<Double>
        /// Components in plot order; each one's number is its index plus one.
        public var components: [FitComponent]
        public var baseline: FitBaselineResult?
        /// False while the components still hold starting values: the envelope is dashed.
        public var isFitted: Bool
        public var showsComponents: Bool
        public var showsResidual: Bool

        public init(
            traceIndex: Int, fitUnit: YUnit, displayUnit: YUnit, range: ClosedRange<Double>,
            components: [FitComponent], baseline: FitBaselineResult? = nil, isFitted: Bool = true,
            showsComponents: Bool = true, showsResidual: Bool = true
        ) {
            self.traceIndex = traceIndex
            self.fitUnit = fitUnit
            self.displayUnit = displayUnit
            self.range = range
            self.components = components
            self.baseline = baseline
            self.isFitted = isFitted
            self.showsComponents = showsComponents
            self.showsResidual = showsResidual
        }
    }

    /// The panel that holds the fit's trace, with the trace's offset.
    func fitPanel(_ fit: FitLayer) -> (mapping: PlotMapping, transform: TraceTransform)? {
        guard traces.indices.contains(fit.traceIndex),
              let panel = panels.first(where: { $0.traceIndices.contains(fit.traceIndex) }) else { return nil }
        return (panel.mapping, transform(fit.traceIndex))
    }

    /// The fit's C1, C2 … badges as the export draws them; empty without a fit or
    /// with components hidden. Band peak numbers keep clear of these.
    func fitBadges() -> [FitPlotLayout.Badge] {
        guard let fit, fit.showsComponents, let panel = fitPanel(fit) else { return [] }
        return FitPlotLayout.badges(
            components: fit.components, baseline: fit.baseline, fitUnit: fit.fitUnit, displayUnit: fit.displayUnit,
            mapping: panel.mapping, transform: panel.transform
        )
    }

    func fitElements() -> [FigureElement] {
        guard let fit, let panel = fitPanel(fit) else { return [] }
        let mapping = panel.mapping, transform = panel.transform
        let frame = mapping.frame
        var elements = fitRange(fit, mapping: mapping, transform: transform)

        let visible = transform.dataXRange(in: mapping.viewport.x)
        let low = max(fit.range.lowerBound, visible.lowerBound)
        let high = min(fit.range.upperBound, visible.upperBound)
        guard low < high else { return elements }
        let columns = max(Int(frame.width * decimationScale / 2), 64)
        let xs = (0...columns).map { low + (high - low) * Double($0) / Double(columns) }
        let bases = xs.map { fit.baseline?.value(at: $0) ?? 0 }
        let display = { (y: Double) in FitPlotLayout.display(y, from: fit.fitUnit, to: fit.displayUnit) }
        let point = { (x: Double, y: Double) in mapping.viewPoint(transform.point(x: x, y: y)) }

        // Runs of points where the curve has a value in the plot's unit.
        func polyline(_ ys: [Double]) -> FigurePath {
            var subpaths: [[PlotPoint]] = []
            var run: [PlotPoint] = []
            for (x, y) in zip(xs, ys) {
                if let value = display(y) {
                    run.append(point(x, value))
                } else if !run.isEmpty {
                    subpaths.append(run)
                    run = []
                }
            }
            if !run.isEmpty { subpaths.append(run) }
            return FigurePath(subpaths: subpaths)
        }

        var children: [FigureElement] = []
        if fit.showsComponents {
            for (number, component) in fit.components.enumerated() {
                let tops = zip(xs, bases).map { x, base in base + (component.value(at: x) ?? 0) }
                // The component's area shaded down to the baseline, outlined in its color.
                var outline: [PlotPoint] = []
                for (x, y) in zip(xs, tops) { if let v = display(y) { outline.append(point(x, v)) } }
                for (x, y) in zip(xs, bases).reversed() { if let v = display(y) { outline.append(point(x, v)) } }
                let color = FigureColor.fitComponent(number)
                children.append(.fill(FigurePath(subpaths: [outline], isClosed: true), FigurePaint(color, opacity: 0.13)))
                children.append(.stroke(polyline(tops), FigurePaint(color), FigureStroke(width: 1.25, dash: Self.fitComponentDash, isRound: true)))
            }
        }

        // Envelope: components plus baseline.
        let totals = zip(xs, bases).map { x, base in
            base + fit.components.reduce(0) { $0 + ($1.value(at: x) ?? 0) }
        }
        if fit.baseline != nil {
            children.append(.stroke(polyline(bases), FigurePaint(.fitEnvelope, opacity: 0.6), FigureStroke(width: 1, dash: [2, 3])))
        }
        children.append(.stroke(polyline(totals), FigurePaint(.fitEnvelope), FigureStroke(width: 1.75, dash: fit.isFitted ? [] : [6, 4], isRound: true)))

        for badge in fitBadges() {
            let rect = badge.rect
            children.append(.fill(.roundedRect(rect, cornerRadius: rect.height / 2), FigurePaint(.fitComponent(badge.number))))
            children.append(.text(FigureText(
                FitPlotLayout.badgeLabel(number: badge.number + 1),
                at: PlotPoint(x: rect.minX + rect.width / 2, y: rect.minY + rect.height / 2),
                anchor: .center,
                font: FigureFont(size: FigureFont.caption2.size, weight: .bold, monospacedDigits: true),
                paint: FigurePaint(.fitBadgeText)
            )))
        }
        if fit.showsResidual {
            children += residual(fit, mapping: mapping, transform: transform, low: low, high: high, columns: columns)
        }
        elements.append(.clipped(frame, children))
        return elements
    }

    /// Thin edges at the fit range, with the outside dimmed a little.
    private func fitRange(_ fit: FitLayer, mapping: PlotMapping, transform: TraceTransform) -> [FigureElement] {
        let frame = mapping.frame
        let a = mapping.viewX(transform.x(fit.range.lowerBound)), b = mapping.viewX(transform.x(fit.range.upperBound))
        let left = min(a, b), right = max(a, b)
        var elements: [FigureElement] = []
        for (lo, hi) in [(frame.minX, min(left, frame.maxX)), (max(right, frame.minX), frame.maxX)] where hi > lo {
            elements.append(.fill(.rect(PlotRect(x: lo, y: frame.minY, width: hi - lo, height: frame.height)), FigurePaint(.text, opacity: 0.035)))
        }
        var edges = FigurePath()
        for x in [left, right] where x >= frame.minX && x <= frame.maxX {
            edges.addLine(from: PlotPoint(x: x, y: frame.minY), to: PlotPoint(x: x, y: frame.maxY))
        }
        if !edges.isEmpty {
            elements.append(.stroke(edges, FigurePaint(.fitEnvelope, opacity: 0.45), FigureStroke(width: 1, dash: [4, 3])))
        }
        return elements
    }

    /// What the plot shows minus the envelope, at the trace's own points, around a
    /// zero line near the bottom of the panel. Drawn at the plot's y scale, or
    /// scaled down by a stated factor when it would leave its strip. The visible
    /// samples are reduced only after the residual is computed at each
    /// (`FitPlotLayout.residualSamples`), so narrow misfits stay visible.
    private func residual(_ fit: FitLayer, mapping: PlotMapping, transform: TraceTransform, low: Double, high: Double, columns: Int) -> [FigureElement] {
        let trace = traces[fit.traceIndex]
        let frame = mapping.frame
        // `columns` is one per two pixels; reduce on every pixel column.
        let samples = FitPlotLayout.residualSamples(
            x: trace.x, y: trace.y, order: trace.order, fitRange: fit.range, window: transform.dataXRange(in: mapping.viewport.x), columns: columns * 2
        ) { x in
            let base = fit.baseline?.value(at: x) ?? 0
            let total = base + fit.components.reduce(0) { $0 + ($1.value(at: x) ?? 0) }
            return FitPlotLayout.display(total, from: fit.fitUnit, to: fit.displayUnit)
        }
        guard samples.points.count > 1 else { return [] }

        let strip = FitPlotLayout.residualStrip(frameHeight: frame.height)
        let zeroY = frame.maxY - strip.zeroInset
        let pointsPerUnit = frame.height / max(mapping.viewport.ySpan, .ulpOfOne)
        // A display offset's y scale stretches the residual as it does the trace.
        let scale = abs(transform.yScale)
        let factor = FitPlotLayout.residualFactor(largest: samples.largest * pointsPerUnit * scale, room: strip.half)
        let curve = FigurePath(subpaths: [samples.points.map { PlotPoint(x: mapping.viewX(transform.x($0.x)), y: zeroY - $0.y * transform.yScale * pointsPerUnit * factor) }])

        let left = max(mapping.viewX(transform.x(low)), frame.minX), right = min(mapping.viewX(transform.x(high)), frame.maxX)
        let zero = FigurePath.line(from: PlotPoint(x: min(left, right), y: zeroY), to: PlotPoint(x: max(left, right), y: zeroY))
        let title = factor < 1 ? "Residual ×" + String(format: "%g", factor) : "Residual"
        let font = FigureFont.caption2
        let width = font.estimatedWidth(of: title)
        let x = min(max(min(left, right) + 4, frame.minX + 2), frame.maxX - width - 2)
        return [
            .stroke(zero, FigurePaint(.fitResidual, opacity: 0.6), FigureStroke(width: 0.75, dash: [3, 3])),
            .stroke(curve, FigurePaint(.fitResidual), FigureStroke(width: 1, isRound: true)),
            .text(FigureText(title, at: PlotPoint(x: x, y: zeroY - strip.half), anchor: FigureAnchor(x: 0, y: 1), font: font, paint: FigurePaint(.secondaryText))),
        ]
    }
}
