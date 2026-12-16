import Foundation

/// Finds the spectrum under a click, so clicking a trace selects it.
public enum PlotTraceHitTest {
    /// One trace as the hit test sees it: its samples and its vertical shift
    /// (the Offset arrangement), in the panel's data units.
    public struct Trace: Sendable {
        public var x: [Double]
        public var y: [Double]
        public var order: SampleOrder
        /// Where the samples are drawn (display offset and arrangement step).
        public var transform: TraceTransform
        /// The vertical part of ``transform``.
        public var shift: Double {
            get { transform.dy }
            set { transform.dy = newValue }
        }

        public init(x: [Double], y: [Double], order: SampleOrder, shift: Double = 0) {
            self.init(x: x, y: y, order: order, transform: TraceTransform(dy: shift))
        }

        public init(x: [Double], y: [Double], order: SampleOrder, transform: TraceTransform) {
            self.x = x
            self.y = y
            self.order = order
            self.transform = transform
        }
    }

    /// The index of the trace whose drawn line passes closest to `point` (view
    /// coordinates), when that is within `tolerance` points; nil otherwise.
    ///
    /// Distances are measured to the line segments between neighboring samples, as
    /// the renderer draws them, so a steep band edge or a one-pixel spike counts as
    /// close even when its value right under the pointer is far above or below.
    public static func trace(at point: PlotPoint, in mapping: PlotMapping, traces: [Trace], tolerance: Double = 6) -> Int? {
        guard mapping.frame.contains(point) else { return nil }
        var best: (index: Int, distance: Double)?
        for (index, trace) in traces.enumerated() {
            guard let distance = distanceToDrawnSegments(from: point, trace: trace, in: mapping, tolerance: tolerance),
                  distance <= tolerance else { continue }
            // Later traces are drawn on top, so they win a tie.
            if best.map({ distance <= $0.distance }) ?? true { best = (index, distance) }
        }
        return best?.index
    }

    /// The distance to the nearest drawn segment of a trace, in array order as the
    /// renderer draws it, looking only at segments within `tolerance` of `point` in x.
    /// For sorted samples only the slice around the click is visited.
    static func distanceToDrawnSegments(from point: PlotPoint, trace: Trace, in mapping: PlotMapping, tolerance: Double) -> Double? {
        let count = min(trace.x.count, trace.y.count)
        guard count > 0 else { return nil }
        func viewPoint(_ i: Int) -> PlotPoint? {
            guard trace.x[i].isFinite, trace.y[i].isFinite else { return nil }
            return mapping.viewPoint(trace.transform.point(x: trace.x[i], y: trace.y[i]))
        }
        // A single sample draws nothing (a move-to with no line), so nothing to hit.
        guard count > 1 else { return nil }
        var lower = 1, upper = count - 1
        if trace.order != .unordered {
            // Data x bounds of the tolerance window, then the samples just outside it.
            let a = trace.transform.dataX(atAxis: mapping.dataX(point.x - tolerance))
            let b = trace.transform.dataX(atAxis: mapping.dataX(point.x + tolerance))
            let lo = min(a, b), hi = max(a, b)
            let ascending = trace.order == .ascending
            let first = firstIndex(in: trace.x, count: count, ascending: ascending, passing: ascending ? lo : hi)
            let last = firstIndex(in: trace.x, count: count, ascending: ascending, passing: ascending ? hi : lo)
            lower = max(1, first)
            upper = min(count - 1, last)
            guard lower <= upper else { return nil }
        }
        var nearest: Double?
        var previous = viewPoint(lower - 1)
        for i in lower...upper {
            let current = viewPoint(i)
            defer { previous = current }
            guard let a = previous, let b = current,
                  min(a.x, b.x) - tolerance <= point.x, max(a.x, b.x) + tolerance >= point.x else { continue }
            // Only the part inside the plot frame is drawn; the rest is clipped.
            guard let (ca, cb) = clip(a, b, to: mapping.frame) else { continue }
            let d = distance(from: point, segment: ca, cb)
            if nearest.map({ d < $0 }) ?? true { nearest = d }
        }
        return nearest
    }

    /// The first index whose x is past `bound` in the direction of the sample order
    /// (`count` when none is), by binary search.
    private static func firstIndex(in x: [Double], count: Int, ascending: Bool, passing bound: Double) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if ascending ? x[mid] <= bound : x[mid] >= bound { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// The part of segment `a`–`b` inside `rect` (Liang–Barsky), or nil when none is.
    static func clip(_ a: PlotPoint, _ b: PlotPoint, to rect: PlotRect) -> (PlotPoint, PlotPoint)? {
        let dx = b.x - a.x, dy = b.y - a.y
        var t0 = 0.0, t1 = 1.0
        let edges: [(p: Double, q: Double)] = [
            (-dx, a.x - rect.x), (dx, rect.x + rect.width - a.x),
            (-dy, a.y - rect.y), (dy, rect.y + rect.height - a.y),
        ]
        for edge in edges {
            if edge.p == 0 {
                if edge.q < 0 { return nil }
            } else {
                let t = edge.q / edge.p
                if edge.p < 0 { t0 = max(t0, t) } else { t1 = min(t1, t) }
                if t0 > t1 { return nil }
            }
        }
        return (PlotPoint(x: a.x + t0 * dx, y: a.y + t0 * dy), PlotPoint(x: a.x + t1 * dx, y: a.y + t1 * dy))
    }

    static func distance(from point: PlotPoint, toPolyline points: [PlotPoint]) -> Double? {
        guard let first = points.first else { return nil }
        guard points.count > 1 else { return hypot(point.x - first.x, point.y - first.y) }
        return zip(points, points.dropFirst()).map { distance(from: point, segment: $0, $1) }.min()
    }

    static func distance(from p: PlotPoint, segment a: PlotPoint, _ b: PlotPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared, 0), 1)
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}
