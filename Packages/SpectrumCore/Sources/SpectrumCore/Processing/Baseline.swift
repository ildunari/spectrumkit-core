import Foundation

/// One point the linear baseline passes through.
public struct LinearBaselineAnchor: Sendable, Hashable, Codable {
    public var x: Double
    /// Fixed baseline height here, in the spectrum's own y unit (%T for a
    /// transmittance spectrum), or nil to take the spectrum's own y at `x`
    /// (interpolated between points).
    public var y: Double?

    public init(x: Double, y: Double? = nil) {
        self.x = x
        self.y = y
    }
}

/// Adaptive baseline (decision D08), with settings from `AdaptiveBaselineParameters`.
///
/// Spectragryph's help describes its adaptive baseline as a single pass with no fitting
/// or iteration: a 0% percentile filter (a rolling minimum) followed by a moving average,
/// both with the same interval size, which comes from the coarseness setting. Exports
/// from Spectragryph 1.2.16.1 (TestData/spectra/reference-results/spectragryph) pin down
/// the rest, and this implementation reproduces them to the last printed digit:
///
/// 1. The spectrum is first smoothed with a 5-point moving average (mirrored ends), in its own y unit
///    (%T for a transmittance spectrum). This smoothed copy is used only to find the
///    baseline; the subtraction uses the original values.
/// 2. The half-window is `coarseness% × point count / 400` points, rounded down and at
///    least 1. It depends on the number of points, not on the x range, so cropping a
///    spectrum shrinks the window in cm⁻¹ for the same percentage.
/// 3. Rolling minimum of the smoothed spectrum, with windows truncated at the ends.
/// 4. Moving average of that minimum with the same half-window, mirrored at the ends
///    (the point next to the edge is reflected, the edge point itself is not repeated).
/// 5. Each `offset` step adds 0.1% of the smoothed spectrum's y range to the baseline.
///    Spectragryph's offset slider runs from −100 ("down") to +100 ("up").
///
/// Spectragryph versions from before about 2023 behaved differently: no smoothing, a
/// moving average truncated at the ends, and an unknown offset scale. Steps saved by
/// SpectrumKit before it learned the percentage scale (`legacyWindowWidth`) replay that
/// older behaviour, with the window width in x units and the offset in y units.
///
/// On a straight sloped background the rolling minimum takes the low end of each
/// window, so the baseline sits `|slope| × half-width` below the background and the
/// corrected spectrum is flat but lifted by that amount. Spectragryph does the same.
///
/// %T spectra are corrected in absorbance and converted back. A background adds to
/// absorbance but multiplies transmittance, and bands are dips in %T, so a rolling
/// minimum taken on %T would follow the bands instead of the background and leave a
/// corrected spectrum near 0 %T. For %T input the smoothed %T is converted to
/// absorbance before step 3, the offset is a share of its absorbance range, and the
/// corrected spectrum's background sits at 100 %T. Spectragryph does this too.
///
/// %R spectra are refused (`requireUpwardBands(for:)`): their bands are dips too, but
/// no reflectance-domain baseline convention has been validated, and the %T route
/// does not apply, because reflectance is not a transmittance.
extension Spectrum {
    /// The adaptive baseline as its own spectrum, for previews and for "create baseline
    /// spectrum". The notes on this extension describe the algorithm.
    public func adaptiveBaseline(_ parameters: AdaptiveBaselineParameters) throws(ProcessingError) -> Spectrum {
        let baseline = try adaptiveBaselineValues(parameters)
        return try inAbsorbance { spectrum throws(ProcessingError) in
            try spectrum.derived(yValues: baseline)
        }
    }

    /// This spectrum minus its adaptive baseline.
    public func subtractingAdaptiveBaseline(_ parameters: AdaptiveBaselineParameters) throws(ProcessingError) -> Spectrum {
        let baseline = try adaptiveBaselineValues(parameters)
        return try inAbsorbance { spectrum throws(ProcessingError) in
            try spectrum.derived(yValues: zip(spectrum.yValues, baseline).map { $0 - $1 })
        }
    }

    /// The baseline through `anchors`: straight lines between neighbouring anchors,
    /// extended past the outermost anchors along the first and last segment.
    /// With two anchors this is a single sloped line.
    public func linearBaseline(anchors: [LinearBaselineAnchor]) throws(ProcessingError) -> Spectrum {
        let anchors = try anchorsInWorkingUnit(anchors)
        return try inAbsorbance { spectrum throws(ProcessingError) in
            try spectrum.derived(yValues: spectrum.linearBaselineValues(anchors: anchors))
        }
    }

