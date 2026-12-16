import Foundation

// The band key of an exported figure: the window names each group letter in the
// band groups card beside the plot, which a figure does not have, so the export
// draws a small box inside the plot with a badge and the group's name per row.

extension PlotFigureBuilder {
    public enum BandKey {
        public static let font = FigureFont.caption
        public static let badgeSize = 13.0
        public static let badgeGap = 6.0
        public static let horizontalPadding = 8.0
        public static let verticalPadding = 6.0
        public static let rowSpacing = 3.0
        public static let cornerRadius = 6.0
        public static let maximumWidth = 260.0
        /// Gap between the key and the plot frame or the band badges.
        public static let inset = 6.0
        public static var rowHeight: Double { max(font.lineHeight, badgeSize) }

        /// Room in a row besides the name: padding, badge and gap.
        static var rowChrome: Double { horizontalPadding * 2 + badgeSize + badgeGap }
        /// A key narrower than this name width is not drawn.
        static let minimumNameWidth = 40.0

        /// The key's size for these name widths, each cut to `limit` (by default the
        /// cap that keeps the key at most ``maximumWidth`` wide).
        public static func boxSize(nameWidths: [Double], limit: Double? = nil) -> (width: Double, height: Double) {
            let widest = min(nameWidths.max() ?? 0, limit ?? PlotFigureBuilder.keyNameLimit)
            let rows = Double(nameWidths.count)
            return (
                horizontalPadding * 2 + badgeSize + badgeGap + widest,
                verticalPadding * 2 + rows * rowHeight + max(rows - 1, 0) * rowSpacing
            )
        }
    }

    /// The bands the key lists: those with a name, in letter order.
    var keyedBands: [BandLabels.Band] {
        (bandLabels?.bands ?? []).filter { !$0.name.isEmpty }
    }

    /// ``bandKeyNameWidths`` when there is one per band.
    private var measuredKeyWidths: [Double]? {
        guard let widths = bandKeyNameWidths, let bands = bandLabels?.bands, widths.count == bands.count else { return nil }
        return zip(bands, widths).filter { !$0.0.name.isEmpty }.map(\.1)
    }

    /// Where the key goes, or nil when there is no key. Of the plot's four inside
    /// corners (the top ones below the group badges) and a grid of places between
    /// them, the one that crosses the fewest trace segments and clears the legend,
    /// the badges, the fit's badges and residual, and the peak markers; places under
    /// a pinned structure card (``bandKeyAvoiding``) are never used, and with none
    /// left there is no key. Ties keep a corner, in bottom-trailing, bottom-leading,
    /// top-trailing, top-leading order, over a place inside the plot.
    public func bandKeyRect() -> PlotRect? {
        guard let bandLabels else { return nil }
        return bandKeyRect(lane: laneLayout(bandLabels))
    }

