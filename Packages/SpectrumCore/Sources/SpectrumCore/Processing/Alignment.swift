import Foundation

/// What an alignment measured: the shift it applies and how well it fits.
public struct AlignmentEstimate: Sendable, Hashable, Codable {
    /// Amount added to every x value, in the spectrum's x unit.
    public var shift: Double
    /// Cross-correlation only: Pearson's r between the shifted spectrum and the
    /// reference over the compared range, from −1 to 1. Near 1 the shapes agree;
    /// below about 0.8 the spectra differ in more than position, so check the shift.
    public var correlation: Double?
    /// Reference peak only: the band top found before shifting.
    public var foundPosition: Double?

    public init(shift: Double, correlation: Double? = nil, foundPosition: Double? = nil) {
        self.shift = shift
        self.correlation = correlation
        self.foundPosition = foundPosition
    }
}

extension Spectrum {
    /// The spectrum moved by the shift ``alignmentShift(_:reference:)`` measures.
    /// Every point keeps its y value; x becomes `x + shift`.
    public func aligned(_ parameters: AlignParameters, reference: Spectrum? = nil) throws(ProcessingError) -> Spectrum {
        try alignedMeasuring(parameters, reference: reference).spectrum
    }

    /// ``aligned(_:reference:)`` together with the estimate that moved it, so a caller
    /// that also shows the shift does not run the search a second time.
    public func alignedMeasuring(
        _ parameters: AlignParameters, reference: Spectrum? = nil
    ) throws(ProcessingError) -> (spectrum: Spectrum, estimate: AlignmentEstimate) {
        let estimate = try alignmentShift(parameters, reference: reference)
        return (try derived(xValues: xValues.map { $0 + estimate.shift }, yValues: yValues), estimate)
    }

    /// Measures the shift that lines this spectrum up with the reference.
    ///
    /// - Reference peak: the highest local band top (lowest for %T) within
    ///   `maxShift` of `peakPosition`, located between samples by a least-squares
    ///   parabola through the five points around it. A top on the edge of the window
    ///   does not count, since the band's real top may lie outside.
    /// - Cross-correlation: both spectra are resampled onto one even grid at the finer
    ///   of their spacings, each has its straight-line trend removed over the compared
    ///   range, and Pearson's r is computed for every shift on that grid up to
    ///   `maxShift`. A parabola through the best three values places the shift
    ///   between grid steps. Removing the trend keeps a baseline tilt from pulling the
    ///   match; offsets and scale do not matter to r. A best match on the ±`maxShift`
    ///   limit throws, because the true shift may lie beyond it.
    ///   A search exceeding the fixed work limit throws with range/shift guidance;
    ///   the limit does not further coarsen the grid or omit candidate shifts.
    public func alignmentShift(_ parameters: AlignParameters, reference: Spectrum? = nil) throws(ProcessingError) -> AlignmentEstimate {
        guard parameters.maxShift.isFinite, parameters.maxShift > 0 else {
            throw .invalidParameter("the largest shift must be a number above 0")
        }
        switch parameters.method {
        case .referencePeak:
            guard let position = parameters.peakPosition, position.isFinite else {
                throw .invalidParameter("reference-peak alignment needs the band's expected position")
            }
            let target = parameters.targetPosition ?? position
            guard target.isFinite else { throw .invalidParameter("the target position must be a number") }
            let found = try bandTop(near: position, within: parameters.maxShift)
            return AlignmentEstimate(shift: target - found, foundPosition: found)
        case .crossCorrelation:
            guard let reference else {
                throw .invalidParameter("cross-correlation alignment needs a reference spectrum")
            }
            return try crossCorrelationShift(to: reference, range: parameters.range, maxShift: parameters.maxShift)
        }
    }

