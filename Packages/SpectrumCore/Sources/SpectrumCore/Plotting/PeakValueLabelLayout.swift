import Foundation

/// Places the position labels of picked peaks (the "1505" over each marker) so no
/// two labels, and no label and another marker, touch. Labels are tried most
/// prominent first; one that would touch is left out and its marker stays.
///
/// `obstacles` are things drawn over the plot that a label must not sit under,
/// such as the matched-peak numbers and group badges of band labelling. A label
/// that lands on one is nudged further from its marker, past the obstacle, by at
/// most `maxShift`; when that is not enough it is left out too.
///
/// Works in view coordinates, `y` growing downward.
public enum PeakValueLabelLayout {
    public struct Candidate: Sendable, Hashable {
        /// Where the label goes when nothing is in the way.
        public var rect: PlotRect
        /// The marker's own bounds; the label may touch this one and no other.
        public var marker: PlotRect
        /// The panel the label must stay inside.
        public var frame: PlotRect
        /// How prominent the peak is; larger is placed first.
        public var reach: Double
        /// True when the marker and its label sit above the peak, so a nudge goes up.
        public var pointsUp: Bool

        public init(rect: PlotRect, marker: PlotRect, frame: PlotRect, reach: Double, pointsUp: Bool) {
            self.rect = rect
            self.marker = marker
            self.frame = frame
            self.reach = reach
            self.pointsUp = pointsUp
        }
    }

    /// - Parameters:
    ///   - candidates: One label per marker.
    ///   - obstacles: Rectangles labels must not cover.
    ///   - padding: Space kept on each side of a label, sideways, from other labels and markers.
    ///   - gap: Space kept between a nudged label and the obstacle it moved past.
    ///   - maxShift: How far a label may move from its preferred spot.
    /// - Returns: Each candidate's placed rectangle, in the order given; nil for one left out.
    public static func layout(
        _ candidates: [Candidate], obstacles: [PlotRect] = [],
        padding: Double = 2, gap: Double = 1, maxShift: Double = 36
    ) -> [PlotRect?] {
        var result = [PlotRect?](repeating: nil, count: candidates.count)
        var placed: [PlotRect] = []
        // Stable, so equally prominent peaks keep the order given.
        let order = candidates.indices.sorted { a, b in
            candidates[a].reach != candidates[b].reach ? candidates[a].reach > candidates[b].reach : a < b
        }
        for index in order {
            let candidate = candidates[index]
            guard let rect = clearOfObstacles(candidate, obstacles: obstacles, gap: gap, maxShift: maxShift) else { continue }
            let padded = PlotRect(x: rect.x - padding, y: rect.y, width: rect.width + 2 * padding, height: rect.height)
            guard !placed.contains(where: { PeakNumberLayout.intersects($0, padded) }),
                  !candidates.indices.contains(where: { $0 != index && PeakNumberLayout.intersects(candidates[$0].marker, padded) })
            else { continue }
            placed.append(padded)
            result[index] = rect
        }
        return result
    }

    /// The candidate's rectangle moved away from its marker past every obstacle it
    /// lands on, or nil when that leaves its panel or goes further than `maxShift`.
    /// Each step clears its blocker for good, so this ends within `obstacles.count` steps.
    private static func clearOfObstacles(_ candidate: Candidate, obstacles: [PlotRect], gap: Double, maxShift: Double) -> PlotRect? {
        var rect = candidate.rect
        while let block = obstacles.first(where: { PeakNumberLayout.intersects($0, rect) }) {
            rect.y = candidate.pointsUp ? block.minY - gap - rect.height : block.maxY + gap
            guard abs(rect.y - candidate.rect.y) <= maxShift else { return nil }
        }
        let frame = candidate.frame
        guard rect.minX >= frame.minX, rect.maxX <= frame.maxX, rect.minY >= frame.minY, rect.maxY <= frame.maxY else { return nil }
        return rect
    }
}