    /// This spectrum minus the linear baseline through `anchors`.
    public func subtractingLinearBaseline(anchors: [LinearBaselineAnchor]) throws(ProcessingError) -> Spectrum {
        let anchors = try anchorsInWorkingUnit(anchors)
        return try inAbsorbance { spectrum throws(ProcessingError) in
            let baseline = try spectrum.linearBaselineValues(anchors: anchors)
            return try spectrum.derived(yValues: zip(spectrum.yValues, baseline).map { $0 - $1 })
        }
    }

    /// Runs `body` on this spectrum, or for %T on its absorbance, converting the result back.
    /// %T at or below zero (noise near total absorption) is floored the way the plot
    /// floors it (`YAxisConversion.minimumTransmittancePercent`, A = 6), so one such
    /// point does not stop the correction.
    func inAbsorbance(_ body: (Spectrum) throws(ProcessingError) -> Spectrum) throws(ProcessingError) -> Spectrum {
        guard yUnit == .transmittancePercent else { return try body(self) }
        return try body(absorbanceForProcessing()).converted(to: .transmittancePercent)
    }

    /// This %T spectrum in absorbance, with %T at or below zero floored as `inAbsorbance` floors it.
    func absorbanceForProcessing() throws(ProcessingError) -> Spectrum {
        try derived(yValues: yValues.map(YAxisConversion.absorbance(fromTransmittancePercent:)), yUnit: .absorbance)
    }

    /// Refuses percent reflectance for a baseline that fits a lower envelope (the
    /// adaptive rolling minimum, AsLS, arPLS). Those assume bands point up from the
    /// background, and %R bands are dips, so the envelope would follow the bands
    /// instead of the background: a 40 %R band on a 100 %R background comes out near
    /// 0 with a false hump at the ends. Converting through %T would be wrong too,
    /// because reflectance is not a transmittance. Reference Correction can write log(1/R) or
    /// Kubelka–Munk instead, where bands point up; anchored baselines (linear,
    /// scattering) follow the points the user picks and still accept %R.
    func requireUpwardBands(for method: String) throws(ProcessingError) {
        guard yUnit == .reflectancePercent else { return }
        throw .incompatibleUnits(
            "the \(method) baseline fits under the bands, and %R bands are dips, so it would follow the bands instead of the background. "
                + "Make Reference Correction's result absorbance (log 1/R) or Kubelka–Munk, or use a linear or scattering baseline with anchors")
    }

    // MARK: - Adaptive

    /// The adaptive baseline's y values, in absorbance for a %T spectrum and in the
    /// spectrum's own unit otherwise.
    func adaptiveBaselineValues(_ parameters: AdaptiveBaselineParameters) throws(ProcessingError) -> [Double] {
        guard parameters.offset.isFinite else {
            throw .invalidParameter("offset must be a finite number")
        }
        try requireUpwardBands(for: "adaptive")
        try requirePoints(2)
        try requireMonotonicX()
        let isTransmittance = yUnit == .transmittancePercent
        func toWorkingUnit(_ y: Double) -> Double {
            isTransmittance ? YAxisConversion.absorbance(fromTransmittancePercent: y) : y
        }

        if let width = parameters.legacyWindowWidth {
            guard width.isFinite, width > 0 else {
                throw .invalidParameter("window width must be a positive number")
            }
            let requested = (width / (2 * abs(meanXStep))).rounded()
            // Both legacy filters truncate at the ends: any half-width beyond
            // the spectrum's extent has exactly the same full-window result.
            // Bound in floating point before conversion, including overflow to ∞.
            let extent = pointCount - 1
            let halfWidth = requested >= Double(extent) ? extent : max(1, Int(exactly: requested) ?? 1)
            let minimum = Self.rollingMinimum(yValues.map(toWorkingUnit), halfWidth: halfWidth)
            return Self.truncatedMovingAverage(minimum, halfWidth: halfWidth).map { $0 + parameters.offset }
        }

        guard parameters.coarseness.isFinite, parameters.coarseness > 0, parameters.coarseness <= 100 else {
            throw .invalidParameter("coarseness must be above 0% and at most 100%")
        }
        let smoothed = Self.mirroredMovingAverage(yValues, halfWidth: 2).map(toWorkingUnit)
        let halfWidth = AdaptiveBaselineParameters.halfWidth(coarseness: parameters.coarseness, pointCount: pointCount)
        let minimum = Self.rollingMinimum(smoothed, halfWidth: halfWidth)
        let range = (smoothed.max() ?? 0) - (smoothed.min() ?? 0)
        let shift = parameters.offset * AdaptiveBaselineParameters.offsetStep * range
        return Self.mirroredMovingAverage(minimum, halfWidth: halfWidth).map { $0 + shift }
    }

