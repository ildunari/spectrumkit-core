import Foundation

// Where a card goes when it is dragged or comes back from being minimized
// (docs/design/plot.md, Movable cards). Pure geometry, so it is tested without a view.

extension PlotCardGeometry {
    /// The card at `rest`, grabbed at `grab` and with the pointer now at `pointer`:
    /// it moves by the pointer's travel, so the spot the user grabbed stays under the
    /// pointer, and stops at the edges of `bounds`. All in one coordinate space.
    public static func dragged(_ rest: PlotRect, grab: PlotPoint, pointer: PlotPoint, in bounds: PlotRect) -> PlotRect {
        moved(rest, dx: pointer.x - grab.x, dy: pointer.y - grab.y, in: bounds)
    }

    /// Whether two cards overlap, counting a strip `gap` wide around each as taken.
    /// Cards that only touch do not overlap.
    public static func overlaps(_ a: PlotRect, _ b: PlotRect, gap: Double = 0) -> Bool {
        a.minX < b.maxX + gap && b.minX < a.maxX + gap && a.minY < b.maxY + gap && b.minY < a.maxY + gap
    }

    /// Where a card that wants to be at `wanted` goes so it covers none of `taken`:
    /// `wanted` itself (kept inside `bounds`) when it overlaps none of them (touching
    /// or close by is fine, as the automatic layout places cards), otherwise the free
    /// spot inside `bounds` nearest to it, at least `gap` from every taken card. The
    /// spot keeps the card's size. When nothing is free (a crowded plot), the card
    /// stays at `wanted`, inside `bounds`.
    ///
    /// The nearest free spot lines the card up with an edge of the plot or of a taken
    /// card, or keeps the wanted x or y, so only those positions are tried. Ties go to
    /// the higher spot, then the one further left, so the answer never depends on the
    /// order of `taken`.
    public static func freeSpot(for wanted: PlotRect, avoiding taken: [PlotRect], in bounds: PlotRect, gap: Double = 8) -> PlotRect {
        let start = clamped(wanted, in: bounds)
        let others = taken.filter { $0.width > 0 && $0.height > 0 }
        func isFree(_ rect: PlotRect) -> Bool { !others.contains { overlaps(rect, $0, gap: gap) } }
        if !others.contains(where: { overlaps(start, $0) }) { return start }
        let w = start.width, h = start.height
        var xs: Set<Double> = [start.x, bounds.minX, bounds.maxX - w]
        var ys: Set<Double> = [start.y, bounds.minY, bounds.maxY - h]
        for rect in others {
            xs.formUnion([rect.maxX + gap, rect.minX - gap - w])
            ys.formUnion([rect.maxY + gap, rect.minY - gap - h])
        }
        var best: (distance: Double, rect: PlotRect)?
        for x in xs where x >= bounds.minX - 1e-9 && x + w <= bounds.maxX + 1e-9 {
            for y in ys where y >= bounds.minY - 1e-9 && y + h <= bounds.maxY + 1e-9 {
                let rect = PlotRect(x: x, y: y, width: w, height: h)
                guard isFree(rect) else { continue }
                let distance = (x - start.x) * (x - start.x) + (y - start.y) * (y - start.y)
                if let current = best {
                    let closer = distance < current.distance - 1e-9
                    let tie = abs(distance - current.distance) <= 1e-9
                    guard closer || (tie && (y < current.rect.y || (y == current.rect.y && x < current.rect.x))) else { continue }
                }
                best = (distance, rect)
            }
        }
        return best?.rect ?? start
    }
}