    /// Position of the strongest band top strictly inside `position ± radius`, in the
    /// direction ``alignmentBandDirection`` gives.
    func bandTop(near position: Double, within radius: Double) throws(ProcessingError) -> Double {
        try requireMonotonicX()
        let samples = SortedSamples(self)
        let sign = alignmentBandDirection.sign
        let window = samples.x.indices.filter { abs(samples.x[$0] - position) <= radius }
        guard window.count >= 3, let first = window.first, let last = window.last else {
            throw .invalidParameter("fewer than 3 points lie within \(Self.format(radius)) of \(Self.format(position)); widen the search")
        }
        var best: ClosedRange<Int>?
        var i = first + 1
        while i < last {
            let here = sign * samples.y[i]
            guard here > sign * samples.y[i - 1] else { i += 1; continue }
            var ahead = i + 1
            while ahead < last && sign * samples.y[ahead] == here {
                ahead += 1
            }
            if here > sign * samples.y[ahead] {
                let run = i...(ahead - 1)
                if best.map({ here > sign * samples.y[$0.lowerBound] }) ?? true {
                    best = run
                }
            }
            i = ahead
        }
        guard let plateau = best else {
            throw .invalidParameter("no band top lies within \(Self.format(radius)) of \(Self.format(position)); the spectrum only rises or falls there")
        }
        // Centre flat-topped plateaus instead of biasing to an edge.
        if plateau.lowerBound < plateau.upperBound {
            return (samples.x[plateau.lowerBound] + samples.x[plateau.upperBound]) / 2
        }
        let top = plateau.lowerBound
        // Least-squares parabola through up to two points either side.
        let low = max(0, top - 2), high = min(samples.count - 1, top + 2)
        let xs = Array(samples.x[low...high]), ys = Array(samples.y[low...high])
        guard let vertex = Self.parabolaVertex(x: xs, y: ys),
              vertex >= samples.x[top - 1], vertex <= samples.x[top + 1] else {
            return samples.x[top]
        }
        return vertex
    }

