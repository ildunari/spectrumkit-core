import Foundation

/// Finds empty plot space for pinned cards and structure thumbnails
/// (docs/design/plot.md, Pinned cards): the widest stretches of x where every
/// visible trace stays below the card, often 2700–1900 cm⁻¹ in FTIR.
public enum PinnedCardPlacement {
    /// Where a card of `cardSize` points fits along the top of `mapping.frame`
    /// without any trace passing under it.
    ///
    /// - Parameters:
    ///   - traces: Each visible trace's x and y values, in the mapping's data units
    ///     (with any offset already applied).
    ///   - inset: Gap between the card and the plot edges and between the card and
    ///     the highest trace under it, in points.
    /// - Returns: The card's top-center in data coordinates, or nil when no stretch
    ///   is wide enough.
    public static func spot(
        cardSize: (width: Double, height: Double),
        traces: [(x: [Double], y: [Double])],
        mapping: PlotMapping,
        inset: Double = 8,
        columnWidth: Double = 4
    ) -> PlotPoint? {
        spots(count: 1, cardSize: cardSize, traces: traces, mapping: mapping, inset: inset, columnWidth: columnWidth).first
    }

    /// Up to `count` places for cards of `cardSize` along the top of the plot, none
    /// overlapping each other, any trace or a `blocked` view-x range (such as the
    /// legend in the plot's corner). Cards fill the widest free stretch first, spread
    /// evenly across it, then the next widest, so they use the quiet parts of the
    /// plot without bunching.
    ///
    /// - Parameters:
    ///   - blocked: View x ranges no card may cover.
    ///   - gap: Space kept between neighbouring cards, in points.
    /// - Returns: Each card's top-center in data coordinates, widest stretch first;
    ///   fewer than `count` when the plot runs out of room.
    public static func spots(
        count: Int,
        cardSize: (width: Double, height: Double),
        traces: [(x: [Double], y: [Double])],
        mapping: PlotMapping,
        blocked: [ClosedRange<Double>] = [],
        inset: Double = 8,
        gap: Double = 8,
        columnWidth: Double = 4
    ) -> [PlotPoint] {
        guard count > 0 else { return [] }
        let frame = mapping.frame
        let columnCount = max(Int((frame.width / columnWidth).rounded(.up)), 1)
        let ceiling = Self.ceiling(traces: traces, mapping: mapping, columnCount: columnCount, columnWidth: columnWidth)

        let cardTop = frame.minY + inset
        let clearance = cardTop + cardSize.height + inset
        // Columns at the plot's left and right edges stay out so the card keeps its inset.
        let edgeColumns = Int((inset / columnWidth).rounded(.up))
        var free = (0..<columnCount).map { column in
            column >= edgeColumns && column < columnCount - edgeColumns && ceiling[column] > clearance
        }
        func columns(covering range: ClosedRange<Double>) -> ClosedRange<Int>? {
            let low = Int(((range.lowerBound - frame.minX) / columnWidth).rounded(.down))
            let high = Int(((range.upperBound - frame.minX) / columnWidth).rounded(.up)) - 1
            let clamped = max(low, 0)...min(high, columnCount - 1)
            return clamped.isEmpty ? nil : clamped
        }
        for range in blocked {
            guard range.upperBound > frame.minX, range.lowerBound < frame.maxX, let cols = columns(covering: range) else { continue }
            for column in cols { free[column] = false }
        }

        var result: [PlotPoint] = []
        while result.count < count {
            var best: (start: Int, length: Int)?
            var runStart: Int?
            for column in 0...columnCount {
                if column < columnCount, free[column] {
                    if runStart == nil { runStart = column }
                } else if let start = runStart {
                    let length = column - start
                    if length > best?.length ?? 0 { best = (start, length) }
                    runStart = nil
                }
            }
            guard let best, Double(best.length) * columnWidth >= cardSize.width else { break }
            // As many cards as the stretch holds, up to those still needed, each
            // centered in an equal share of it; one card sits in the middle.
            let length = Double(best.length) * columnWidth
            let fits = max(Int(((length + gap) / (cardSize.width + gap)).rounded(.down)), 1)
            let placed = min(fits, count - result.count)
            let share = length / Double(placed)
            for slot in 0..<placed {
                let centerViewX = frame.minX + Double(best.start) * columnWidth + share * (Double(slot) + 0.5)
                result.append(PlotPoint(x: mapping.dataX(centerViewX), y: mapping.dataY(cardTop)))
                let taken = (centerViewX - cardSize.width / 2 - gap)...(centerViewX + cardSize.width / 2 + gap)
                if let cols = columns(covering: taken) {
                    for column in cols { free[column] = false }
                }
            }
        }
        return result
    }

    /// The highest point (smallest view y) any trace's drawn line reaches in each
    /// column: the segments between neighbouring samples, clipped to the frame,
    /// not just the samples themselves. A sparse or deeply zoomed trace draws a
    /// line across columns that hold no sample, sometimes with both ends outside
    /// the plot, and a card must not sit on it. A sample with no finite neighbour
    /// marks its own column; a missing (non-finite) value counts as a break.
    static func ceiling(
        traces: [(x: [Double], y: [Double])], mapping: PlotMapping, columnCount: Int, columnWidth: Double
    ) -> [Double] {
        let frame = mapping.frame
        var ceiling = [Double](repeating: .infinity, count: columnCount)
        func column(_ viewX: Double) -> Int {
            min(max(Int(((viewX - frame.minX) / columnWidth).rounded(.down)), 0), columnCount - 1)
        }
        /// Lowers the ceiling of every column the segment from `a` to `b` (view
        /// coordinates) crosses inside the frame to the segment's top there.
        func mark(_ a: PlotPoint, _ b: PlotPoint) {
            let (left, right) = a.x <= b.x ? (a, b) : (b, a)
            guard right.x >= frame.minX, left.x <= frame.maxX else { return }
            let run = right.x - left.x
            func y(at viewX: Double) -> Double {
                run > 0 ? left.y + (right.y - left.y) * (viewX - left.x) / run : min(left.y, right.y)
            }
            let low = max(left.x, frame.minX), high = min(right.x, frame.maxX)
            for index in column(low)...column(high) {
                // The segment is straight, so its top in a column is at one of the
                // column's edges, or at an end inside it.
                let start = max(low, frame.minX + Double(index) * columnWidth)
                let end = min(high, frame.minX + Double(index + 1) * columnWidth)
                ceiling[index] = min(ceiling[index], y(at: start), y(at: max(start, end)))
            }
        }
        for trace in traces {
            var previous: PlotPoint?
            var previousMarked = false
            for (x, y) in zip(trace.x, trace.y) {
                guard x.isFinite, y.isFinite else {
                    // A lone sample between two gaps still shows as a dot-sized mark.
                    if let lone = previous, !previousMarked { mark(lone, lone) }
                    previous = nil
                    continue
                }
                let point = PlotPoint(x: mapping.viewX(x), y: mapping.viewY(y))
                if let last = previous {
                    mark(last, point)
                    previousMarked = true
                } else {
                    previousMarked = false
                }
                previous = point
            }
            if let lone = previous, !previousMarked { mark(lone, lone) }
        }
        return ceiling
    }
}
