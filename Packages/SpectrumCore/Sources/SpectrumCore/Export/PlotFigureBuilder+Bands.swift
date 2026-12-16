import Foundation

// The band layers of an exported figure: the shaded regions `PlotBandShadingLayer`
// draws behind the traces, the group badges and range bars `BandLane` draws along
// the top of the plot, and the matched-peak numbers `BandPeakLabels` draws on the
// subject trace. Selection emphasis, pulses, the "+N" menu's contents and hover
// help stay on screen. The groups card that names each letter becomes a small
// band key inside the plot (`PlotFigureBuilder+BandKey.swift`).

extension PlotFigureBuilder {
    /// A band region shaded in every panel: a span, or a dashed line at a position.
    public struct BandShade: Sendable, Hashable {
        /// Shaded span in the x unit; nil draws a dashed line at ``position``.
        public var extent: ClosedRange<Double>?
        public var position: Double
        public var marker: FigureMarker

        public init(extent: ClosedRange<Double>?, position: Double, marker: FigureMarker) {
            self.extent = extent
            self.position = position
            self.marker = marker
        }
    }

    /// The shown band groups and the peaks they were matched on.
    public struct BandLabels: Sendable, Hashable {
        public struct Band: Sendable, Hashable {
            public var id: String
            /// "A" for the first group, as the plot and the groups card name it.
            public var letter: String
            /// The group's name ("Ester C=O"), for the band key; empty leaves the
            /// band out of the key.
            public var name: String
            public var extent: ClosedRange<Double>?
            public var position: Double
            public var marker: FigureMarker
            /// Higher-confidence badges are placed first when the lane is crowded.
            public var confidence: Double

            public init(id: String, letter: String, name: String = "", extent: ClosedRange<Double>?, position: Double, marker: FigureMarker, confidence: Double) {
                self.id = id
                self.letter = letter
                self.name = name
                self.extent = extent
                self.position = position
                self.marker = marker
                self.confidence = confidence
            }
        }

        public struct Peak: Sendable, Hashable {
            public var number: Int
            public var position: Double
            /// The first group that uses the peak; nil draws it in the secondary color.
            public var marker: FigureMarker?

            public init(number: Int, position: Double, marker: FigureMarker?) {
                self.number = number
                self.position = position
                self.marker = marker
            }
        }

        /// The trace the peaks are numbered on (the band report's subject); nil
        /// leaves the peak numbers out.
        public var traceIndex: Int?
        /// In lettered order, high to low wavenumber.
        public var bands: [Band]
        public var peaks: [Peak]

        public init(traceIndex: Int?, bands: [Band], peaks: [Peak]) {
            self.traceIndex = traceIndex
            self.bands = bands
            self.peaks = peaks
        }

        // Sizes the on-screen views use (BandLane, BandNumberBadge, BandPeakLabels).
        public static let maxRows = 2
        public static let rowHeight = 19.0
        /// Gap between the plot's top edge and the first row of badges.
        public static let topInset = 4.0
        /// The range bars' center above the plot frame, inside its top margin.
        public static let rangeInset = 6.0
        public static let badgeSize = 17.0
        public static let peakNumberHeight = 13.0
        public static func peakNumberWidth(_ number: Int) -> Double { number < 10 ? 13 : 19 }
        /// Rise of a peak number above the peak top, and between stacked numbers.
        public static let peakNumberRise = 11.0
    }

    // MARK: Shading

    /// Marker-colored regions at 13 % opacity in every panel, behind the traces.
    func bandShadeElements() -> [FigureElement] {
        guard !bandShades.isEmpty else { return [] }
        var elements: [FigureElement] = []
        for panel in panels {
            let mapping = panel.mapping
            let frame = mapping.frame
            for shade in bandShades {
                let color = FigureColor.marker(shade.marker)
                if let extent = shade.extent {
                    let a = mapping.viewX(extent.lowerBound), b = mapping.viewX(extent.upperBound)
                    // At least 2 pt wide, so a narrow band stays visible when zoomed out.
                    let width = max(abs(b - a), 2)
                    let lo = max((a + b) / 2 - width / 2, frame.minX), hi = min((a + b) / 2 + width / 2, frame.maxX)
                    guard hi > lo else { continue }
                    elements.append(.fill(.rect(PlotRect(x: lo, y: frame.minY, width: hi - lo, height: frame.height)), FigurePaint(color, opacity: 0.13)))
                } else {
                    let x = mapping.viewX(shade.position)
                    guard x >= frame.minX, x <= frame.maxX else { continue }
                    let line = FigurePath.line(from: PlotPoint(x: x, y: frame.minY), to: PlotPoint(x: x, y: frame.maxY))
                    elements.append(.stroke(line, FigurePaint(color, opacity: 0.7), FigureStroke(width: 1, dash: [4, 3])))
                }
            }
        }
        return elements
    }

