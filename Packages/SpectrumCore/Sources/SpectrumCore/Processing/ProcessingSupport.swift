import Foundation

/// Why a processing tool could not produce a result.
///
/// Every processing function returns a new `Spectrum` and leaves its input untouched,
/// so a thrown error never leaves a half-edited spectrum behind.
public enum ProcessingError: Error, Equatable, Sendable, LocalizedError {
    /// A parameter is out of its allowed range; the string names it and the rule.
    case invalidParameter(String)
    /// The tool needs at least `needed` points and the spectrum has `available`.
    case tooFewPoints(needed: Int, available: Int)
    /// The x values are not strictly increasing or strictly decreasing.
    case xNotMonotonic
    /// The tool assumes evenly spaced x values and these are not.
    case nonUniformSpacing
    /// A requested x position or range lies outside the spectrum.
    case outsideRange(x: Double)
    /// No points fall inside the requested range.
    case emptyRange
    /// Two spectra have no x range in common.
    case noOverlap
    /// The spectra or the tool disagree about units; the string explains how.
    case incompatibleUnits(String)
    /// A division by zero would happen at this x position.
    case divisionByZero(x: Double)
    /// %T is zero or negative at this x position, so log10 is undefined.
    case nonPositiveTransmittance(x: Double)
    /// The reference (blank) minus the dark is zero or negative at this x position,
    /// so the sample has nothing to be measured against there.
    case nonPositiveReference(x: Double)
    /// Reflectance is zero or negative at this x position, so the Kubelka–Munk
    /// function or log₁₀ is undefined.
    case nonPositiveReflectance(x: Double)
    /// An arithmetic step names another entry whose spectrum was not supplied.
    case missingOperand(UUID)
    /// The step requires identical x values and the spectra's x values differ.
    case gridMismatch
    /// This kind of step has no implementation yet; the string names it.
    case unsupported(String)
    /// The task running the tool was cancelled before it finished (an iterative
    /// baseline superseded by a newer preview).
    case cancelled
    /// The result failed `Spectrum`'s own checks, usually because it overflowed.
    case invalidResult(SpectrumError)

    public var errorDescription: String? {
        switch self {
        case let .invalidParameter(detail): "Invalid setting: \(detail)."
        case let .tooFewPoints(needed, available): "The step needs at least \(needed) points; the spectrum has \(available)."
        case .xNotMonotonic: "The x values must run strictly up or strictly down."
        case .nonUniformSpacing: "This step needs evenly spaced x values."
        case let .outsideRange(x): "x = \(x) is outside the spectrum."
        case .emptyRange: "No points fall inside the range."
        case .noOverlap: "The spectra have no x range in common."
        case let .incompatibleUnits(detail): "The units do not match: \(detail)."
        case let .divisionByZero(x): "Division by zero at x = \(x)."
        case let .nonPositiveTransmittance(x): "%T is zero or negative at x = \(x), so it has no absorbance."
        case let .nonPositiveReference(x): "The reference minus the dark is zero or negative at x = \(x)."
        case let .nonPositiveReflectance(x): "Reflectance is zero or negative at x = \(x), so it has no Kubelka–Munk or log value."
        case let .missingOperand(id): "The step refers to spectrum \(id.uuidString), which was not supplied."
        case .gridMismatch: "The spectra do not share the same x values."
        case let .unsupported(name): "SpectrumCore does not implement \(name) yet."
        case .cancelled: "The step was cancelled."
        case let .invalidResult(error): "The result is not a valid spectrum (\(error))."
        }
    }
}

extension Spectrum {
    /// Builds the output spectrum of a processing tool: a new id, the same name and
    /// units unless the tool changes them.
    func derived(
        xValues: [Double]? = nil,
        yValues: [Double],
        xUnit: XUnit? = nil,
        yUnit: YUnit? = nil
    ) throws(ProcessingError) -> Spectrum {
        do throws(SpectrumError) {
            return try Spectrum(
                name: name,
                xValues: xValues ?? self.xValues,
                yValues: yValues,
                xUnit: xUnit ?? self.xUnit,
                yUnit: yUnit ?? self.yUnit
            )
        } catch {
            throw .invalidResult(error)
        }
    }

    /// Signed average distance between neighbouring x values: positive for ascending
    /// storage, negative for descending.
    var meanXStep: Double {
        pointCount > 1 ? (xValues[pointCount - 1] - xValues[0]) / Double(pointCount - 1) : 0
    }