    func crossCorrelationShift(
        to reference: Spectrum, range: ClosedRange<Double>?, maxShift: Double
    ) throws(ProcessingError) -> AlignmentEstimate {
        guard xUnit == reference.xUnit else {
            throw .incompatibleUnits("the spectrum is in \(xUnit.symbol) and the reference in \(reference.xUnit.symbol)")
        }
        guard yUnit == reference.yUnit else {
            throw .incompatibleUnits("the spectrum is stored as \(yUnit.label) and the reference as \(reference.yUnit.label), whatever the plot shows them in; convert one first")
        }
        if Task.isCancelled { throw .cancelled }
        let moving = try LinearInterpolator(self)
        let fixed = try LinearInterpolator(reference)
        if Task.isCancelled { throw .cancelled }
        var step = min(abs(meanXStep), abs(reference.meanXStep))
        guard step > 0, step.isFinite else { throw .tooFewPoints(needed: 2, available: min(pointCount, reference.pointCount)) }
        // Cap the work for very finely sampled spectra.
        let overlap = min(fixed.range.upperBound, moving.range.upperBound) - max(fixed.range.lowerBound, moving.range.lowerBound)
        step = max(step, overlap / 20_000)
        // Shifts are tried on whole grid steps out to the first step at or past the
        // limit, so a best match just inside it still has a neighbour on each side.
        let steps = (maxShift / step).rounded(.up)
        // Keep the lag count bounded independently of the total-work check below.
        guard steps.isFinite, steps <= 20_000 else {
            throw .invalidParameter("the largest shift spans more than 20 000 point spacings (\(Self.format(step)) each); lower it")
        }
        let reach = max(1, Int(steps))
        let margin = Double(reach) * step
        // Compare only where the moved spectrum covers the range for every shift tried.
        var lower = max(fixed.range.lowerBound, moving.range.lowerBound + margin)
        var upper = min(fixed.range.upperBound, moving.range.upperBound - margin)
        if let range {
            lower = max(lower, range.lowerBound)
            upper = min(upper, range.upperBound)
        }
        guard lower < upper else { throw .noOverlap }
        let count = Int(((upper - lower) / step).rounded(.down)) + 1
        guard count >= 10 else {
            throw .invalidParameter("the compared range holds fewer than 10 points; widen it or lower the largest shift")
        }
        // Bound all candidate passes before allocating the grid or score buffers.
        // Reject explicitly rather than silently sacrificing grid or lag accuracy.
        let plan = try AlignmentSearchPlan(gridPointCount: count, reach: reach, sourcePointCount: moving.x.count)
        let grid = (0..<count).map { lower + Double($0) * step }
        // The grid's mean and spread are the same at every shift: work them out once.
        let line = Detrending(x: grid)
        var target = [Double](repeating: 0, count: count)
        let fixedSlack = Self.interpolationSlack(for: fixed.range)
        let movingSlack = Self.interpolationSlack(for: moving.range)
        guard line.detrend(grid.map {
            let q = Self.clampedToRange($0, fixed.range, slack: fixedSlack)
            return fixed.value(at: q) ?? 0
        }, into: &target) else {
            throw .invalidParameter("the reference is flat over the compared range")
        }

        // nil marks a shift at which the moved spectrum is flat over the range (a lone
        // feature moved out of it): that shift cannot be scored, but others can.
        var scores = [Double?](repeating: nil, count: 2 * reach + 1)
        // Reused at every shift rather than allocated per pass.
        var values = [Double](repeating: 0, count: count)
        var candidate = [Double](repeating: 0, count: count)
        for k in -reach...reach {
            // Let a superseded preview stop between passes and while sampling.
            if Task.isCancelled { throw .cancelled }
            let shift = Double(k) * step
            // The spectrum moved by +shift has, at x, the value it had at x − shift.
            // Those x ascend, so one bracket can walk the source from the first
            // queried position. Dense sources use binary lookup instead; both
            // interpolation paths give exactly the same values and score sums.
            let firstQ = Self.clampedToRange(grid[0] - shift, moving.range, slack: movingSlack)
            var bracket = plan.usesBinaryInterpolation ? 0 : moving.alignmentStartingBracket(at: firstQ)
            for j in 0..<count {
                if j.isMultiple(of: 256), Task.isCancelled { throw .cancelled }
                let q = Self.clampedToRange(grid[j] - shift, moving.range, slack: movingSlack)
                values[j] = plan.usesBinaryInterpolation
                    ? moving.value(at: q) ?? 0
                    : moving.value(at: q, hint: &bracket) ?? 0
            }
            guard line.detrend(values, into: &candidate) else { continue }
            var score = 0.0
            for j in 0..<count { score += candidate[j] * target[j] }
            scores[k + reach] = score
        }
        guard let bestIndex = scores.indices.filter({ scores[$0] != nil }).max(by: { scores[$0]! < scores[$1]! }) else {
            throw .invalidParameter("the spectrum is flat over the compared range")
        }
        guard bestIndex > 0, bestIndex < scores.count - 1 else {
            throw .invalidParameter("the best match lies at the ±\(Self.format(maxShift)) limit, so the shift may be larger; raise the largest shift")
        }
        let b = scores[bestIndex]!
        // A flat neighbour has no score, so the best grid step stands unrefined.
        let (a, c) = (scores[bestIndex - 1] ?? b, scores[bestIndex + 1] ?? b)
        let refinable = scores[bestIndex - 1] != nil && scores[bestIndex + 1] != nil
        let curvature = a - 2 * b + c
        let offset = refinable && curvature < 0 ? 0.5 * (a - c) / curvature : 0
        let shift = (Double(bestIndex - reach) + offset) * step
        guard abs(shift) <= maxShift else {
            throw .invalidParameter("the best match lies at the ±\(Self.format(maxShift)) limit, so the shift may be larger; raise the largest shift")
        }
        let correlation = min(1, b - 0.25 * (a - c) * offset)
        return AlignmentEstimate(shift: shift, correlation: correlation)
    }

