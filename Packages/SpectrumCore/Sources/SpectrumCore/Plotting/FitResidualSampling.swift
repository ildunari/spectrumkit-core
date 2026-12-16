import Foundation

extension FitPlotLayout {
    /// The residual strip's points: what the plot shows minus the fitted envelope.
    public struct ResidualSamples: Sendable, Hashable {
        /// x in data units, y the residual in the plot's unit, in the trace's order.
        public var points: [PlotPoint]
        /// The largest residual size at a sample inside the window (at any returned
        /// point when none is inside), which sets the strip's scale.
        public var largest: Double

        public init(points: [PlotPoint], largest: Double) {
            self.points = points
            self.largest = largest
        }
    }

    /// The residual to draw over `window`, shared by the on-screen fit layer and
    /// figure export so the two cannot drift.
    ///
    /// Finds the trace's samples in the visible part of the fit range first (by
    /// binary search when x is sorted), plus one neighbour past each window edge
    /// that is still inside the fit range so the line runs to the plot's edge
    /// (sorted x only; unsorted x keeps just the samples inside the window),
    /// computes the true residual at each, and only then reduces them with the
    /// extrema-keeping column scheme (``MinMaxDecimator``) over `columns` columns.
    /// A narrow residual spike therefore always survives, the first and last point
    /// are kept, and a deep zoom with only a few samples in view still draws them.
    ///
    /// - Parameters:
    ///   - fitted: The envelope (baseline plus components) at an x, in the plot's
    ///     unit; nil where it has no value there, which leaves that sample out.
    public static func residualSamples(
        x: [Double],
        y: [Double],
        order: SampleOrder? = nil,
        fitRange: ClosedRange<Double>,
        window: ClosedRange<Double>,
        columns: Int,
        fitted: (Double) -> Double?
    ) -> ResidualSamples {
        let empty = ResidualSamples(points: [], largest: 0)
        let count = min(x.count, y.count)
        let low = max(fitRange.lowerBound, window.lowerBound)
        let high = min(fitRange.upperBound, window.upperBound)
        guard count > 0, low < high else { return empty }
        let visible = low...high
        let order = order ?? SampleOrder.detect(x, count: count)

        var residualX: [Double] = []
        var residualY: [Double] = []
        var largestInside = -Double.infinity, largestAny = 0.0
        for i in MinMaxDecimator.visibleIndices(x: x, count: count, xRange: visible, order: order) {
            let xi = x[i]
            guard xi.isFinite, fitRange.contains(xi) else { continue }
            // Unsorted x has no edge neighbours to find: every index comes back, so
            // keep only the samples inside the window, or a zoom would reduce
            // (and draw) residuals from all over the fit range.
            guard order != .unordered || visible.contains(xi), let envelope = fitted(xi) else { continue }
            let r = y[i] - envelope
            guard r.isFinite else { continue }
            residualX.append(xi)
            residualY.append(r)
            largestAny = max(largestAny, abs(r))
            if visible.contains(xi) { largestInside = max(largestInside, abs(r)) }
        }
        guard !residualX.isEmpty else { return empty }
        // The kept samples are in the trace's order, so they share it.
        let points = MinMaxDecimator.decimate(x: residualX, y: residualY, xRange: visible, columns: columns, order: order)
        return ResidualSamples(points: points, largest: largestInside.isFinite ? largestInside : largestAny)
    }
}
