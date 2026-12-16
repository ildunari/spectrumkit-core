import Foundation

extension Spectrum {
    /// This spectrum divided by the correction curve `reference`
    /// (``SensitivityCorrectionParameters``): y'(x) = y(x) / c(x).
    ///
    /// c is `reference` with its x converted to this spectrum's unit when it has
    /// another (`XAxisConversion`), interpolated linearly onto this spectrum's x
    /// values. With `normalizesToMax` it is first divided by the curve's highest
    /// sample (inside `maxRange`, converted from `xUnit`, when set), so only the
    /// shape is corrected; a curve whose highest value is not above 0 is refused
    /// then. The curve must cover every x of this spectrum: a point
    /// outside it throws ``ProcessingError/outsideRange(x:)`` (cut the spectrum to the
    /// curve's range first), and c = 0 throws ``ProcessingError/divisionByZero(x:)``.
    public func sensitivityCorrected(
        _ parameters: SensitivityCorrectionParameters, reference: Spectrum
    ) throws(ProcessingError) -> Spectrum {
        if yUnit == .kubelkaMunk || reference.yUnit == .kubelkaMunk {
            throw .incompatibleUnits(
                "sensitivity correction divides linearly and does not apply to Kubelka–Munk spectra")
        }
        let curve = try sensitivityCurve(parameters, reference: reference)
        var y = [Double]()
        y.reserveCapacity(pointCount)
        for (x, value) in zip(xValues, yValues) {
            guard let c = curve.value(at: x) else { throw .outsideRange(x: x) }
            guard c != 0 else { throw .divisionByZero(x: x) }
            y.append(value / c)
        }
        return try derived(yValues: y)
    }

    /// The correction curve on this spectrum's x unit, scaled as the step scales it.
    func sensitivityCurve(
        _ parameters: SensitivityCorrectionParameters, reference: Spectrum
    ) throws(ProcessingError) -> LinearInterpolator {
        var curveX = reference.xValues
        if reference.xUnit != xUnit {
            guard let converted = XAxisConversion.convert(reference.xValues, from: reference.xUnit, to: xUnit) else {
                throw .incompatibleUnits("the correction curve's x unit is \(reference.xUnit.symbol), which does not convert to this spectrum's \(xUnit.symbol)")
            }
            curveX = converted
        }
        var curveY = reference.yValues
        if parameters.normalizesToMax {
            var bounds: ClosedRange<Double>?
            if let range = parameters.maxRange {
                let from = parameters.xUnit ?? xUnit
                guard let converted = XAxisConversion.convert(range, from: from, to: xUnit) else {
                    throw .incompatibleUnits("the range was set in \(from.symbol), which does not convert to this spectrum's \(xUnit.symbol)")
                }
                bounds = converted
            }
            let candidates = zip(curveX, curveY).filter { bounds?.contains($0.0) ?? true }.map(\.1)
            guard let highest = candidates.max() else { throw .emptyRange }
            guard highest != 0, highest.isFinite else { throw .divisionByZero(x: bounds?.lowerBound ?? curveX[0]) }
            // Dividing by a negative maximum would flip the curve's sign and hide
            // that it is negative (``SensitivityCurveCheck``).
            guard highest > 0 else {
                throw .invalidParameter("the correction curve's highest value is \(highest), so it cannot be scaled to it; a sensitivity curve must be positive")
            }
            curveY = curveY.map { $0 / highest }
        }
        return try LinearInterpolator(x: curveX, y: curveY)
    }

    /// The highest value of the curve `parameters` divides by, and its x in this
    /// spectrum's unit, for the inspector's readout; nil without `normalizesToMax`.
    public func sensitivityCurveMaximum(
        _ parameters: SensitivityCorrectionParameters, reference: Spectrum
    ) throws(ProcessingError) -> (x: Double, value: Double)? {
        guard parameters.normalizesToMax else { return nil }
        var unscaled = parameters
        unscaled.normalizesToMax = false
        let curve = try sensitivityCurve(unscaled, reference: reference)
        var bounds = curve.range
        if let range = parameters.maxRange {
            guard let converted = XAxisConversion.convert(range, from: parameters.xUnit ?? xUnit, to: xUnit) else { return nil }
            bounds = converted
        }
        let candidates = zip(curve.x, curve.y).filter { bounds.contains($0.0) }
        guard let top = candidates.max(by: { $0.1 < $1.1 }) else { throw .emptyRange }
        return (top.0, top.1)
    }

