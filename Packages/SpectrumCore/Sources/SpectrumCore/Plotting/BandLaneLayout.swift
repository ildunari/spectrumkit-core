import Foundation

/// Places band labels in the band lane above the plot (docs/design/plot.md, Band
/// lane): each label is centred over its band, labels that would overlap stack into
/// extra rows (greedy row packing), and labels that fit in no row are left out so
/// the lane can show them as a "+N" chip.
///
/// Works in view coordinates so the lane and the plot share one x mapping.
public enum BandLaneLayout {
    public struct Item: Sendable, Hashable {
        public var id: String
        /// Where the band sits, in view x: one point for a position, low…high for a range.
        public var span: ClosedRange<Double>
        public var labelWidth: Double
        /// Higher is placed first; labels lower down the list are the ones collapsed.
        public var priority: Double

        public init(id: String, span: ClosedRange<Double>, labelWidth: Double, priority: Double) {
            self.id = id
            self.span = span
            self.labelWidth = labelWidth
            self.priority = priority
        }

        public var anchor: Double { (span.lowerBound + span.upperBound) / 2 }
    }

    public struct Placement: Sendable, Hashable {
        public var id: String
        /// 0 is the row nearest the plot.
        public var row: Int
        /// Left edge of the label in view x.
        public var labelX: Double
        public var labelWidth: Double
        public var anchor: Double

        /// True when the label had to move sideways off its band, so the lane draws
        /// a leader line from the label to the band.
        public var isOffset: Bool { abs(labelX + labelWidth / 2 - anchor) > 0.5 }
    }

    public struct Result: Sendable, Hashable {
        /// Placed labels, left to right.
        public var placements: [Placement]
        /// Ids of items that fit in no row, highest priority first.
        public var hidden: [String]
        /// Rows actually used.
        public var rowCount: Int
    }

    /// - Parameters:
    ///   - visible: The view x range where bands can be seen; bands outside it are
    ///     skipped. Defaults to `bounds`. Pass the whole plot when `bounds` keeps a
    ///     margin free (for the "+N" menu), so a band in that margin is clamped into
    ///     place or hidden into overflow instead of vanishing.
    ///   - bounds: The view x range labels must stay inside.
    ///   - maxRows: Rows the lane may grow to before labels are hidden.
    ///   - gap: Space kept between neighbouring labels in one row.
    ///   - maxShift: How far a label may slide sideways off its band, centre to
    ///     anchor, when every row is full over the band. It is tried only after a
    ///     free row and a new row, and before the label is hidden. 0 never slides.
    public static func layout(
        _ items: [Item],
        visible: ClosedRange<Double>? = nil,
        within bounds: ClosedRange<Double>,
        maxRows: Int,
        gap: Double = 6,
        maxShift: Double = 0
    ) -> Result {
        let visible = visible ?? bounds
        var rows: [[ClosedRange<Double>]] = []
        var placements: [Placement] = []
        var hidden: [String] = []
        let ordered = items.sorted { ($0.priority, $1.anchor) > ($1.priority, $0.anchor) }

        for item in ordered {
            // Bands that scrolled out of view are not drawn at all.
            guard item.span.upperBound >= visible.lowerBound, item.span.lowerBound <= visible.upperBound else { continue }
            let width = min(item.labelWidth, bounds.upperBound - bounds.lowerBound)
            var left = item.anchor - width / 2
            left = min(max(left, bounds.lowerBound), bounds.upperBound - width)
            let interval = left...(left + width)

            let row = rows.firstIndex { isFree(interval, in: $0, gap: gap) }
            if let row {
                rows[row].append(interval)
                placements.append(Placement(id: item.id, row: row, labelX: left, labelWidth: width, anchor: item.anchor))
            } else if rows.count < maxRows {
                rows.append([interval])
                placements.append(Placement(id: item.id, row: rows.count - 1, labelX: left, labelWidth: width, anchor: item.anchor))
            } else if let spot = slide(width: width, anchor: item.anchor, rows: rows, bounds: bounds, gap: gap, maxShift: maxShift) {
                rows[spot.row].append(spot.left...(spot.left + width))
                placements.append(Placement(id: item.id, row: spot.row, labelX: spot.left, labelWidth: width, anchor: item.anchor))
            } else {
                hidden.append(item.id)
            }
        }
        placements.sort { ($0.labelX, $0.row) < ($1.labelX, $1.row) }
        return Result(placements: placements, hidden: hidden, rowCount: rows.count)
    }

    private static func isFree(_ interval: ClosedRange<Double>, in taken: [ClosedRange<Double>], gap: Double) -> Bool {
        !taken.contains { $0.lowerBound - gap < interval.upperBound && interval.lowerBound < $0.upperBound + gap }
    }

    /// The free spot nearest the label's own place, in any row: just left or right
    /// of a label already there, no further than `maxShift` from the anchor. Lower
    /// rows win a tie.
    private static func slide(width: Double, anchor: Double, rows: [[ClosedRange<Double>]], bounds: ClosedRange<Double>, gap: Double, maxShift: Double) -> (row: Int, left: Double)? {
        guard maxShift > 0 else { return nil }
        var best: (row: Int, left: Double, distance: Double)?
        for (row, taken) in rows.enumerated() {
            let candidates = taken.flatMap { [$0.upperBound + gap, $0.lowerBound - gap - width] }
            for candidate in candidates {
                guard candidate >= bounds.lowerBound, candidate + width <= bounds.upperBound else { continue }
                let distance = abs(candidate + width / 2 - anchor)
                guard distance <= maxShift, isFree(candidate...(candidate + width), in: taken, gap: gap) else { continue }
                if best.map({ distance < $0.distance - 0.001 }) ?? true { best = (row, candidate, distance) }
            }
        }
        return best.map { ($0.row, $0.left) }
    }
}
