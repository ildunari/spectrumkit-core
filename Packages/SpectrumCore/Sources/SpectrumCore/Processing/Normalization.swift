import Foundation

public enum NormalizationMethod: Sendable, Hashable, Codable {
    /// Scales so the highest y inside `range` (whole spectrum when nil) equals `target`.
    /// On a %T spectrum every mode measures and scales in absorbance (see
    /// `Spectrum.normalized(_:)`), so "highest" is the strongest band, not the background.
    case peak(range: ClosedRange<Double>? = nil, target: Double = 1)
    /// Scales so the top of the peak the user chose near `x` equals `target`: the
    /// highest sample inside `window`, or y at `x` (interpolated) when no sample
    /// lies inside it, as for a window narrower than the point spacing or of zero
    /// width. The window is usually x ± a half-width.
    case peakNear(x: Double, window: ClosedRange<Double>, target: Double = 1)
    /// Scales so the trapezoid area inside `range` (whole spectrum when nil) equals
    /// `target`. Area is measured with x increasing, whatever the storage order, from
    /// y = 0 (`.zero`) or from the straight line joining the curve at the two ends of
    /// the range (`.linear`), as the Integrate tool measures it.
    case area(range: ClosedRange<Double>? = nil, baseline: IntegrationBaseline = .zero, target: Double = 1)
    /// Scales so y at `x` (interpolated) equals `target`.
    case value(x: Double, target: Double = 1)
}

/// What a normalization divides by: the measured peak height, area or value, and
/// where it was measured (the peak top's x, or the start of the area range).
public struct NormalizationReference: Sendable, Hashable {
    public var value: Double
    public var x: Double
}

extension Spectrum {
    /// Multiplies every y by one factor chosen by `method`. x values are unchanged.
    ///
    /// A %T spectrum is normalized in absorbance and converted back, like the
    /// baselines (`inAbsorbance`). Bands are dips in %T, so its highest point is the
    /// background, not a band; and scaling %T by a factor k only adds −log₁₀ k to
    /// every absorbance, which on the absorbance axis moves the whole curve up or
    /// down instead of setting the chosen band to the target. In absorbance the
    /// chosen band's top becomes `target` exactly and the background stays put.
    public func normalized(_ method: NormalizationMethod) throws(ProcessingError) -> Spectrum {
        try requireNormalizableUnit()
        let target = method.target
        guard target.isFinite, target > 0 else {
            throw .invalidParameter("normalization target must be a finite number above 0")
        }
        if yUnit == .transmittancePercent {
            let validMask = yValues.map { $0 > 0 }
            let absorbance = try absorbanceForProcessing()
            let reference = try absorbance.storedValueReference(method, validMask: validMask, originalTransmittance: self)
            let scaled = try absorbance.scaledToTarget(method, reference: reference, rejectNegativeBandReference: true)
            return try scaled.converted(to: .transmittancePercent)
        }
        let reference = try storedValueReference(method)
        return try scaledToTarget(method, reference: reference, rejectNegativeBandReference: true)
    }

    /// The peak height, area or value `method` scales to `target`, without scaling.
    /// The inspector shows it, and marks a found peak top on the plot. For a %T
    /// spectrum it is measured in absorbance, as `normalized(_:)` measures it,
    /// ignoring floored `<= 0%T` points when finding peaks.
    public func normalizationReference(_ method: NormalizationMethod) throws(ProcessingError) -> NormalizationReference {
        try requireNormalizableUnit()
        guard yUnit == .transmittancePercent else { return try storedValueReference(method) }
        let validMask = yValues.map { $0 > 0 }
        return try absorbanceForProcessing().storedValueReference(method, validMask: validMask, originalTransmittance: self)
    }

    /// Multiplies the stored y values by one factor, whatever their unit. PCA and PLS
    /// row pretreatment use this, because their models are built on the stored values.
    func normalizedStoredValues(_ method: NormalizationMethod) throws(ProcessingError) -> Spectrum {
        let reference = try storedValueReference(method)
        return try scaledToTarget(method, reference: reference, rejectNegativeBandReference: false)
    }