    func bandKeyRect(lane: LaneLayout) -> PlotRect? {
        let bands = keyedBands
        guard showsBandKey, !bands.isEmpty, let panel = panels.first else { return nil }
        let widths = keyNameWidths(bands)
        // Names are cut to fit a narrow plot (a journal column) as well as the cap.
        func limit(_ frame: PlotRect) -> Double {
            min(Self.keyNameLimit, frame.width - 2 * BandKey.inset - BandKey.rowChrome)
        }
        func fits(_ frame: PlotRect) -> Bool {
            limit(frame) >= BandKey.minimumNameWidth
                && BandKey.boxSize(nameWidths: widths, limit: limit(frame)).height + 2 * BandKey.inset <= frame.height
        }
        // The first panel, or in a stacked figure whose panels are each too short,
        // the whole plot area across them.
        guard let frame = [panel.mapping.frame, plotFrame].first(where: fits) else { return nil }
        let box = BandKey.boxSize(nameWidths: widths, limit: limit(frame))

        let blockers = lane.badges.map(\.rect) + fitBadges().map(\.rect) + (legendRect().map { [$0] } ?? [])
            + (residualRect().map { [$0] } ?? []) + peakMarkRects()
        let badgeBottom = lane.badges.map(\.rect.maxY).max() ?? frame.minY
        let left = frame.minX + BandKey.inset, right = frame.maxX - BandKey.inset - box.width
        let bottom = frame.maxY - BandKey.inset - box.height
        let top = max(frame.minY, badgeBottom) + BandKey.inset
        // Cards are drawn over the key, so a place under one is never used; with
        // every place under a card the key is left out rather than hidden.
        let overlaps = { (a: PlotRect, b: PlotRect) in a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY }
        // The corners first, so a tie keeps the key in a corner; then a grid of
        // places across the plot, because a dense spectrum can run through all four
        // corners while the space under the legend or between bands is empty.
        var places = [(right, bottom), (left, bottom), (right, top), (left, top)]
        if right > left, bottom > top {
            let columns = Self.keyGridSteps, rows = Self.keyGridSteps
            for row in 0...rows {
                for column in 0...columns {
                    let x = left + (right - left) * Double(column) / Double(columns)
                    let y = top + (bottom - top) * Double(row) / Double(rows)
                    places.append((x, y))
                }
            }
        }
        let candidates = places
            .map { PlotRect(x: $0.0, y: $0.1, width: box.width, height: box.height) }
            .filter { $0.minY >= frame.minY && $0.maxY <= frame.maxY }
            .filter { place in !bandKeyAvoiding.contains { overlaps($0, place) } }

        let lines = keyTraceLines()
        let segmentCount = lines.reduce(0) { $0 + max($1.count - 1, 0) }
        // Counting stops once a place is no better than the best so far, so the
        // grid costs little on a dense spectrum.
        func score(_ rect: PlotRect, cap: Int) -> Int {
            if blockers.contains(where: { overlaps($0, rect) }) { return segmentCount + 1 }
            var crossed = 0
            for line in lines {
                for (a, b) in zip(line, line.dropFirst()) where Self.segment(a, b, crosses: rect) {
                    crossed += 1
                    if crossed >= cap { return crossed }
                }
            }
            return crossed
        }
        var best: (rect: PlotRect, score: Int)?
        for place in candidates {
            let value = score(place, cap: best?.score ?? segmentCount + 1)
            if best == nil || value < best!.score { best = (place, value) }
            if best?.score == 0 { break }
        }
        return best?.rect
    }

    /// The fit's residual strip and its label, across the visible fit range, when
    /// the fit draws one.
    private func residualRect() -> PlotRect? {
        guard let fit, fit.showsResidual, let panel = fitPanel(fit) else { return nil }
        let mapping = panel.mapping, frame = mapping.frame
        // The fit range as drawn, through the trace's display x shift.
        let drawn = panel.transform.xRange(fit.range)
        let low = max(drawn.lowerBound, mapping.viewport.x.lowerBound)
        let high = min(drawn.upperBound, mapping.viewport.x.upperBound)
        guard low < high else { return nil }
        let a = max(min(mapping.viewX(low), mapping.viewX(high)), frame.minX)
        let b = min(max(mapping.viewX(low), mapping.viewX(high)), frame.maxX)
        let strip = FitPlotLayout.residualStrip(frameHeight: frame.height)
        let top = frame.maxY - strip.zeroInset - strip.half - FigureFont.caption2.lineHeight
        return PlotRect(x: a, y: top, width: max(b - a, 0), height: frame.maxY - top)
    }

    /// Each trace as drawn, in view coordinates: every point in the panel's x window
    /// plus one neighbour on each side, so a narrow peak or a long segment between
    /// sparse points is not missed. Sorted x is cut to that window by binary search;
    /// the segments beyond it lie outside the frame and cannot cross a place for the
    /// key. A gap (a non-finite value) starts a new line.
    func keyTraceLines() -> [[PlotPoint]] {
        var lines: [[PlotPoint]] = []
        for panel in panels {
            let mapping = panel.mapping
            for index in panel.traceIndices where traces.indices.contains(index) {
                let trace = traces[index]
                let transform = transform(index)
                let count = min(trace.x.count, trace.y.count)
                var line: [PlotPoint] = []
                for i in MinMaxDecimator.visibleIndices(x: trace.x, count: count, xRange: transform.dataXRange(in: mapping.viewport.x), order: trace.order) {
                    let x = trace.x[i], y = trace.y[i]
                    if x.isFinite, y.isFinite {
                        line.append(mapping.viewPoint(transform.point(x: x, y: y)))
                    } else if !line.isEmpty {
                        lines.append(line)
                        line = []
                    }
                }
                if !line.isEmpty { lines.append(line) }
            }
        }
        return lines
    }