    func requirePoints(_ needed: Int) throws(ProcessingError) {
        guard pointCount >= needed else {
            throw .tooFewPoints(needed: needed, available: pointCount)
        }
    }

    func requireMonotonicX() throws(ProcessingError) {
        guard XGrid.direction(of: xValues) != nil else { throw .xNotMonotonic }
    }

    /// Checks that the x values are evenly spaced. Savitzky–Golay works in point
    /// index, so its results are only correct on an even grid.
    ///
    /// A grid passes when every step is within `relativeTolerance` of the mean step,
    /// or when every x lies within `positionTolerance` of a step (1 %) from where an
    /// even grid from the first to the last x would put it. The second test lets
    /// through x values rounded on export: an FTIR file written to three decimals has
    /// steps of 0.482 and 0.483 cm⁻¹, which differ by 0.2 %, yet no point is more than
    /// half a thousandth (0.1 % of a step) off its even position. A gap or a change of
    /// step moves later points much further, and a wobble of several percent changes
    /// a Savitzky–Golay derivative by as much, so both still fail.
    func requireUniformSpacing(relativeTolerance: Double = 1e-3, positionTolerance: Double = 0.01) throws(ProcessingError) {
        try requireMonotonicX()
        guard !isEvenlySpaced(relativeTolerance: relativeTolerance, positionTolerance: positionTolerance) else { return }
        throw .nonUniformSpacing
    }

    func isEvenlySpaced(relativeTolerance: Double = 1e-3, positionTolerance: Double = 0.01) -> Bool {
        guard pointCount > 2 else { return true }
        let step = meanXStep
        let stepsEven = (1..<pointCount).allSatisfy { i in
            abs(xValues[i] - xValues[i - 1] - step) <= relativeTolerance * abs(step)
        }
        if stepsEven { return true }
        let first = xValues[0]
        return (0..<pointCount).allSatisfy { i in
            abs(xValues[i] - (first + Double(i) * step)) <= positionTolerance * abs(step)
        }
    }

    /// Whether the x values are an even grid rounded to the decimals they are printed
    /// with: some grid a + i·h, rounded to that many decimals, reproduces every x
    /// exactly (0.0005 either side at three decimals, with no point on the edge). With
    /// more than eight decimals, every x must lie within a millionth of a step of the
    /// grid. Rounding an even grid moves each point strictly less than half a unit
    /// (a consistent tie rule only ever pushes ties one way, which a slightly shifted
    /// grid absorbs), so such a grid always passes; a grid that needs points exactly
    /// half a unit off on both sides is irregular data that happens to share the
    /// precision. The grid tried is the best one, not the line through the first and
    /// last x, which are rounded too. A grid that passes `isEvenlySpaced` but not this
    /// one is genuinely irregular.
    var isEvenUpToRounding: Bool {
        guard pointCount > 2 else { return true }
        let n = pointCount
        let decimals = Self.decimalPlaces(of: xValues)
        let allowed = decimals.map { 0.5 * pow(10, -Double($0)) } ?? 1e-6 * abs(meanXStep)
        // Half the spread of x_i − i·h is the largest distance to the best grid of
        // step h, centred at a = midpoint of that spread. It is convex in h, and a grid
        // within `allowed` of every point has a step within 2·allowed / (n − 1) of the
        // end-to-end step, so a ternary search over that interval finds the best grid.
        func spread(_ h: Double) -> (low: Double, high: Double) {
            var low = Double.infinity, high = -Double.infinity
            for i in 0..<n {
                let r = xValues[i] - Double(i) * h
                low = Swift.min(low, r)
                high = Swift.max(high, r)
            }
            return (low, high)
        }
        func halfSpread(_ h: Double) -> Double {
            let (low, high) = spread(h)
            return (high - low) / 2
        }
        let reach = 2 * allowed / Double(n - 1)
        var lower = meanXStep - reach, upper = meanXStep + reach
        for _ in 0..<100 {
            let third = (upper - lower) / 3
            if halfSpread(lower + third) <= halfSpread(upper - third) {
                upper -= third
            } else {
                lower += third
            }
        }
        let h = (lower + upper) / 2
        let (low, high) = spread(h)
        // Strictly inside, with room for floating-point noise, so a point exactly half
        // a unit off (which rounding could send either way) does not count.
        guard (high - low) / 2 <= allowed * (1 - 1e-6) else { return false }
        guard let decimals else { return true }
        let a = (low + high) / 2, factor = pow(10, Double(decimals))
        return (0..<n).allSatisfy { i in
            ((a + Double(i) * h) * factor).rounded() == (xValues[i] * factor).rounded()
        }
    }