    /// How close the correction curve comes to zero over this spectrum's x values,
    /// for a warning before the step amplifies noise there
    /// (``ProcessingParameters/warnings(on:operands:)``).
    public func sensitivityCurveCheck(
        _ parameters: SensitivityCorrectionParameters, reference: Spectrum
    ) throws(ProcessingError) -> SensitivityCurveCheck {
        let curve = try sensitivityCurve(parameters, reference: reference)
        let largest = curve.y.map(abs).max() ?? 0
        var smallest: (x: Double, value: Double)?
        var negative: Double?
        for x in xValues {
            guard let c = curve.value(at: x) else { continue }
            if c < 0, negative == nil { negative = x }
            if smallest.map({ abs(c) < abs($0.value) }) ?? true { smallest = (x, c) }
        }
        return SensitivityCurveCheck(
            smallestX: smallest?.x, smallestValue: smallest?.value, largestMagnitude: largest,
            firstNegativeX: negative, xUnit: xUnit)
    }
}

/// Where a sensitivity correction's curve is smallest over a spectrum
/// (``Spectrum/sensitivityCurveCheck(_:reference:)``). Dividing by a curve near zero
/// multiplies that region's noise, so the step warns below
/// ``nearZeroFraction`` of the curve's largest magnitude; an exact zero stops it
/// (``ProcessingError/divisionByZero(x:)``).
public struct SensitivityCurveCheck: Sendable, Hashable {
    /// The fraction of the curve's largest magnitude below which a divisor counts as
    /// near zero: 0.1 %, where the step amplifies that region a thousandfold
    /// relative to the curve's peak.
    public static let nearZeroFraction = 1e-3

    /// The spectrum's x where the curve's magnitude is smallest, and the curve there.
    public var smallestX: Double?
    public var smallestValue: Double?
    /// The largest magnitude of the curve over all its samples.
    public var largestMagnitude: Double
    /// The first of the spectrum's x where the curve is negative, if any.
    public var firstNegativeX: Double?
    /// The unit `smallestX` and `firstNegativeX` are in: the spectrum's.
    public var xUnit: XUnit

    /// The smallest divisor as a fraction of the curve's largest magnitude.
    public var relativeMinimum: Double? {
        guard let smallestValue, largestMagnitude > 0 else { return nil }
        return abs(smallestValue) / largestMagnitude
    }

    /// One sentence for the inspector and the CLI, or nil when the curve stays well
    /// away from zero and positive.
    public var warning: String? {
        func number(_ value: Double) -> String { String(format: "%.4g", value) }
        if let x = firstNegativeX {
            return "The correction curve is negative at \(number(x)) \(xUnit.symbol), so the corrected spectrum changes sign there."
        }
        guard let x = smallestX, let fraction = relativeMinimum, fraction > 0,
              fraction < Self.nearZeroFraction else { return nil }
        return "The correction curve falls to \(number(fraction * 100))% of its highest value at \(number(x)) \(xUnit.symbol); dividing by it amplifies the spectrum about \(number(1 / fraction))× there."
    }
}

extension ProcessingParameters {
    /// Advice about running this step on `spectrum` that does not stop it: today a
    /// sensitivity correction whose curve comes near zero or goes negative over the
    /// spectrum. Empty when there is nothing to say or the step cannot be checked
    /// (its operand is missing; running it reports why).
    public func warnings(on spectrum: Spectrum, operands: [UUID: Spectrum]) -> [String] {
        switch self {
        case let .sensitivityCorrection(p):
            guard let reference = operands[p.referenceEntryID],
                  let check = try? spectrum.sensitivityCurveCheck(p, reference: reference),
                  let warning = check.warning else { return [] }
            return [warning]
        case let .referenceCorrection(p):
            guard let reference = operands[p.referenceEntryID] else { return [] }
            let dark = p.darkEntryID.flatMap { operands[$0] }
            if let warning = spectrum.kubelkaMunkReflectanceWarning(p, reference: reference, dark: dark) {
                return [warning]
            }
            return []
        case .smoothSavitzkyGolay:
            if XGrid.direction(of: spectrum.xValues) != nil, !spectrum.isEvenlySpaced() {
                return ["This spectrum's x spacing is uneven; Savitzky–Golay smoothing works in point index. Resample onto an even grid first if equal x-width smoothing is needed."]
            }
            return []
        case .smoothBaselineSelective:
            if XGrid.direction(of: spectrum.xValues) != nil, !spectrum.isEvenlySpaced() {
                return ["This spectrum's x spacing is uneven; baseline-selective smoothing works in point index. Resample onto an even grid first if equal x-width smoothing is needed."]
            }
            return []
        default:
            return []
        }
    }
}
