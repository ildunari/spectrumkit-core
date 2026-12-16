import Foundation

extension MinMaxDecimator {
    /// A whole trace reduced once on buckets of a fixed width laid out from x = 0,
    /// for drawing while the view moves.
    ///
    /// ``decimate(x:y:xRange:columns:order:)`` lays its buckets on the pixel columns of
    /// the current window, so every pan or zoom step has to reduce every point of
    /// every trace again. Here the buckets are fixed in data space and their width
    /// comes in steps of √2 (``gridBucketWidth(xSpan:columns:)``), so one reduction
    /// serves every pan and a range of zoom levels; each frame only cuts out the
    /// visible part by binary search (``points(in:)``). Each bucket keeps the same
    /// first, lowest, highest and last points as the column scheme, in index order.
    /// Buckets do not line up with pixel columns, so the line can differ from the
    /// exact one by a fraction of a pixel; the plot uses it only while moving and
    /// redraws exactly when the view settles.
    public struct GridDecimation: Sendable, Hashable {
        /// Bucket width in x units.
        public let bucketWidth: Double
        /// The kept points, in the source's order.
        public let x: [Double]
        public let y: [Double]
        /// The source's order, which the kept points share.
        public let order: SampleOrder

        /// The kept points for drawing `xRange`: those inside it plus one neighbour
        /// past each edge, found by binary search.
        public func points(in xRange: ClosedRange<Double>) -> [PlotPoint] {
            let range = MinMaxDecimator.visibleIndices(x: x, count: x.count, xRange: xRange, order: order)
            return range.map { PlotPoint(x: x[$0], y: y[$0]) }
        }

        /// The number of kept points.
        public var count: Int { x.count }

        /// True when the buckets were too narrow to drop many points and this holds
        /// the trace's own arrays, so keeping it costs no memory of its own.
        public func sharesSource(x sourceX: [Double], y sourceY: [Double]) -> Bool {
            x.count == sourceX.count && y.count == sourceY.count && x.withUnsafeBufferPointer { a in
                sourceX.withUnsafeBufferPointer { $0.baseAddress == a.baseAddress }
            }
        }
    }

    /// The bucket width for drawing a window `xSpan` wide over `columns` columns: the
    /// column width rounded up to a power of √2, so neighbouring zoom levels share a
    /// reduction and a pan never changes it. Never narrower than a column, so a
    /// window holds at most four points per column. nil without a usable width.
    public static func gridBucketWidth(xSpan: Double, columns: Int) -> Double? {
        guard columns > 0, xSpan > 0, xSpan.isFinite else { return nil }
        let perColumn = xSpan / Double(columns)
        guard perColumn.isNormal else { return nil }
        let step = (2 * log2(perColumn)).rounded(.up)
        let width = pow(2, step / 2)
        // Rounding in `log2` can land a hair below the column width; take the next step.
        return width >= perColumn ? width : pow(2, (step + 1) / 2)
    }

    /// Reduces the whole trace on `bucketWidth`-wide buckets laid out from x = 0
    /// (``GridDecimation``). nil for unordered x, which has no runs of buckets to
    /// reduce, for a width that is not positive, and for x so far from zero in
    /// buckets that the bucket number would lose precision.
    ///
    /// When the buckets are so narrow that the reduction would keep nearly every
    /// point (``sharedSourceFraction``), the result holds the trace's own arrays
    /// instead of a copy: deep zoom levels then cost no memory beyond the trace
    /// itself, and the line draws through every point, which is a superset of the
    /// kept ones (``GridDecimation/sharesSource``).
    public static func decimateOnGrid(x: [Double], y: [Double], order: SampleOrder? = nil, bucketWidth: Double) -> GridDecimation? {
        let count = min(x.count, y.count)
        let order = order ?? SampleOrder.detect(x, count: count)
        guard order != .unordered, bucketWidth > 0, bucketWidth.isFinite else { return nil }
        guard count > 0 else { return GridDecimation(bucketWidth: bucketWidth, x: [], y: [], order: order) }
        let scale = 1 / bucketWidth
        let limit = 4_503_599_627_370_496.0 // 2^52
        guard abs(x[0] * scale) < limit, abs(x[count - 1] * scale) < limit else { return nil }

        return x.withUnsafeBufferPointer { xs in
            y.withUnsafeBufferPointer { ys in
                // First count what the reduction would keep, without allocating, and
                // stop as soon as it drops enough points to be worth storing.
                if x.count == count, y.count == count {
                    let droppable = count - Int((Double(count) * sharedSourceFraction).rounded(.up))
                    var processed = 0, kept = 0
                    let finished = walkGrid(xs, ys, count: count, scale: scale) { index in
                        kept += 1
                        processed = index + 1
                        return processed - kept <= droppable
                    }
                    if finished, count - kept <= droppable {
                        return GridDecimation(bucketWidth: bucketWidth, x: x, y: y, order: order)
                    }
                }
                var keptX: [Double] = []
                var keptY: [Double] = []
                keptX.reserveCapacity(min(count, 4 * Int(min(abs(x[count - 1] - x[0]) * scale + 2, Double(count)))))
                keptY.reserveCapacity(keptX.capacity)
                _ = walkGrid(xs, ys, count: count, scale: scale) { index in
                    keptX.append(xs[index]); keptY.append(ys[index])
                    return true
                }
                return GridDecimation(bucketWidth: bucketWidth, x: keptX, y: keptY, order: order)
            }
        }
    }

    /// At or above this share of a trace's points kept, ``decimateOnGrid(x:y:order:bucketWidth:)``
    /// hands back the trace's own arrays rather than storing a near-copy.
    public static let sharedSourceFraction = 0.9

    /// Calls `emit` with the index of each bucket's distinct first, lowest, highest
    /// and last point, in index order. Stops early, returning false, when `emit`
    /// returns false. Unsafe buffers: this loop runs over every point of a trace
    /// whenever the zoom level crosses a √2 step, in debug builds too.
    private static func walkGrid(
        _ xs: UnsafeBufferPointer<Double>, _ ys: UnsafeBufferPointer<Double>,
        count: Int, scale: Double, emit: (Int) -> Bool
    ) -> Bool {
        var bucket = (xs[0] * scale).rounded(.down)
        var first = 0, last = 0, low = 0, high = 0

        func flush() -> Bool {
            // The bucket's distinct extreme points in index order (a sorting
            // network, as in the column scheme).
            var a = first, b = low, c = high, d = last
            if a > b { swap(&a, &b) }
            if c > d { swap(&c, &d) }
            if a > c { swap(&a, &c) }
            if b > d { swap(&b, &d) }
            if b > c { swap(&b, &c) }
            guard emit(a) else { return false }
            if b != a { guard emit(b) else { return false } }
            if c != b { guard emit(c) else { return false } }
            if d != c { guard emit(d) else { return false } }
            return true
        }

        for i in 1..<count {
            let column = (xs[i] * scale).rounded(.down)
            if column != bucket {
                guard flush() else { return false }
                bucket = column
                first = i; last = i; low = i; high = i
            } else {
                last = i
                if ys[i] < ys[low] { low = i }
                if ys[i] > ys[high] { high = i }
            }
        }
        return flush()
    }
}