    /// Values minus their least-squares line, scaled to unit length, so dot
    /// products of two such vectors are Pearson's r. nil for a flat input.
    static func detrended(_ values: [Double], x: [Double]) -> [Double]? {
        var residual = [Double](repeating: 0, count: values.count)
        return Detrending(x: x).detrend(values, into: &residual) ? residual : nil
    }

    /// x of the vertex of the least-squares parabola through the points, or nil when
    /// they do not bend.
    static func parabolaVertex(x: [Double], y: [Double]) -> Double? {
        guard x.count >= 3 else { return nil }
        // Centre x for a well-conditioned 3×3 normal system.
        let x0 = x.reduce(0, +) / Double(x.count)
        var s = [Double](repeating: 0, count: 5), t = [Double](repeating: 0, count: 3)
        for (xi, yi) in zip(x, y) {
            let d = xi - x0
            var p = 1.0
            for k in 0..<5 {
                s[k] += p
                if k < 3 { t[k] += p * yi }
                p *= d
            }
        }
        // Solve [s0 s1 s2; s1 s2 s3; s2 s3 s4] · [c0 c1 c2] = t by Cramer's rule.
        func det(_ m: [[Double]]) -> Double {
            m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1])
                - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
                + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0])
        }
        let m = [[s[0], s[1], s[2]], [s[1], s[2], s[3]], [s[2], s[3], s[4]]]
        let d = det(m)
        guard d != 0 else { return nil }
        let c1 = det([[s[0], t[0], s[2]], [s[1], t[1], s[3]], [s[2], t[2], s[4]]]) / d
        let c2 = det([[s[0], s[1], t[0]], [s[1], s[2], t[1]], [s[2], s[3], t[2]]]) / d
        guard c2 != 0, c1.isFinite, c2.isFinite else { return nil }
        return x0 - c1 / (2 * c2)
    }

    /// Rounding slack for endpoint queries, matching `Resampling.swift`.
    private static func interpolationSlack(for range: ClosedRange<Double>) -> Double {
        max(range.upperBound - range.lowerBound, max(abs(range.lowerBound), abs(range.upperBound))) * 1e-12
    }

    /// Clamps `q` onto `range` when it misses an endpoint only by floating-point
    /// rounding, so boundary queries evaluate at the endpoint instead of falling back to 0.
    private static func clampedToRange(_ q: Double, _ range: ClosedRange<Double>, slack: Double) -> Double {
        let clamped = min(max(q, range.lowerBound), range.upperBound)
        return abs(clamped - q) <= slack ? clamped : q
    }

    static func format(_ value: Double) -> String {
        String(format: "%g", value)
    }
}

/// Least-squares line removal over one fixed x grid, with the grid's own sums (its
/// mean and spread) worked out once for every set of values detrended on it. The
/// sums run in the same order as a one-off fit, so the results are identical.
struct Detrending {
    let x: [Double]
    let meanX: Double
    let sxx: Double

    init(x: [Double]) {
        self.x = x
        let n = Double(x.count)
        meanX = x.reduce(0, +) / n
        var sxx = 0.0
        for xi in x { sxx += (xi - meanX) * (xi - meanX) }
        self.sxx = sxx
    }

    /// Writes `values` minus their least-squares line, scaled to unit length, into
    /// `residual` (as long as `x`). False, leaving `residual` unspecified, for a flat
    /// input.
    func detrend(_ values: [Double], into residual: inout [Double]) -> Bool {
        let n = Double(values.count)
        let meanY = values.reduce(0, +) / n
        var sxy = 0.0
        for (xi, yi) in zip(x, values) { sxy += (xi - meanX) * (yi - meanY) }
        let slope = sxx > 0 ? sxy / sxx : 0
        var squares = 0.0
        for i in values.indices {
            let r = values[i] - meanY - slope * (x[i] - meanX)
            residual[i] = r
            squares += r * r
        }
        let norm = squares.squareRoot()
        guard norm > 0, norm.isFinite else { return false }
        for i in values.indices { residual[i] /= norm }
        return true
    }
}
