import Foundation

extension Spectrum {
    /// This spectrum interpolated onto the grid `parameters` describes (see
    /// ``ResampleParameters``). `reference` is the entry whose x values an entry grid
    /// uses. Grid points outside this spectrum's x range are dropped, not extrapolated;
    /// the rest keep the grid's order.
    public func resampled(
        _ parameters: ResampleParameters, reference: Spectrum? = nil
    ) throws(ProcessingError) -> Spectrum {
        switch parameters.grid {
        case .uniform:
            guard let start = parameters.start, let end = parameters.end else {
                throw .invalidParameter("a uniform grid needs a start and an end")
            }
            let unit = parameters.xUnit ?? xUnit
            let grid = try Self.uniformGrid(from: start, to: end, step: parameters.step, pointCount: parameters.pointCount)
            return try converted(toX: unit).resampled(onto: grid, method: parameters.method)
        case .entry:
            guard let reference else {
                throw .invalidParameter("resampling onto another spectrum's grid needs that spectrum")
            }
            return try converted(toX: reference.xUnit).resampled(onto: reference.xValues, method: parameters.method)
        }
    }

    /// `grid` (in this spectrum's x unit) with y interpolated by `method`; grid points
    /// outside this spectrum's x range are left out.
    public func resampled(
        onto grid: [Double], method: ResampleParameters.Method = .linear
    ) throws(ProcessingError) -> Spectrum {
        guard !grid.isEmpty else { throw .invalidParameter("target grid must not be empty") }
        guard grid.allSatisfy(\.isFinite) else { throw .invalidParameter("grid x values must be finite") }
        guard XGrid.direction(of: grid) != nil else { throw .xNotMonotonic }
        let curve = try ResampleCurve(self, method: method)
        // A cubic spline through strictly positive %T samples can overshoot <= 0%T near
        // sharp deep bands; clamp overshoot to the minimum positive input sample so
        // downstream %T -> absorbance stays finite without inventing an A = 6 spike.
        let positiveTransmittanceFloor: Double? = (method == .cubicSpline && yUnit == .transmittancePercent
            && yValues.allSatisfy { $0 > 0 })
            ? yValues.min()
            : nil
        // Accept grid ends that miss the data's ends by rounding (a grid computed in
        // another unit), and evaluate them at the data's end.
        let span = curve.x[curve.x.count - 1] - curve.x[0]
        let slack = max(span, abs(curve.x[0])) * 1e-12
        var x = [Double](), y = [Double]()
        x.reserveCapacity(grid.count)
        y.reserveCapacity(grid.count)
        for q in grid {
            let clamped = min(max(q, curve.x[0]), curve.x[curve.x.count - 1])
            guard abs(clamped - q) <= slack else { continue }
            var value = curve.value(at: clamped)
            if let floor = positiveTransmittanceFloor, value <= 0 {
                value = floor
            }
            x.append(q)
            y.append(value)
        }
        guard !x.isEmpty else { throw .noOverlap }
        return try derived(xValues: x, yValues: y)
    }

    /// Evenly spaced x from `start` towards `end` (either direction): `pointCount`
    /// points including both ends (`numpy.linspace`), or every `step` up to the last
    /// one that does not pass `end` (with 1e-9 of a step to spare for rounding).
    public static func uniformGrid(
        from start: Double, to end: Double, step: Double?, pointCount: Int?
    ) throws(ProcessingError) -> [Double] {
        guard start.isFinite, end.isFinite, start != end else {
            throw .invalidParameter("the grid's start and end must be different finite numbers")
        }
        let span = end - start
        let count: Int
        let spacing: Double
        switch (step, pointCount) {
        case let (step?, nil):
            guard step.isFinite, step > 0 else { throw .invalidParameter("grid step must be above 0") }
            let steps = (abs(span) / step + 1e-9).rounded(.down)
            guard steps < Double(ResampleParameters.maximumPointCount) else {
                throw .invalidParameter("the grid would have more than \(ResampleParameters.maximumPointCount) points")
            }
            count = Int(steps) + 1
            spacing = span < 0 ? -step : step
        case let (nil, count?):
            guard count >= 2, count <= ResampleParameters.maximumPointCount else {
                throw .invalidParameter("grid point count must be 2 to \(ResampleParameters.maximumPointCount)")
            }
            // numpy.linspace: start + i·(span / (n − 1)), with the end exact.
            let delta: Double = span / Double(count - 1)
            var grid = (0..<count).map { (i: Int) -> Double in start + Double(i) * delta }
            grid[count - 1] = end
            return grid
        default:
            throw .invalidParameter("give the grid either a step or a point count")
        }
        return (0..<count).map { start + Double($0) * spacing }
    }

    /// This spectrum with x in `unit`, or `.incompatibleUnits` when a value has no
    /// counterpart there (zero or below, between wavenumber and wavelength).
    private func converted(toX unit: XUnit) throws(ProcessingError) -> Spectrum {
        guard let converted = convertingX(to: unit) else {
            throw .incompatibleUnits("x values at or below zero cannot convert from \(xUnit.symbol) to \(unit.symbol)")
        }
        return converted
    }
}

/// One spectrum's points in ascending x, ready to evaluate by linear or natural cubic
/// spline interpolation.
struct ResampleCurve {
    let x: [Double]
    let y: [Double]
    let method: ResampleParameters.Method
    /// Second derivatives at each point for the cubic spline; empty for linear.
    private let curvature: [Double]
    private let linear: LinearInterpolator