    // MARK: Badges and peak numbers

    func bandLabelElements() -> [FigureElement] {
        guard let bandLabels, !bandLabels.bands.isEmpty else { return [] }
        let lane = laneLayout(bandLabels)
        let key = bandKeyRect(lane: lane)
        return peakNumberElements(bandLabels, avoiding: lane.badges.map(\.rect) + (key.map { [$0] } ?? []))
            + laneElements(bandLabels, lane)
            + bandKeyElements(bandLabels, in: key)
    }

    /// Where each group's badge sits, worked out once so the peak numbers can keep
    /// clear of the badges (they are drawn on top of them).
    struct LaneLayout {
        struct Badge {
            var band: BandLabels.Band
            var center: PlotPoint
            /// Where the leader meets the range bar's row.
            var anchor: PlotPoint
            var rect: PlotRect {
                let size = BandLabels.badgeSize
                return PlotRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
            }
        }
        var badges: [Badge] = []
        /// The "+N" count's center and text, when some badges found no room.
        var overflow: (center: PlotPoint, text: String)?
    }

    /// Badge places: a lettered badge for each group just inside the plot, under
    /// its range bar. Badges that would overlap stack into a second row; past that
    /// a "+N" count stands for the rest. A badge that lands on a fit component's
    /// C1, C2 … badge drops just below it, so neither label is covered.
    func laneLayout(_ labels: BandLabels) -> LaneLayout {
        guard let mapping = panels.first?.mapping else { return LaneLayout() }
        let frame = mapping.frame
        let bands = labels.bands
        let items = bands.map { band in
            let span: ClosedRange<Double> = if let extent = band.extent {
                min(mapping.viewX(extent.lowerBound), mapping.viewX(extent.upperBound))...max(mapping.viewX(extent.lowerBound), mapping.viewX(extent.upperBound))
            } else {
                mapping.viewX(band.position)...mapping.viewX(band.position)
            }
            return BandLaneLayout.Item(id: band.id, span: span, labelWidth: BandLabels.badgeSize, priority: band.confidence)
        }
        // Room at the right end for the "+N" count, as on screen. A band in that
        // margin is still in view: its badge is clamped left or goes into the count.
        let packing = BandLaneLayout.layout(
            items,
            visible: frame.minX...max(frame.maxX, frame.minX),
            within: (frame.minX + 2)...max(frame.maxX - 30, frame.minX + 2),
            maxRows: BandLabels.maxRows, gap: 2
        )
        let top = frame.minY + BandLabels.topInset
        let legend = legendRect()
        let topFor = { (x: Double) -> Double in
            if let legend, x >= legend.minX - BandLabels.rowHeight, x <= legend.maxX + BandLabels.rowHeight { return legend.maxY + BandLabels.topInset }
            return top
        }
        let centerY = { (row: Int, rowTop: Double) in rowTop + Double(row) * BandLabels.rowHeight + BandLabels.badgeSize / 2 }
        let fitRects = fitBadges().map(\.rect)
        let radius = BandLabels.badgeSize / 2

        var layout = LaneLayout()
        var dropped = 0
        let byID = Dictionary(bands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for placement in packing.placements {
            guard let band = byID[placement.id] else { continue }
            let x = placement.labelX + placement.labelWidth / 2
            let rowTop = topFor(x)
            var y = centerY(placement.row, rowTop)
            // A badge that drops below a fit badge also keeps off the group badges
            // already placed. Each step moves strictly below the badge in the way,
            // so this ends.
            let blockers = fitRects + layout.badges.map(\.rect)
            while y + radius <= frame.maxY, let blocker = blockers.first(where: {
                $0.minX - 1 < x + radius && x - radius < $0.maxX + 1 && $0.minY - 1 < y + radius && y - radius < $0.maxY + 1
            }) {
                y = blocker.maxY + 2 + radius
            }
            // No room left in the panel: the group goes into the "+N" count.
            guard y + radius <= frame.maxY else {
                dropped += 1
                continue
            }
            layout.badges.append(.init(
                band: band, center: PlotPoint(x: x, y: y),
                anchor: PlotPoint(x: placement.anchor, y: rowTop - BandLabels.topInset - BandLabels.rangeInset)
            ))
        }
        if packing.hidden.count + dropped > 0 {
            let right = packing.placements.map { $0.labelX + $0.labelWidth }.max() ?? frame.minX
            let x = min(right + 18, frame.maxX - 16)
            layout.overflow = (PlotPoint(x: x, y: centerY(0, topFor(x))), "+\(packing.hidden.count + dropped)")
        }
        return layout
    }

    /// The parts of the segment from `a` to `b` outside every rectangle in `rects`.
    static func segment(from a: PlotPoint, to b: PlotPoint, outside rects: [PlotRect]) -> [(PlotPoint, PlotPoint)] {
        let dx = b.x - a.x, dy = b.y - a.y
        // Parameter ranges (0…1 along the segment) inside each rectangle.
        var inside: [ClosedRange<Double>] = []
        for rect in rects {
            var t0 = 0.0, t1 = 1.0, hit = true
            for (p, q) in [(-dx, a.x - rect.minX), (dx, rect.maxX - a.x), (-dy, a.y - rect.minY), (dy, rect.maxY - a.y)] {
                if p == 0 {
                    if q < 0 { hit = false; break }
                } else {
                    let t = q / p
                    if p < 0 { t0 = max(t0, t) } else { t1 = min(t1, t) }
                    if t0 > t1 { hit = false; break }
                }
            }
            if hit { inside.append(t0...t1) }
        }
        var pieces: [(PlotPoint, PlotPoint)] = []
        var start = 0.0
        let point = { (t: Double) in PlotPoint(x: a.x + dx * t, y: a.y + dy * t) }
        for range in inside.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if range.lowerBound > start { pieces.append((point(start), point(range.lowerBound))) }
            start = max(start, range.upperBound)
        }
        if start < 1 { pieces.append((point(start), point(1))) }
        return pieces
    }

