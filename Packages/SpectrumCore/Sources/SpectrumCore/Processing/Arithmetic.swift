import Foundation

/// Point-by-point operations between two spectra.
public enum SpectrumOperation: Sendable, Hashable, Codable {
    /// a − b
    case subtract
    /// a − factor × b, for example removing a solvent or polymer-blank spectrum.
    case scaledSubtract(factor: Double)
    /// a + b
    case add
    /// a × b
    case multiply
    /// a ÷ b; throws at the first x where b is 0.
    case divide
}

/// How several spectra become one at each point.
public enum AveragingMethod: String, Sendable, Hashable, Codable, CaseIterable {
    /// The arithmetic mean (``Spectrum/average(of:)``).
    case mean
    /// The median (``Spectrum/median(of:)``).
    case median

    /// The arithmetic operation that records this average in a step or an origin.
    public var operation: ArithmeticParameters.Operation {
        self == .mean ? .average : .median
    }
}

extension Spectrum {
    /// Combines this spectrum (a) with `other` (b) point by point.
    ///
    /// Grid: when both x arrays are identical, points pair up directly. Otherwise the
    /// result keeps a's x values that lie inside b's x range, and b is linearly
    /// interpolated onto them; a's points outside b's range are dropped.
    ///
    /// Units: x units must match. Add and both subtracts also need matching y units and
    /// keep them; on `%T`, add and subtract run in absorbance (Beer–Lambert) and convert
    /// back to `%T`, while `%R` add/subtract is refused because reflectance is not
    /// linear in concentration. Multiply and divide give `.arbitrary`.
    public func combined(with other: Spectrum, _ operation: SpectrumOperation) throws(ProcessingError) -> Spectrum {
        try combined(with: other, operation, legacyLinearTransmittance: false)
    }

    /// Legacy v1 replay for saved `ArithmeticParameters` (`parametersVersion == 1`):
    /// runs linear math directly on stored values without `%T`-in-absorbance or `%R` refusal.
    func combinedLegacyLinear(with other: Spectrum, _ operation: SpectrumOperation) throws(ProcessingError) -> Spectrum {
        try combined(with: other, operation, legacyLinearTransmittance: true)
    }

    private func combined(
        with other: Spectrum,
        _ operation: SpectrumOperation,
        legacyLinearTransmittance: Bool
    ) throws(ProcessingError) -> Spectrum {
        guard xUnit == other.xUnit else {
            throw .incompatibleUnits("x units differ: \(xUnit.rawValue) and \(other.xUnit.rawValue)")
        }
        let resultYUnit: YUnit
        switch operation {
        case .subtract, .scaledSubtract, .add:
            guard yUnit == other.yUnit else {
                throw .incompatibleUnits("y units differ: \(yUnit.rawValue) and \(other.yUnit.rawValue)")
            }
            if case let .scaledSubtract(factor) = operation, !factor.isFinite {
                throw .invalidParameter("subtraction factor must be a finite number")
            }
            if !legacyLinearTransmittance {
                if yUnit == .reflectancePercent {
                    throw .incompatibleUnits(
                        "cannot add or subtract percent reflectance (%R) spectra directly because reflectance is not linear in concentration; "
                            + "convert to absorbance (log 1/R) or Kubelka–Munk first")
                }
                if yUnit == .transmittancePercent {
                    let selfAbsorbance = try absorbancePreservingPositive()
                    let otherAbsorbance = try other.absorbancePreservingPositive()
                    return try selfAbsorbance
                        .combinedLinear(with: otherAbsorbance, operation, resultYUnit: .absorbance)
                        .converted(to: .transmittancePercent)
                }
            }
            resultYUnit = yUnit
        case .multiply, .divide:
            resultYUnit = .arbitrary
        }
        return try combinedLinear(with: other, operation, resultYUnit: resultYUnit)
    }

    /// Converts `%T` to absorbance without clamping strictly positive `%T < 1e-4` to
    /// `A = 6.0`; only non-positive samples (`t <= 0`) floor to
    /// `YAxisConversion.minimumTransmittancePercent` (`A = 6.0`).
    /// Shared by v2 `%T` arithmetic and merge scaling so deep positive bands (`A > 6`)
    /// stay exact instead of capping at `A = 6.0`.
    func absorbancePreservingPositive() throws(ProcessingError) -> Spectrum {
        let floorAbsorbance = YAxisConversion.absorbance(fromTransmittancePercent: 0)
        let values = yValues.map { percent -> Double in
            percent > 0 ? 2 - log10(percent) : floorAbsorbance
        }
        return try derived(yValues: values, yUnit: .absorbance)
    }

    private func combinedLinear(
        with other: Spectrum,
        _ operation: SpectrumOperation,
        resultYUnit: YUnit
    ) throws(ProcessingError) -> Spectrum {
        let (x, a, b) = try pairedValues(with: other)
        var y = [Double]()
        y.reserveCapacity(x.count)
        for i in x.indices {
            switch operation {
            case .subtract: y.append(a[i] - b[i])
            case let .scaledSubtract(factor): y.append(a[i] - factor * b[i])
            case .add: y.append(a[i] + b[i])
            case .multiply: y.append(a[i] * b[i])
            case .divide:
                guard b[i] != 0 else { throw .divisionByZero(x: x[i]) }
                y.append(a[i] / b[i])
            }
        }
        return try derived(xValues: x, yValues: y, yUnit: resultYUnit)
    }

