import Foundation

extension Spectrum {
    /// Keeps only the points whose x lies inside `range` (ends included), in their
    /// original order. No interpolation: the result's ends are existing points.
    public func cut(to range: ClosedRange<Double>) throws(ProcessingError) -> Spectrum {
        let kept = zip(xValues, yValues).filter { range.contains($0.0) }
        guard !kept.isEmpty else { throw .emptyRange }
        return try derived(xValues: kept.map(\.0), yValues: kept.map(\.1))
    }

    /// Applies a stored scale-and-shift step: `x' = p + (x − p) × xScale + xShift`
    /// with p the pivot in this spectrum's x unit, and `y' = y × yScale + yShift`.
    public func scaledAndShifted(_ parameters: ScaleShiftParameters) throws(ProcessingError) -> Spectrum {
        guard parameters.stretchesX else {
            return try scaledAndShifted(xOffset: parameters.xShift, yScale: parameters.yScale, yOffset: parameters.yShift)
        }
        guard parameters.xScale > 0, parameters.xScale.isFinite else {
            throw .invalidParameter("the x stretch must be a number above 0")
        }
        let pivot = try parameters.pivot(in: xUnit)
        guard pivot.isFinite else { throw .invalidParameter("the stretch pivot must be a finite number") }
        return try scaledAndShifted(
            xScale: parameters.xScale, xOffset: pivot * (1 - parameters.xScale) + parameters.xShift,
            yScale: parameters.yScale, yOffset: parameters.yShift)
    }

    /// Linear changes to the axes: `x' = x × xScale + xOffset`, `y' = y × yScale + yOffset`.
    public func scaledAndShifted(
        xScale: Double = 1,
        xOffset: Double = 0,
        yScale: Double = 1,
        yOffset: Double = 0
    ) throws(ProcessingError) -> Spectrum {
        guard xScale != 0 else {
            throw .invalidParameter("x scale cannot be 0; every point would land on the same x")
        }
        guard [xScale, xOffset, yScale, yOffset].allSatisfy(\.isFinite) else {
            throw .invalidParameter("scale and offset must be finite numbers")
        }
        return try derived(
            xValues: xValues.map { $0 * xScale + xOffset },
            yValues: yValues.map { $0 * yScale + yOffset }
        )
    }

    /// Removes the points whose x lies inside `range` (ends included), keeping the rest
    /// in their original order.
    public func removing(_ range: ClosedRange<Double>) throws(ProcessingError) -> Spectrum {
        let kept = zip(xValues, yValues).filter { !range.contains($0.0) }
        guard !kept.isEmpty else { throw .emptyRange }
        return try derived(xValues: kept.map(\.0), yValues: kept.map(\.1))
    }

    /// Converts between absorbance and percent transmittance with
    /// `A = 2 − log10(%T)` and `%T = 10^(2 − A)`.
    ///
    /// Converting to the unit the spectrum already has returns an unchanged copy.
    /// Only `.absorbance` and `.transmittancePercent` take part; `.arbitrary` throws.
    /// %T at or below zero throws, since its logarithm does not exist; real spectra can
    /// dip slightly below zero from noise, so the caller decides whether to clip first.
    public func converted(to unit: YUnit) throws(ProcessingError) -> Spectrum {
        if unit == yUnit { return try derived(yValues: yValues) }
        switch (yUnit, unit) {
        case (.transmittancePercent, .absorbance):
            var values = [Double]()
            values.reserveCapacity(pointCount)
            for (x, t) in zip(xValues, yValues) {
                guard t > 0 else { throw .nonPositiveTransmittance(x: x) }
                values.append(2 - log10(t))
            }
            return try derived(yValues: values, yUnit: .absorbance)
        case (.absorbance, .transmittancePercent):
            // Guard against IEEE-754 underflow to 0.0 %T at extreme scaled absorbance
            // so %T remains strictly positive and invertible back to absorbance.
            let values = yValues.map { absorbance -> Double in
                let transmittance = pow(10, 2 - absorbance)
                guard transmittance.isFinite else { return transmittance }
                return max(transmittance, Double.leastNormalMagnitude)
            }
            return try derived(yValues: values, yUnit: .transmittancePercent)
        default:
            throw .incompatibleUnits("can only convert between absorbance and %T, not \(yUnit.rawValue) to \(unit.rawValue)")
        }
    }
}
