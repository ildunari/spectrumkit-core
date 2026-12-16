/// Reads y values off a spectrum at any x, for the plot cursor and multi-cursor.
///
/// Build one per spectrum and keep it while the cursor moves: the initializer
/// sorts the points once, and each lookup after that is a binary search.
/// Between two points the value comes from the straight line joining them,
/// which is the same line the plot draws.
public struct SpectrumReadout: Sendable {
    let samples: SortedSamples

    public init(_ spectrum: Spectrum) {
        samples = SortedSamples(spectrum)
    }

    /// Lowest and highest x the readout covers.
    public var xRange: ClosedRange<Double> { samples.lowerX...samples.upperX }

    /// The interpolated y at `x`, or `nil` when `x` lies outside the spectrum.
    public func value(at x: Double) -> Double? {
        samples.interpolate(at: x)
    }

    /// One interpolated y per cursor position, `nil` where a cursor lies outside.
    public func values(at xs: [Double]) -> [Double?] {
        xs.map(samples.interpolate(at:))
    }

    /// The measured point closest in x to `x`, for snapping a cursor to real data.
    /// `index` refers to the spectrum's own arrays. Ties go to the lower x.
    public func nearestPoint(to x: Double) -> (index: Int, x: Double, y: Double)? {
        guard x.isFinite else { return nil }
        let upper = samples.lowerBound(x)
        let candidates = [upper - 1, upper].filter { $0 >= 0 && $0 < samples.count }
        guard let best = candidates.min(by: { abs(samples.x[$0] - x) < abs(samples.x[$1] - x) }) else {
            return nil
        }
        return (samples.originalIndex[best], samples.x[best], samples.y[best])
    }
}

extension Spectrum {
    /// The interpolated y at `x`, or `nil` outside the spectrum. For repeated
    /// lookups on the same spectrum, keep a ``SpectrumReadout`` instead.
    public func value(at x: Double) -> Double? {
        SpectrumReadout(self).value(at: x)
    }
}