    /// Range bars in the top margin, and the badges and "+N" count `layout` placed,
    /// each badge with a leader up to its bar.
    private func laneElements(_ labels: BandLabels, _ layout: LaneLayout) -> [FigureElement] {
        guard let mapping = panels.first?.mapping else { return [] }
        let frame = mapping.frame
        let barY = frame.minY - BandLabels.rangeInset

        var elements: [FigureElement] = []
        // Ranges, clipped to the margin above the plot.
        var bars: [FigureElement] = []
        for band in labels.bands {
            let color = FigurePaint(.marker(band.marker))
            if let extent = band.extent {
                let a = mapping.viewX(extent.lowerBound), b = mapping.viewX(extent.upperBound)
                let width = max(abs(b - a), 4)
                let bar = PlotRect(x: (a + b) / 2 - width / 2, y: barY - 2, width: width, height: 4)
                bars.append(.fill(.roundedRect(bar, cornerRadius: 2), color))
            } else {
                bars.append(.fill(.circle(center: PlotPoint(x: mapping.viewX(band.position), y: barY), radius: 3), color))
            }
        }
        if !bars.isEmpty {
            elements.append(.clipped(PlotRect(x: frame.minX, y: 0, width: frame.width, height: frame.minY), bars))
        }

        let radius = BandLabels.badgeSize / 2
        let fitRects = fitBadges().map { PlotRect(x: $0.rect.minX - 1, y: $0.rect.minY - 1, width: $0.rect.width + 2, height: $0.rect.height + 2) }
        for badge in layout.badges {
            let center = badge.center
            let color = FigureColor.marker(badge.band.marker)
            // A badge moved below a fit badge keeps its leader, which is left out
            // where it would cross that fit badge and its C1, C2 … label.
            let pieces = Self.segment(from: center, to: badge.anchor, outside: fitRects)
            if !pieces.isEmpty {
                let leader = FigurePath(subpaths: pieces.map { [$0.0, $0.1] })
                elements.append(.stroke(leader, FigurePaint(color, opacity: 0.7), FigureStroke(width: 1)))
            }
            // An opaque base under the tint keeps the letter readable over the traces.
            elements.append(.fill(.circle(center: center, radius: radius), FigurePaint(.background)))
            elements.append(.fill(.circle(center: center, radius: radius), FigurePaint(color, opacity: 0.2)))
            elements.append(.stroke(.circle(center: center, radius: radius - 0.5), FigurePaint(color, opacity: 0.7), FigureStroke(width: 1)))
            elements.append(.text(FigureText(
                badge.band.letter, at: center, anchor: .center,
                font: FigureFont(size: 10, weight: .semibold, monospacedDigits: true), paint: FigurePaint(.text)
            )))
        }
        if let overflow = layout.overflow {
            elements.append(.text(FigureText(
                overflow.text, at: overflow.center, anchor: .center,
                font: FigureFont(size: 10, weight: .semibold, monospacedDigits: true), paint: FigurePaint(.secondaryText)
            )))
        }
        return elements
    }