    /// Whether the segment from `a` to `b` passes through `rect` (Liang–Barsky clipping).
    static func segment(_ a: PlotPoint, _ b: PlotPoint, crosses rect: PlotRect) -> Bool {
        if max(a.x, b.x) < rect.minX || min(a.x, b.x) > rect.maxX || max(a.y, b.y) < rect.minY || min(a.y, b.y) > rect.maxY { return false }
        let dx = b.x - a.x, dy = b.y - a.y
        var t0 = 0.0, t1 = 1.0
        for (p, q) in [(-dx, a.x - rect.minX), (dx, rect.maxX - a.x), (-dy, a.y - rect.minY), (dy, rect.maxY - a.y)] {
            if p == 0 {
                if q < 0 { return false }
            } else {
                let t = q / p
                if p < 0 { t0 = max(t0, t) } else { t1 = min(t1, t) }
                if t0 > t1 { return false }
            }
        }
        return true
    }

    /// Steps across and down the plot between the corners where the key may also
    /// go when every corner crosses the traces.
    static let keyGridSteps = 8

    /// The widest a name may be inside the key.
    static var keyNameLimit: Double {
        BandKey.maximumWidth - BandKey.horizontalPadding * 2 - BandKey.badgeSize - BandKey.badgeGap
    }

    /// Each keyed band's name width, measured when the app measured it.
    private func keyNameWidths(_ bands: [BandLabels.Band]) -> [Double] {
        measuredKeyWidths ?? bands.map { BandKey.font.estimatedWidth(of: $0.name) }
    }

    /// Names as the key draws them: a name wider than `limit` (by default the cap;
    /// the drawn key passes its own text width) is cut and ends in "…", so it stays
    /// inside the key.
    func keyNames(limit: Double = PlotFigureBuilder.keyNameLimit) -> [String] {
        let bands = keyedBands
        return zip(bands, keyNameWidths(bands)).map { band, width in
            guard width > limit else { return band.name }
            // Estimates scaled to the measured width, so a measured name is cut where it overflows.
            let scale = width / max(BandKey.font.estimatedWidth(of: band.name), 1)
            var characters = Array(band.name)
            while !characters.isEmpty, BandKey.font.estimatedWidth(of: String(characters) + "…") * scale > limit {
                characters.removeLast()
            }
            return String(characters) + "…"
        }
    }

    func bandKeyElements(_ labels: BandLabels, in rect: PlotRect?) -> [FigureElement] {
        guard let rect else { return [] }
        var elements: [FigureElement] = [
            .fill(.roundedRect(rect, cornerRadius: BandKey.cornerRadius), FigurePaint(.background, opacity: FigureLegend.backgroundOpacity)),
            .stroke(
                .roundedRect(PlotRect(x: rect.x + 0.5, y: rect.y + 0.5, width: rect.width - 1, height: rect.height - 1), cornerRadius: BandKey.cornerRadius),
                FigurePaint(.grid), FigureStroke(width: 1)
            ),
        ]
        let radius = BandKey.badgeSize / 2
        var top = rect.minY + BandKey.verticalPadding
        for (band, name) in zip(keyedBands, keyNames(limit: rect.width - BandKey.rowChrome)) {
            let midY = top + BandKey.rowHeight / 2
            let center = PlotPoint(x: rect.minX + BandKey.horizontalPadding + radius, y: midY)
            let color = FigureColor.marker(band.marker)
            elements.append(.fill(.circle(center: center, radius: radius), FigurePaint(color, opacity: 0.2)))
            elements.append(.stroke(.circle(center: center, radius: radius - 0.5), FigurePaint(color, opacity: 0.7), FigureStroke(width: 1)))
            elements.append(.text(FigureText(
                band.letter, at: center, anchor: .center,
                font: FigureFont(size: 9, weight: .semibold, monospacedDigits: true), paint: FigurePaint(.text)
            )))
            elements.append(.text(FigureText(
                name, at: PlotPoint(x: center.x + radius + BandKey.badgeGap, y: midY),
                anchor: FigureAnchor(x: 0, y: 0.5), font: BandKey.font, paint: FigurePaint(.text)
            )))
            top += BandKey.rowHeight + BandKey.rowSpacing
        }
        return elements
    }
}