    private func requireNormalizableUnit() throws(ProcessingError) {
        guard yUnit != .reflectancePercent else {
            throw .incompatibleUnits(
                "cannot normalize percent reflectance (%R) directly because %R bands are dips and reflectance is not linear in concentration; "
                    + "convert to absorbance (log 1/R) or Kubelka–Munk first")
        }
    }

    private func scaledToTarget(
        _ method: NormalizationMethod,
        reference: NormalizationReference,
        rejectNegativeBandReference: Bool
    ) throws(ProcessingError) -> Spectrum {
        guard reference.value != 0 else { throw .divisionByZero(x: reference.x) }
        if rejectNegativeBandReference {
            switch method {
            case .peak, .peakNear, .area:
                guard reference.value > 0 else {
                    throw .invalidParameter("normalization reference must be positive (got \(reference.value))")
                }
            case .value:
                break
            }
        }
        let target = method.target
        guard target.isFinite else { throw .invalidParameter("target must be a finite number") }
        let factor = target / reference.value
        return try derived(yValues: yValues.map { $0 * factor })
    }

    /// The reference measured on the stored y values.
    private func storedValueReference(
        _ method: NormalizationMethod,
        validMask: [Bool]? = nil,
        originalTransmittance: Spectrum? = nil
    ) throws(ProcessingError) -> NormalizationReference {
        switch method {
        case let .peak(range, _):
            let inRange = xValues.indices.filter { range?.contains(xValues[$0]) ?? true }
            guard !inRange.isEmpty else { throw .emptyRange }
            let candidates = validMask.map { mask in inRange.filter { mask[$0] } } ?? inRange
            guard let highest = candidates.max(by: { yValues[$0] < yValues[$1] }) else {
                throw .nonPositiveTransmittance(x: xValues[inRange[0]])
            }
            return NormalizationReference(value: yValues[highest], x: xValues[highest])
        case let .peakNear(x, window, _):
            guard x.isFinite, window.lowerBound.isFinite, window.upperBound.isFinite else {
                throw .invalidParameter("the peak position and window must be finite numbers")
            }
            let inWindow = xValues.indices.filter { window.contains(xValues[$0]) }
            if !inWindow.isEmpty {
                let candidates = validMask.map { mask in inWindow.filter { mask[$0] } } ?? inWindow
                guard let highest = candidates.max(by: { yValues[$0] < yValues[$1] }) else {
                    throw .nonPositiveTransmittance(x: xValues[inWindow[0]])
                }
                return NormalizationReference(value: yValues[highest], x: xValues[highest])
            }
            if let originalTransmittance {
                guard let origT = try LinearInterpolator(originalTransmittance).value(at: x) else {
                    throw .outsideRange(x: x)
                }
                guard origT > 0 else { throw .nonPositiveTransmittance(x: x) }
            }
            guard let y = try LinearInterpolator(self).value(at: x) else { throw .outsideRange(x: x) }
            return NormalizationReference(value: y, x: x)
        case let .area(range, baseline, _):
            let interpolator = try LinearInterpolator(self)
            let bounds = range ?? interpolator.range
            guard let area = interpolator.area(over: bounds) else { throw .emptyRange }
            switch baseline {
            case .zero:
                return NormalizationReference(value: area, x: bounds.lowerBound)
            case .linear:
                // The line between the curve's values at the two ends of the part of
                // the range the spectrum covers; its own area is a trapezoid.
                let low = Swift.max(bounds.lowerBound, interpolator.range.lowerBound)
                let high = Swift.min(bounds.upperBound, interpolator.range.upperBound)
                guard low < high, let yLow = interpolator.value(at: low), let yHigh = interpolator.value(at: high) else {
                    throw .emptyRange
                }
                return NormalizationReference(value: area - (yLow + yHigh) / 2 * (high - low), x: low)
            }
        case let .value(x, _):
            guard let y = try LinearInterpolator(self).value(at: x) else { throw .outsideRange(x: x) }
            return NormalizationReference(value: y, x: x)
        }
    }
}

extension NormalizationMethod {
    /// The value the measured peak, area or point is scaled to.
    public var target: Double {
        switch self {
        case let .peak(_, target), let .peakNear(_, _, target), let .area(_, _, target), let .value(_, target): target
        }
    }
}