    /// A dot at each matched peak's top on the subject trace and its number on a
    /// tag just above it, moved past tags, fit badges and group badges in the way.
    private func peakNumberElements(_ labels: BandLabels, avoiding badges: [PlotRect]) -> [FigureElement] {
        guard let traceIndex = labels.traceIndex, traces.indices.contains(traceIndex),
              let panel = panels.first(where: { $0.traceIndices.contains(traceIndex) }) else { return [] }
        let mapping = panel.mapping
        let frame = mapping.frame
        let trace = traces[traceIndex]
        let transform = transform(traceIndex)
        let height = BandLabels.peakNumberHeight
        let highest = frame.minY + height / 2
        var taken = fitBadges().map(\.rect) + badges
        var dots: [FigureElement] = []
        var tags: [FigureElement] = []
        for peak in labels.peaks {
            guard let y = trace.value(atX: peak.position) else { continue }
            let apex = mapping.viewPoint(transform.point(x: peak.position, y: y))
            guard apex.x >= frame.minX - 1, apex.x <= frame.maxX + 1, apex.y >= frame.minY - 1, apex.y <= frame.maxY + 1 else { continue }
            let width = BandLabels.peakNumberWidth(peak.number)
            let preferred = max(apex.y - BandLabels.peakNumberRise, highest)
            // The dot stays even when no free place is left for its number.
            let color: FigureColor = peak.marker.map { .marker($0) } ?? .secondaryText
            dots.append(.fill(.circle(center: apex, radius: 2.5), FigurePaint(color)))
            dots.append(.stroke(.circle(center: apex, radius: 2.5), FigurePaint(.background), FigureStroke(width: 1)))
            guard let y = Self.freeTagCenterY(x: apex.x, preferredY: preferred, width: width, height: height, in: frame, avoiding: taken) else { continue }
            let center = PlotPoint(x: apex.x, y: y)
            let tag = PlotRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
            taken.append(tag)
            tags.append(.fill(.roundedRect(tag, cornerRadius: height / 2), FigurePaint(.background, opacity: 0.85)))
            let border = PlotRect(x: tag.x + 0.5, y: tag.y + 0.5, width: tag.width - 1, height: tag.height - 1)
            tags.append(.stroke(.roundedRect(border, cornerRadius: border.height / 2), FigurePaint(color, opacity: 0.8), FigureStroke(width: 1)))
            tags.append(.text(FigureText(
                "\(peak.number)", at: center, anchor: .center,
                font: FigureFont(size: 9, weight: .semibold, monospacedDigits: true), paint: FigurePaint(.text)
            )))
        }
        return dots + tags
    }

    /// Where a peak number's tag goes: at `preferredY` when that is free, else just
    /// above whatever is in the way, climbing until the top of the plot, else just
    /// below it, descending until the bottom. Each step moves strictly past the tag
    /// it collided with, so the search ends; nil when no free place is left, and the
    /// number is left out rather than drawn over another tag.
    static func freeTagCenterY(
        x: Double, preferredY: Double, width: Double, height: Double, in frame: PlotRect, avoiding taken: [PlotRect]
    ) -> Double? {
        let highest = frame.minY + height / 2, lowest = frame.maxY - height / 2
        func blocker(_ y: Double) -> PlotRect? {
            let candidate = PlotRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
            return taken.first { $0.minX - 1 < candidate.maxX && candidate.minX < $0.maxX + 1 && $0.minY < candidate.maxY && candidate.minY < $0.maxY }
        }
        var y = preferredY
        while y >= highest {
            guard let rect = blocker(y) else { return y }
            y = rect.minY - 2 - height / 2
        }
        y = preferredY
        while y <= lowest {
            guard let rect = blocker(y) else { return y }
            y = rect.maxY + 2 + height / 2
        }
        return nil
    }
}