    init(_ spectrum: Spectrum, method: ResampleParameters.Method) throws(ProcessingError) {
        linear = try LinearInterpolator(spectrum)
        x = linear.x
        y = linear.y
        self.method = method
        curvature = method == .cubicSpline ? Self.naturalSplineCurvature(x: x, y: y) : []
    }

    /// y at `q`, which must lie inside `x`'s range.
    func value(at q: Double) -> Double {
        guard method == .cubicSpline, x.count >= 3 else { return linear.value(at: q) ?? y[0] }
        // Interval k with x[k] <= q <= x[k + 1].
        var low = 0, high = x.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if x[mid] <= q { low = mid } else { high = mid }
        }
        let h = x[high] - x[low]
        let a = x[high] - q, b = q - x[low]
        let m0 = curvature[low], m1 = curvature[high]
        return m0 * a * a * a / (6 * h) + m1 * b * b * b / (6 * h)
            + (y[low] / h - m0 * h / 6) * a + (y[high] / h - m1 * h / 6) * b
    }

    /// Second derivatives of the natural cubic spline (zero at both ends) through the
    /// points, from the usual tridiagonal system solved by the Thomas algorithm
    /// (Press et al., Numerical Recipes, 3rd ed., §3.3). Matches
    /// `scipy.interpolate.CubicSpline(x, y, bc_type="natural")`.
    static func naturalSplineCurvature(x: [Double], y: [Double]) -> [Double] {
        let n = x.count
        guard n >= 3 else { return [Double](repeating: 0, count: n) }
        var m = [Double](repeating: 0, count: n)
        // Unknowns m[1]…m[n−2]: h[i−1]·m[i−1] + 2(h[i−1] + h[i])·m[i] + h[i]·m[i+1] = rhs[i].
        var diagonal = [Double](repeating: 0, count: n)
        var rhs = [Double](repeating: 0, count: n)
        for i in 1..<(n - 1) {
            let h0 = x[i] - x[i - 1], h1 = x[i + 1] - x[i]
            diagonal[i] = 2 * (h0 + h1)
            rhs[i] = 6 * ((y[i + 1] - y[i]) / h1 - (y[i] - y[i - 1]) / h0)
        }
        // Forward sweep: the sub-diagonal of row i is h[i−1], the super-diagonal h[i].
        for i in 2..<(n - 1) {
            let h = x[i] - x[i - 1]
            let w = h / diagonal[i - 1]
            diagonal[i] -= w * h
            rhs[i] -= w * rhs[i - 1]
        }
        for i in stride(from: n - 2, through: 1, by: -1) {
            let h1 = x[i + 1] - x[i]
            m[i] = (rhs[i] - h1 * m[i + 1]) / diagonal[i]
        }
        return m
    }
}

extension ProcessingParameters {
    /// The x unit the step leaves a spectrum in when it gets one in `unit`, matching
    /// what the step's transform returns. Three kinds change it: Resample, to its
    /// grid's unit (a legacy grid with no stored unit keeps `unit`) or to the unit of
    /// the spectrum whose grid it copies (`referenceUnit`, by entry id; nil keeps
    /// `unit`); Raman Shift, to Raman shift or back to wavelength in nm; and Pixel
    /// Calibration, to its selected unit. The switch lists every kind so a new one
    /// has to say whether it changes the unit.
    public func outputXUnit(from unit: XUnit, referenceUnit: (UUID) -> XUnit? = { _ in nil }) -> XUnit {
        switch self {
        case let .resample(p):
            switch p.grid {
            case .uniform: return p.xUnit ?? unit
            case .entry: return p.referenceEntryID.flatMap(referenceUnit) ?? unit
            }
        case let .ramanShift(p):
            switch p.direction {
            case .toShift: return .ramanShift
            case .toWavelength: return .wavelengthNanometers
            }
        case let .pixelCalibration(p):
            return p.outputUnit
        case .baselineLinear, .baselineAdaptive, .baselineScattering, .normalize,
             .smoothMovingAverage, .smoothSavitzkyGolay, .cutRange, .scaleShift,
             .arithmetic, .derivative, .absorbanceTransmittance, .baselineAsLS,
             .baselineArPLS, .smoothPercentile, .smoothSimple, .align,
             .referenceCorrection, .snv, .msc, .detrend, .removeSpikes, .removePeak,
             .merge, .smoothBaselineSelective, .sensitivityCorrection:
            return unit
        }
    }
}

extension Array where Element == ProcessingStep {
    /// The x unit a spectrum stored in `unit` is in when it reaches the step `stepID`,
    /// or after the whole history when `stepID` is nil or not found. Disabled steps and
    /// those in `skipped` (failed on replay) leave it alone. Ranges stored in a step
    /// are in this unit.
    public func xUnit(
        before stepID: UUID?, from unit: XUnit, skipped: Set<UUID> = [],
        referenceUnit: (UUID) -> XUnit? = { _ in nil }
    ) -> XUnit {
        var current = unit
        for step in self {
            if step.id == stepID { break }
            guard step.isEnabled, !skipped.contains(step.id) else { continue }
            current = step.parameters.outputXUnit(from: current, referenceUnit: referenceUnit)
        }
        return current
    }
}
