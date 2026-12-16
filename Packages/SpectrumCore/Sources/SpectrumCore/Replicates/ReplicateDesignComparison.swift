import Foundation

extension ReplicateDesign {
    /// Welch's t for `second − first` on the two conditions' unit means: no equal
    /// variance assumed, Welch–Satterthwaite degrees of freedom.
    static func welchComparison(_ first: DesignConditionSummary, _ second: DesignConditionSummary, level: Double) -> DesignComparison {
        var result = DesignComparison(
            first: first.condition, second: second.condition, method: .welch, status: .insufficientData, detail: nil,
            firstCount: first.units.count, secondCount: second.units.count, difference: nil, standardError: nil,
            degreesOfFreedom: nil, confidenceLevel: level, confidenceInterval: nil, tStatistic: nil, pValue: nil
        )
        guard let a = first.statistics, let b = second.statistics else {
            result.detail = "A condition has no unit with a value."
            return result
        }
        result.difference = b.mean - a.mean
        guard let sa = a.standardDeviation, let sb = b.standardDeviation else {
            result.detail = "Welch's t needs at least two independent units in each condition."
            return result
        }
        // Rescale before squaring so very small (~1e-85) or very large standard
        // deviations do not underflow/overflow va² + vb² into 0/0 = NaN.
        let scale = max(sa, sb)
        guard scale.isFinite, scale > 0 else {
            result.detail = "Neither condition's unit means vary, so the difference has no standard error."
            return result
        }
        let ra = sa / scale
        let rb = sb / scale
        let wa = ra * ra / Double(a.count)
        let wb = rb * rb / Double(b.count)
        let sumW = wa + wb
        let se = scale * sumW.squareRoot()
        guard se.isFinite, se > 0 else {
            result.detail = "Neither condition's unit means vary, so the difference has no standard error."
            return result
        }
        let df = (sumW * sumW) / (wa * wa / Double(a.count - 1) + wb * wb / Double(b.count - 1))
        return estimated(result, difference: b.mean - a.mean, se: se, df: df, level: level)
    }

    /// One-sample t on `second − first` for units sharing a pair ID. Units without
    /// a partner are listed as exceptions and left out of the differences.
    static func pairedComparison(
        _ first: DesignConditionSummary, _ second: DesignConditionSummary, level: Double, exceptions: inout [DesignException]
    ) -> DesignComparison {
        let partners = Dictionary(second.units.compactMap { unit in unit.pairID.map { ($0, unit) } }, uniquingKeysWith: { a, _ in a })
        var differences: [Double] = []
        var used = Set<String>()
        for unit in first.units {
            guard let pair = unit.pairID, let partner = partners[pair] else { continue }
            differences.append(partner.mean - unit.mean)
            used.insert(pair)
        }
        for (condition, units) in [(first.condition, first.units), (second.condition, second.units)] {
            for unit in units where unit.pairID.map({ !used.contains($0) }) ?? true {
                exceptions.append(DesignException(kind: .unpairedUnit, condition: condition, unit: unit.unit.description, specimen: nil, spectrum: nil,
                    detail: unit.pairID.map { "Pair \($0) has no unit with a value in the other condition; left out of the paired differences." }
                        ?? "No pair ID; left out of the paired differences."))
            }
        }
        var result = DesignComparison(
            first: first.condition, second: second.condition, method: .paired, status: .insufficientData, detail: nil,
            firstCount: differences.count, secondCount: differences.count, difference: nil, standardError: nil,
            degreesOfFreedom: nil, confidenceLevel: level, confidenceInterval: nil, tStatistic: nil, pValue: nil
        )
        guard let stats = SummaryStatistics(differences, confidenceLevel: level) else {
            result.detail = "No pair has a unit with a value in both conditions."
            return result
        }
        result.difference = stats.mean
        guard let se = stats.standardError else {
            result.detail = "A paired t needs at least two complete pairs."
            return result
        }
        guard se > 0 else {
            result.detail = "Every pair differs by the same amount, so the difference has no standard error."
            return result
        }
        return estimated(result, difference: stats.mean, se: se, df: Double(differences.count - 1), level: level)
    }

    private static func estimated(_ base: DesignComparison, difference: Double, se: Double, df: Double, level: Double) -> DesignComparison {
        var result = base
        guard difference.isFinite, se.isFinite, se > 0, df.isFinite, df > 0 else {
            result.detail = "The comparison could not be estimated from these values."
            return result
        }
        let t = difference / se
        result.status = .estimated
        result.difference = difference
        result.standardError = se
        result.degreesOfFreedom = df
        if StudentT.isValidConfidenceLevel(level) {
            let half = StudentT.critical(level: level, degreesOfFreedom: df) * se
            let low = difference - half, high = difference + half
            if half.isFinite, half >= 0, low.isFinite, high.isFinite, low <= high {
                result.confidenceInterval = low...high
            }
        }
        result.tStatistic = t
        result.pValue = 2 * StudentT.cdf(-abs(t), degreesOfFreedom: df)
        return result
    }
}