    /// Minimum of each window `[i - h, i + h]`, truncated at the ends.
    /// Uses a monotonic queue of indices, so it costs O(n) for any window size.
    static func rollingMinimum(_ values: [Double], halfWidth h: Int) -> [Double] {
        let n = values.count
        var result = [Double](repeating: 0, count: n)
        // Indices whose values increase from front to back; the front is the window minimum.
        var queue = [Int]()
        queue.reserveCapacity(n)
        var front = 0
        var nextToAdd = 0
        for i in 0..<n {
            let windowEnd = min(n - 1, i + h)
            while nextToAdd <= windowEnd {
                while queue.count > front, values[queue[queue.count - 1]] >= values[nextToAdd] {
                    queue.removeLast()
                }
                queue.append(nextToAdd)
                nextToAdd += 1
            }
            let windowStart = max(0, i - h)
            while queue[front] < windowStart { front += 1 }
            result[i] = values[queue[front]]
        }
        return result
    }

    /// Unweighted mean of each window `[i - h, i + h]`, truncated at the ends.
    static func truncatedMovingAverage(_ values: [Double], halfWidth h: Int) -> [Double] {
        let n = values.count
        var prefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + values[i] }
        return (0..<n).map { i in
            let lower = max(0, i - h)
            let upper = min(n - 1, i + h)
            return (prefix[upper + 1] - prefix[lower]) / Double(upper - lower + 1)
        }
    }

    /// Unweighted mean of each window `[i - h, i + h]`, with the values mirrored past
    /// the ends: index −1 reads index 1 and index n reads index n − 2. Windows wider
    /// than the spectrum keep reflecting back and forth.
    static func mirroredMovingAverage(_ values: [Double], halfWidth h: Int) -> [Double] {
        let n = values.count
        guard n > 1 else { return values }
        let period = 2 * (n - 1)
        func mirrored(_ i: Int) -> Double {
            var j = abs(i) % period
            if j >= n { j = period - j }
            return values[j]
        }
        var prefix = [Double](repeating: 0, count: n + 2 * h + 1)
        for k in 0..<(n + 2 * h) { prefix[k + 1] = prefix[k] + mirrored(k - h) }
        let width = Double(2 * h + 1)
        return (0..<n).map { (i: Int) -> Double in
            let sum: Double = prefix[i + 2 * h + 1] - prefix[i]
            return sum / width
        }
    }

    // MARK: - Linear

    /// `anchors` with fixed heights moved into the unit `inAbsorbance` works in, so an
    /// explicit height means the same as reading the spectrum there. A %T height must
    /// be above 0: unlike a noisy measured point, a chosen height of 0 %T or less has
    /// no absorbance, and flooring it would silently put the baseline at A = 6.
    func anchorsInWorkingUnit(_ anchors: [LinearBaselineAnchor]) throws(ProcessingError) -> [LinearBaselineAnchor] {
        guard yUnit == .transmittancePercent else { return anchors }
        var converted = anchors
        for i in converted.indices {
            guard let y = converted[i].y else { continue }
            guard y.isFinite else { throw .invalidParameter("anchor y must be finite") }
            guard y > 0 else {
                throw .invalidParameter("anchor y must be above 0 %T on a transmittance spectrum (got \(y))")
            }
            converted[i].y = YAxisConversion.absorbance(fromTransmittancePercent: y)
        }
        return converted
    }

    func linearBaselineValues(anchors: [LinearBaselineAnchor]) throws(ProcessingError) -> [Double] {
        guard anchors.count >= 2 else {
            throw .invalidParameter("a linear baseline needs at least two anchors")
        }
        let interpolator = try LinearInterpolator(self)

        var points: [(x: Double, y: Double)] = []
        for anchor in anchors {
            guard anchor.x.isFinite else { throw .invalidParameter("anchor x must be finite") }
            if let y = anchor.y {
                guard y.isFinite else { throw .invalidParameter("anchor y must be finite") }
                points.append((anchor.x, y))
            } else {
                guard let y = interpolator.value(at: anchor.x) else { throw .outsideRange(x: anchor.x) }
                points.append((anchor.x, y))
            }
        }
        points.sort { $0.x < $1.x }
        for i in 1..<points.count where points[i].x == points[i - 1].x {
            throw .invalidParameter("two anchors share x = \(points[i].x)")
        }

        return xValues.map { x in
            // Segment whose right anchor is the first one past x, clamped to the end segments.
            var right = points.firstIndex { $0.x > x } ?? points.count - 1
            right = min(max(right, 1), points.count - 1)
            let a = points[right - 1], b = points[right]
            return a.y + (x - a.x) * (b.y - a.y) / (b.x - a.x)
        }
    }
}
