import Foundation

/// Places the matched-peak numbers over the plot (docs/design/plot.md, Peak numbers)
/// so no two tags, and no tag and a fit badge, overlap. Each number goes just above
/// its peak top, or higher past whatever is in the way; when the top of the plot
/// leaves no room there it goes below the peak top, then beside it, on its row or rows further out. A number that
/// fits nowhere is left out of the plot and returned in `hidden`, so the caller can
/// keep it reachable another way.
///
/// Works in view coordinates, `y` growing downward.
public enum PeakNumberLayout {
    public struct Item: Sendable, Hashable {
        public var id: Int
        /// The peak top in view space.
        public var apex: PlotPoint
        public var width: Double

        public init(id: Int, apex: PlotPoint, width: Double) {
            self.id = id
            self.apex = apex
            self.width = width
        }
    }

    public struct Placement: Sendable, Hashable {
        public var id: Int
        /// Centre of the number's tag.
        public var center: PlotPoint
        public var rect: PlotRect
    }

    public struct Result: Sendable, Hashable {
        /// Placed numbers, in the order given.
        public var placements: [Placement]
        /// Ids of the numbers that fit nowhere, in the order given.
        public var hidden: [Int]
    }

    /// - Parameters:
    ///   - items: Numbers in placement order; earlier ones get the better spots.
    ///   - frame: The plot frame. Tags stay inside it.
    ///   - taken: Rectangles tags must not cover, such as the fit's badges.
    ///   - height: Height of a tag.
    ///   - rise: Gap from the peak top to its tag's centre.
    ///   - gap: Space kept between a tag and whatever it was moved past.
    public static func layout(
        _ items: [Item], in frame: PlotRect, taken: [PlotRect] = [],
        height: Double, rise: Double, gap: Double = 2
    ) -> Result {
        var taken = taken
        var placements: [Placement] = []
        var hidden: [Int] = []
        for item in items {
            if let rect = place(item, in: frame, taken: taken, height: height, rise: rise, gap: gap) {
                taken.append(rect)
                placements.append(Placement(id: item.id, center: PlotPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2), rect: rect))
            } else {
                hidden.append(item.id)
            }
        }
        return Result(placements: placements, hidden: hidden)
    }

    private static func place(_ item: Item, in frame: PlotRect, taken: [PlotRect], height: Double, rise: Double, gap: Double) -> PlotRect? {
        let half = height / 2
        let highest = frame.minY + half
        let lowest = frame.maxY - half
        guard highest <= lowest, item.width <= frame.width else { return nil }
        func rect(_ x: Double, _ y: Double) -> PlotRect {
            PlotRect(x: x - item.width / 2, y: y - half, width: item.width, height: height)
        }
        func blocker(_ candidate: PlotRect) -> PlotRect? {
            taken.first { overlaps($0, candidate) }
        }

        // Over the peak top, slid sideways just enough to stay inside the frame
        // when the peak sits near its left or right edge.
        let x = min(max(item.apex.x, frame.minX + item.width / 2), frame.maxX - item.width / 2)

        // Above the peak top, stepping up past each tag in the way. Every step
        // clears its blocker for good, so this ends within `taken.count` steps.
        let preferred = min(max(item.apex.y - rise, highest), lowest)
        var y = preferred
        while true {
            guard let block = blocker(rect(x, y)) else { return rect(x, y) }
            y = block.minY - gap - half
            if y < highest { break }
        }

        // Below the peak top, stepping down past each tag in the way.
        y = min(max(item.apex.y + rise, highest), lowest)
        while true {
            guard let block = blocker(rect(x, y)) else { return rect(x, y) }
            y = block.maxY + gap + half
            if y > lowest { break }
        }

        // Beside it, nearest first out to both frame edges: at the preferred height,
        // then on rows a tag's height plus `gap` further away, alternating above and
        // below it. Each row has at most `frame.width / step` spots and the frame at
        // most `frame.height / pitch` rows, so this ends.
        let step = item.width + gap, pitch = height + gap
        guard step > 0, pitch > 0 else { return nil }
        for rowY in rows(from: preferred, pitch: pitch, highest: highest, lowest: lowest) {
            var distance = rowY == preferred ? 1.0 : 0.0
            while true {
                var inside = false
                for side in distance == 0 ? [0.0] : [-1.0, 1.0] {
                    let sideX = x + side * distance * step
                    guard sideX - item.width / 2 >= frame.minX, sideX + item.width / 2 <= frame.maxX else { continue }
                    inside = true
                    let candidate = rect(sideX, rowY)
                    if blocker(candidate) == nil { return candidate }
                }
                if !inside { break }
                distance += 1
            }
        }
        return nil
    }

    /// Tag centres for the side search: `preferred`, then `pitch` further each time,
    /// up (away from the curve) before down, while either way stays in range.
    private static func rows(from preferred: Double, pitch: Double, highest: Double, lowest: Double) -> [Double] {
        var rows = [preferred]
        var k = 1.0
        while true {
            let up = preferred - k * pitch, down = preferred + k * pitch
            guard up >= highest || down <= lowest else { return rows }
            if up >= highest { rows.append(up) }
            if down <= lowest { rows.append(down) }
            k += 1
        }
    }

    /// Click areas for small targets such as the tags and the dots of numbers left
    /// out: each `core` grown evenly to at least `minimum` on each side, in the order
    /// given. Neighbouring areas may overlap; `hitIndex(at:cores:hits:)` and
    /// `hitArea(_:cores:hits:)` give each overlap to the nearer core.
    public static func hitRects(_ cores: [PlotRect], minimum: Double = 44) -> [PlotRect] {
        cores.map { core in
            let dx = max(0, minimum - core.width) / 2, dy = max(0, minimum - core.height) / 2
            return PlotRect(x: core.x - dx, y: core.y - dy, width: core.width + 2 * dx, height: core.height + 2 * dy)
        }
    }

    /// The core a click at `point` belongs to: the one whose area holds it and whose
    /// centre is nearer than that of every core whose area meets it (the earlier on a
    /// tie). Nil outside every area.
    public static func hitIndex(at point: PlotPoint, cores: [PlotRect], hits: [PlotRect]) -> Int? {
        func distance(_ k: Int) -> Double {
            let c = cores[k]
            let dx = point.x - (c.x + c.width / 2), dy = point.y - (c.y + c.height / 2)
            return dx * dx + dy * dy
        }
        return hits.indices.first { i in
            hits[i].minX <= point.x && point.x < hits[i].maxX && hits[i].minY <= point.y && point.y < hits[i].maxY
                && hits.indices.allSatisfy { j in
                    j == i || !intersects(hits[i], hits[j]) || distance(i) < distance(j) || (distance(i) == distance(j) && i < j)
                }
        }
    }

    /// The outline of the part of `hits[index]` that `hitIndex` gives to that core:
    /// its area cut along the line halfway between its centre and each overlapping
    /// neighbour's. Convex, listed corner by corner.
    public static func hitArea(_ index: Int, cores: [PlotRect], hits: [PlotRect]) -> [PlotPoint] {
        let r = hits[index]
        var polygon = [PlotPoint(x: r.minX, y: r.minY), PlotPoint(x: r.maxX, y: r.minY), PlotPoint(x: r.maxX, y: r.maxY), PlotPoint(x: r.minX, y: r.maxY)]
        let own = cores[index].center
        for j in hits.indices where j != index && intersects(r, hits[j]) {
            let other = cores[j].center
            // Keep the side nearer `own`: (p - mid) · (other - own) <= 0.
            let (nx, ny) = (other.x - own.x, other.y - own.y)
            guard nx != 0 || ny != 0 else { continue }
            let (mx, my) = ((own.x + other.x) / 2, (own.y + other.y) / 2)
            func side(_ p: PlotPoint) -> Double { (p.x - mx) * nx + (p.y - my) * ny }
            var clipped: [PlotPoint] = []
            for (k, p) in polygon.enumerated() {
                let q = polygon[(k + 1) % polygon.count]
                let (sp, sq) = (side(p), side(q))
                if sp <= 0 { clipped.append(p) }
                if (sp < 0 && sq > 0) || (sp > 0 && sq < 0) {
                    let t = sp / (sp - sq)
                    clipped.append(PlotPoint(x: p.x + t * (q.x - p.x), y: p.y + t * (q.y - p.y)))
                }
            }
            polygon = clipped
        }
        return polygon
    }

    /// True when two rectangles share some area; touching edges do not count.
    static func intersects(_ a: PlotRect, _ b: PlotRect) -> Bool {
        a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
    }

    /// True when two tags would touch: they overlap vertically and come within a
    /// point of each other sideways.
    static func overlaps(_ a: PlotRect, _ b: PlotRect) -> Bool {
        a.minX - 1 < b.maxX && b.minX < a.maxX + 1 && a.minY < b.maxY && b.minY < a.maxY
    }
}

private extension PlotRect {
    var center: PlotPoint { PlotPoint(x: x + width / 2, y: y + height / 2) }
}
