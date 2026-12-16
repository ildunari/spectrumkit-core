import Foundation

// Merging spectra that cover different x ranges into one (MergeParameters): a UV
// and a visible detector range, or several Raman windows.

extension Spectrum {
    /// Joins `other` onto this spectrum. Points where only one spectrum has data come
    /// from that spectrum unchanged; where both do, `overlap` decides (``MergeOverlap``).
    /// The result keeps this spectrum's name, units and x direction. The two ranges
    /// must overlap or at least touch: a `Spectrum` has no way to mark a gap as
    /// missing, so joining disjoint ranges would let plots, readouts, resampling and
    /// integration draw a straight line across x values that were never measured.
    ///
    /// Units: `other` is converted to this spectrum's x unit (`convertingX(to:)`) and,
    /// between absorbance and %T, to its y unit (`converted(to:)`). Any other y unit
    /// mismatch is refused.
    ///
    /// - Parameter scalesToMatch: multiply `other` first by
    ///   ``overlapScaleFactor(matching:)``, so a detector with a different gain lines up.
    /// - Throws: ``ProcessingError/incompatibleUnits(_:)``, ``ProcessingError/xNotMonotonic``,
    ///   ``ProcessingError/noOverlap`` when scaling needs an overlap that is not there,
    ///   and ``ProcessingError/invalidParameter(_:)`` when the ranges neither overlap
    ///   nor touch, or for a crossfade when one range lies inside the other, so there
    ///   is no side to fade from.
    public func merged(with other: Spectrum, overlap: MergeOverlap, scalesToMatch: Bool = false) throws(ProcessingError) -> Spectrum {
        try merged(with: other, overlap: overlap, scalesToMatch: scalesToMatch, legacyV1: false)
    }

    /// Legacy v1 replay for saved `MergeParameters` (`parametersVersion == 1`):
    /// blends `.average`/`.crossfade` on the first spectrum's points only and scales
    /// stored y values linearly without `%T`-in-absorbance or the positive-factor guard.
    func mergedLegacyV1(with other: Spectrum, overlap: MergeOverlap, scalesToMatch: Bool = false) throws(ProcessingError) -> Spectrum {
        try merged(with: other, overlap: overlap, scalesToMatch: scalesToMatch, legacyV1: true)
    }

    private func merged(
        with other: Spectrum,
        overlap: MergeOverlap,
        scalesToMatch: Bool,
        legacyV1: Bool
    ) throws(ProcessingError) -> Spectrum {
        try requireMonotonicX()
        var second = try other.inUnits(of: self)
        try second.requireMonotonicX()
        if scalesToMatch {
            if legacyV1 {
                let factor = try overlapScaleFactorStored(matching: second, requirePositive: false)
                second = try second.derived(yValues: second.yValues.map { $0 * factor })
            } else if yUnit == .transmittancePercent {
                let firstAbs = try absorbancePreservingPositive()
                let secondAbs = try second.absorbancePreservingPositive()
                let factor = try firstAbs.overlapScaleFactorStored(matching: secondAbs, requirePositive: true)
                second = try secondAbs.derived(yValues: secondAbs.yValues.map { $0 * factor }).converted(to: .transmittancePercent)
            } else {
                let factor = try overlapScaleFactorStored(matching: second, requirePositive: true)
                second = try second.derived(yValues: second.yValues.map { $0 * factor })
            }
        }

        let first = xRange, secondRange = second.xRange
        let low = Swift.max(first.lowerBound, secondRange.lowerBound)
        let high = Swift.min(first.upperBound, secondRange.upperBound)
        guard low <= high else {
            throw .invalidParameter(
                "the ranges \(Self.describe(first)) and \(Self.describe(secondRange)) \(xUnit.symbol) neither overlap nor touch, "
                    + "so nothing was measured between \(Self.describe(high)) and \(Self.describe(low)); merging would invent data across that gap")
        }
        let ownPoints = Array(zip(xValues, yValues))
        let otherPoints = Array(zip(second.xValues, second.yValues))
        let ownOutside = ownPoints.filter { !secondRange.contains($0.0) }
        let otherOutside = otherPoints.filter { !first.contains($0.0) }

        var points: [(Double, Double)]
        switch overlap {
        case .keepFirst:
            points = ownPoints + otherOutside
        case .keepSecond:
            points = ownOutside + otherPoints
        case .average, .crossfade:
            let weight: (Double) -> Double
            if overlap == .average {
                weight = { _ in 0.5 }
            } else {
                weight = try crossfadeWeight(first: first, second: secondRange)
            }
            if legacyV1 {
                let interpolator = try LinearInterpolator(second)
                let blended = ownPoints.compactMap { x, y -> (Double, Double)? in
                    guard x >= low, x <= high, let other = interpolator.value(at: x) else { return nil }
                    let w = weight(x)
                    return (x, (1 - w) * y + w * other)
                }
                points = ownOutside + blended + otherOutside
            } else {
                // Blend over the union of both spectra's x coordinates in the overlap
                // so points from `second` inside `first.xRange` are preserved when grids differ.
                let firstInterpolator = try LinearInterpolator(self)
                let secondInterpolator = try LinearInterpolator(second)
                let fa = firstInterpolator.x, fb = secondInterpolator.x
                var i = fa.firstIndex(where: { $0 >= low }) ?? fa.endIndex
                var j = fb.firstIndex(where: { $0 >= low }) ?? fb.endIndex
                var blended: [(Double, Double)] = []
                while (i < fa.count && fa[i] <= high) || (j < fb.count && fb[j] <= high) {
                    let hasA = i < fa.count && fa[i] <= high
                    let hasB = j < fb.count && fb[j] <= high
                    let x: Double
                    let yA: Double?
                    let yB: Double?
                    if hasA && hasB && fa[i] == fb[j] {
                        x = fa[i]
                        yA = firstInterpolator.y[i]
                        yB = secondInterpolator.y[j]
                        i += 1
                        j += 1
                    } else if hasA && (!hasB || fa[i] < fb[j]) {
                        x = fa[i]
                        yA = firstInterpolator.y[i]
                        yB = secondInterpolator.value(at: x)
                        i += 1
                    } else {
                        x = fb[j]
                        yA = firstInterpolator.value(at: x)
                        yB = secondInterpolator.y[j]
                        j += 1
                    }
                    if let yA, let yB {
                        let w = weight(x)
                        blended.append((x, (1 - w) * yA + w * yB))
                    }
                }
                points = ownOutside + blended + otherOutside
            }
        }
        let ascending = (XGrid.direction(of: xValues) ?? 1) > 0
        points.sort { ascending ? $0.0 < $1.0 : $0.0 > $1.0 }
        return try derived(xValues: points.map(\.0), yValues: points.map(\.1))
    }