    /// Point-by-point mean of `spectra` on the first spectrum's grid, limited to the x
    /// range every spectrum covers (others are interpolated as in `combined`).
    /// The result takes the first spectrum's name and units.
    public static func average(of spectra: [Spectrum]) throws(ProcessingError) -> Spectrum {
        var y = [Double]()
        let x = try forEachAlignedPoint(spectra) { row in
            // Sum in spectrum order, as before replicate statistics shared this grid.
            var sum = row[0]
            for value in row.dropFirst() { sum += value }
            y.append(sum / Double(spectra.count))
        }
        return try spectra[0].derived(xValues: x, yValues: y)
    }

    /// Point-by-point median of `spectra`, on the same grid as ``average(of:)``: the
    /// first spectrum's x values over the range every spectrum covers, the others
    /// interpolated. With an even count the median is the mean of the two middle
    /// values, as `numpy.median` takes it. One bad scan (a spike, a bubble) pulls it
    /// much less than the mean. The result takes the first spectrum's name and units.
    public static func median(of spectra: [Spectrum]) throws(ProcessingError) -> Spectrum {
        var y = [Double]()
        let x = try forEachAlignedPoint(spectra) { row in
            // The row is scratch, refilled for the next point, so sort it in place.
            row.sort()
            let middle = row.count / 2
            y.append(row.count.isMultiple(of: 2) ? (row[middle - 1] + row[middle]) / 2 : row[middle])
        }
        return try spectra[0].derived(xValues: x, yValues: y)
    }

    /// ``average(of:)`` or ``median(of:)``.
    public static func average(of spectra: [Spectrum], method: AveragingMethod) throws(ProcessingError) -> Spectrum {
        switch method {
        case .mean: try average(of: spectra)
        case .median: try median(of: spectra)
        }
    }

    /// `spectra` on the first spectrum's grid, limited to the x range every spectrum
    /// covers: calls `body` with the spectra's values in order at each x kept, and
    /// returns those x values. Shared by ``average(of:)``, ``median(of:)`` and
    /// ``ReplicateSpectrumStatistics``, so the mean of a replicate group is exactly the
    /// Average spectrum. The row is one reused buffer rather than a matrix of every
    /// point's values: `body` may reorder it, and it is refilled for the next point.
    static func forEachAlignedPoint(
        _ spectra: [Spectrum],
        _ body: (_ row: inout [Double]) -> Void
    ) throws(ProcessingError) -> [Double] {
        guard let first = spectra.first else {
            throw .invalidParameter("average needs at least one spectrum")
        }
        for other in spectra.dropFirst() {
            guard other.xUnit == first.xUnit, other.yUnit == first.yUnit else {
                throw .incompatibleUnits("all spectra in an average need the same x and y units")
            }
        }
        try first.requireMonotonicX()
        // Decide once per operand whether it shares the first grid. Comparing the x
        // arrays inside the point loop would rescan both grids at every point.
        // Operands on the same grid pair up by index and need no interpolator.
        let others = try spectra.dropFirst().map { spectrum throws(ProcessingError) -> (y: [Double], interpolator: LinearInterpolator?) in
            if spectrum.xValues == first.xValues { return (spectrum.yValues, nil) }
            return (spectrum.yValues, try LinearInterpolator(spectrum))
        }

        var x = [Double]()
        var row = [Double]()
        row.reserveCapacity(spectra.count)
        pointLoop: for (i, xi) in first.xValues.enumerated() {
            row.removeAll(keepingCapacity: true)
            row.append(first.yValues[i])
            for other in others {
                guard let interpolator = other.interpolator else {
                    row.append(other.y[i])
                    continue
                }
                guard let value = interpolator.value(at: xi) else { continue pointLoop }
                row.append(value)
            }
            x.append(xi)
            body(&row)
        }
        guard !x.isEmpty else { throw .noOverlap }
        return x
    }

    /// This spectrum's points paired with `other`'s values at the same x. Also used by
    /// the reference correction step (`ReferenceCorrection.swift`).
    func pairedValues(with other: Spectrum) throws(ProcessingError) -> (x: [Double], a: [Double], b: [Double]) {
        if xValues == other.xValues {
            return (xValues, yValues, other.yValues)
        }
        try requireMonotonicX()
        let interpolator = try LinearInterpolator(other)
        var x = [Double](), a = [Double](), b = [Double]()
        for (xi, yi) in zip(xValues, yValues) {
            guard let value = interpolator.value(at: xi) else { continue }
            x.append(xi)
            a.append(yi)
            b.append(value)
        }
        guard !x.isEmpty else { throw .noOverlap }
        return (x, a, b)
    }
}