    /// The fewest decimal places (0 to 8) that write every value exactly, or nil when
    /// they need more.
    static func decimalPlaces(of values: [Double]) -> Int? {
        for decimals in 0...8 {
            let factor = pow(10, Double(decimals))
            let exact = values.allSatisfy { value in
                let scaled = value * factor
                return abs(scaled - scaled.rounded()) <= 1e-6 + abs(scaled) * 1e-14
            }
            if exact { return decimals }
        }
        return nil
    }
}

/// Small helpers for working with x arrays that may be stored ascending or descending.
enum XGrid {
    /// +1 when strictly increasing, -1 when strictly decreasing, nil otherwise.
    /// A single point counts as increasing.
    static func direction(of x: [Double]) -> Int? {
        guard x.count > 1 else { return 1 }
        let ascending = x[1] > x[0]
        for i in 1..<x.count {
            if ascending ? !(x[i] > x[i - 1]) : !(x[i] < x[i - 1]) { return nil }
        }
        return ascending ? 1 : -1
    }
}

/// Piecewise-linear interpolation over one spectrum's points.
///
/// Stores the points in ascending x order once, so many lookups (resampling one
/// spectrum onto another's grid) cost a binary search each.
struct LinearInterpolator: Sendable {
    let x: [Double]
    let y: [Double]

    init(x: [Double], y: [Double]) throws(ProcessingError) {
        guard let direction = XGrid.direction(of: x) else { throw .xNotMonotonic }
        if direction > 0 {
            self.x = x
            self.y = y
        } else {
            self.x = x.reversed()
            self.y = y.reversed()
        }
    }

    init(_ spectrum: Spectrum) throws(ProcessingError) {
        try self.init(x: spectrum.xValues, y: spectrum.yValues)
    }

    var range: ClosedRange<Double> { x[0]...x[x.count - 1] }

    /// y at `q`, or nil when `q` lies outside the stored x range. Exact at stored points.
    func value(at q: Double) -> Double? {
        guard range.contains(q) else { return nil }
        // Index of the first stored x that is >= q.
        var low = 0
        var high = x.count - 1
        while low < high {
            let mid = (low + high) / 2
            if x[mid] < q { low = mid + 1 } else { high = mid }
        }
        return value(at: q, bracket: low)
    }

    /// ``value(at:)`` found by stepping from `hint`, the bracket the previous query
    /// ended on, instead of a binary search: the same value, for a cost of the points
    /// stepped over. Queries in ascending order (a grid, shifted) cross the stored
    /// points once in all. Start `hint` at 0.
    func value(at q: Double, hint: inout Int) -> Double? {
        guard range.contains(q) else { return nil }
        // The first stored x that is >= q, as the binary search finds it; it exists
        // since q is at most the last x.
        var low = min(max(hint, 0), x.count - 1)
        while x[low] < q { low += 1 }
        while low > 0 && x[low - 1] >= q { low -= 1 }
        hint = low
        return value(at: q, bracket: low)
    }

    private func value(at q: Double, bracket low: Int) -> Double {
        if x[low] == q || low == 0 { return y[low] }
        let x0 = x[low - 1], x1 = x[low]
        let t = (q - x0) / (x1 - x0)
        return y[low - 1] + t * (y[low] - y[low - 1])
    }

    /// Trapezoid area under the points between the ends of `bounds`, with the ends
    /// interpolated so the result does not jump as the range edge crosses a point.
    /// Measured in y·x units with x increasing, regardless of storage order.
    func area(over bounds: ClosedRange<Double>) -> Double? {
        let lower = max(bounds.lowerBound, range.lowerBound)
        let upper = min(bounds.upperBound, range.upperBound)
        guard lower < upper,
              let yLower = value(at: lower),
              let yUpper = value(at: upper) else { return nil }

        var px = [lower]
        var py = [yLower]
        for i in x.indices where x[i] > lower && x[i] < upper {
            px.append(x[i])
            py.append(y[i])
        }
        px.append(upper)
        py.append(yUpper)

        var total = 0.0
        for i in 1..<px.count {
            total += 0.5 * (py[i] + py[i - 1]) * (px[i] - px[i - 1])
        }
        return total
    }
}
