import Foundation

/// Isolated peak removal, with settings from `PeakRemovalParameters`.
///
/// The points strictly inside the range get new y values from a curve between the
/// range's two edges; the points themselves stay, so the x grid does not change
/// (the Cut step's "remove inside" drops them instead). At each edge the curve takes
/// the spectrum's own value there, interpolated between points, so the spectrum stays
/// continuous.
///
/// - `.linear` draws a straight line between the edges.
/// - `.cubic` is the cubic Hermite curve with those end values and, at each edge,
///   the slope of the spectrum just outside the range (the segment from the edge to
///   the nearest point beyond it). It follows a curved background better than a
///   line and meets the spectrum without a kink. It needs a point beyond each edge.
///
/// Values are worked on as stored, %T included: the curve stands in for what the
/// spectrum would look like without the band, which is a matter of shape, not units.
extension Spectrum {
    public func removingPeak(_ parameters: PeakRemovalParameters) throws(ProcessingError) -> Spectrum {
        let range = parameters.range
        guard range.lowerBound.isFinite, range.upperBound.isFinite else {
            throw .invalidParameter("the range must be finite")
        }
        try requirePoints(2)
        let interpolator = try LinearInterpolator(self)
        guard let yLow = interpolator.value(at: range.lowerBound) else { throw .outsideRange(x: range.lowerBound) }
        guard let yHigh = interpolator.value(at: range.upperBound) else { throw .outsideRange(x: range.upperBound) }
        let inside = xValues.indices.filter { range.lowerBound < xValues[$0] && xValues[$0] < range.upperBound }
        guard !inside.isEmpty else { throw .emptyRange }

        let width = range.upperBound - range.lowerBound
        let curve: (Double) -> Double
        switch parameters.interpolation {
        case .linear:
            curve = { x in yLow + (x - range.lowerBound) / width * (yHigh - yLow) }
        case .cubic:
            // Ascending copies from the interpolator, so "below" and "above" do not
            // depend on storage order.
            let x = interpolator.x, y = interpolator.y
            guard let below = x.lastIndex(where: { $0 < range.lowerBound }),
                  let above = x.firstIndex(where: { $0 > range.upperBound })
            else {
                throw .invalidParameter("cubic peak removal needs a point outside each end of the range")
            }
            let slopeLow = (yLow - y[below]) / (range.lowerBound - x[below])
            let slopeHigh = (y[above] - yHigh) / (x[above] - range.upperBound)
            curve = { q in
                let t = (q - range.lowerBound) / width
                let t2 = t * t, t3 = t2 * t
                return (2 * t3 - 3 * t2 + 1) * yLow + (t3 - 2 * t2 + t) * width * slopeLow
                    + (-2 * t3 + 3 * t2) * yHigh + (t3 - t2) * width * slopeHigh
            }
        }
        var values = yValues
        for i in inside { values[i] = curve(xValues[i]) }
        return try derived(yValues: values)
    }
}