    /// The factor k that best matches `other` to this spectrum over the x range both
    /// cover, in the least-squares sense: it minimises Σ (aᵢ − k·b(xᵢ))² over this
    /// spectrum's points xᵢ in the overlap, with b interpolated linearly, so
    /// k = Σ aᵢ·b(xᵢ) / Σ b(xᵢ)² (a regression through the origin; Draper & Smith,
    /// *Applied Regression Analysis*, 3rd ed., §3.12). `other` must already be in
    /// this spectrum's units. On `%T`, both spectra are compared in absorbance.
    /// - Throws: ``ProcessingError/noOverlap`` when no point of this spectrum lies in
    ///   `other`'s range, ``ProcessingError/invalidParameter(_:)`` when `other` is zero
    ///   there or the fitted factor is not strictly positive.
    public func overlapScaleFactor(matching other: Spectrum) throws(ProcessingError) -> Double {
        if yUnit == .transmittancePercent && other.yUnit == .transmittancePercent {
            return try absorbancePreservingPositive().overlapScaleFactorStored(
                matching: try other.absorbancePreservingPositive(), requirePositive: true)
        }
        return try overlapScaleFactorStored(matching: other, requirePositive: true)
    }

    private func overlapScaleFactorStored(matching other: Spectrum, requirePositive: Bool) throws(ProcessingError) -> Double {
        let interpolator = try LinearInterpolator(other)
        var products = 0.0, squares = 0.0, count = 0
        for (x, a) in zip(xValues, yValues) {
            guard let b = interpolator.value(at: x) else { continue }
            products += a * b
            squares += b * b
            count += 1
        }
        guard count > 0 else { throw .noOverlap }
        guard squares > 0 else { throw .invalidParameter("the second spectrum is zero where the two overlap, so no scale matches it") }
        let factor = products / squares
        guard factor.isFinite else { throw .invalidParameter("the scale factor that matches the overlap is not a finite number") }
        if requirePositive {
            guard factor > 0 else {
                throw .invalidParameter("the scale factor that matches the overlap must be positive (got \(factor))")
            }
        }
        return factor
    }

    /// `other`'s weight at x for a crossfade: 0 at the overlap's edge on this
    /// spectrum's side, 1 at the edge on `other`'s side.
    private func crossfadeWeight(first: ClosedRange<Double>, second: ClosedRange<Double>) throws(ProcessingError) -> (Double) -> Double {
        let low = Swift.max(first.lowerBound, second.lowerBound)
        let high = Swift.min(first.upperBound, second.upperBound)
        guard high > low else { return { _ in 0.5 } }
        // This spectrum reaches lower than the other and not higher: it fades out upward.
        if first.lowerBound < second.lowerBound, first.upperBound <= second.upperBound {
            return { x in (x - low) / (high - low) }
        }
        if first.upperBound > second.upperBound, first.lowerBound >= second.lowerBound {
            return { x in (high - x) / (high - low) }
        }
        throw .invalidParameter("a crossfade needs spectra that overlap at one end; one range lies inside the other, so average or keep one instead")
    }

    private static func describe(_ range: ClosedRange<Double>) -> String {
        "\(describe(range.lowerBound))–\(describe(range.upperBound))"
    }

    private static func describe(_ x: Double) -> String {
        String(format: "%g", x)
    }

    /// This spectrum in `reference`'s x and y units, for joining onto it.
    private func inUnits(of reference: Spectrum) throws(ProcessingError) -> Spectrum {
        guard let converted = convertingX(to: reference.xUnit) else {
            throw .incompatibleUnits("\(name)'s x values do not convert from \(xUnit.rawValue) to \(reference.xUnit.rawValue)")
        }
        guard converted.yUnit != reference.yUnit else { return converted }
        let convertible: Set<YUnit> = [.absorbance, .transmittancePercent]
        guard convertible.contains(converted.yUnit), convertible.contains(reference.yUnit) else {
            throw .incompatibleUnits("y units differ: \(reference.yUnit.rawValue) and \(yUnit.rawValue)")
        }
        return try converted.converted(to: reference.yUnit)
    }
}
