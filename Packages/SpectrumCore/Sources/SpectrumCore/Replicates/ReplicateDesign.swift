import Foundation

/// Summarizes one endpoint over a declared sample design without counting
/// technical scans, or specimens of one batch, as independent observations.
///
/// Values are aggregated level by level: technical scans to a specimen mean, and,
/// when the batch is the independent unit, specimen means to a batch mean (each
/// specimen weighted once). Each level keeps its own spread. A condition's mean,
/// SD and Student-t interval are taken over the unit means only, so their n is the
/// number of independent units: a duplicated scan, or another specimen from the
/// same batch, changes a unit's mean but never n.
///
/// This is the simple aggregate-then-summarize design, not a mixed model: the
/// interval treats unit means as independent draws with equal variance, which holds
/// when every unit has a similar number of scans (and specimens). With very uneven
/// units the interval is approximate. Robust (median) summaries are a different
/// estimand and are not mixed into these t intervals.
public enum ReplicateDesign {
    /// The unit-outlier screen, stated in every report.
    public static let outlierRule = "Unit means with |0.6745 · (x − median) / MAD| > 3.5 within a condition (robust z, Iglewicz and Hoaglin) are listed for review. They stay in every statistic; the screen needs at least three units and a nonzero MAD."

    static let outlierThreshold = 3.5

    /// Analyzes `observations` (one per sheet row, in row order) over `sheet`.
    /// With `applyExclusions` the rows the sheet excludes are left out. `compare`
    /// names two conditions to estimate `second − first` for: paired by pair ID
    /// when either condition declares one, else Welch's t.
    public static func analyze(
        _ sheet: SampleSheet,
        observations: [DesignObservation],
        applyExclusions: Bool,
        compare: (first: String, second: String)? = nil,
        confidenceLevel: Double = 0.95
    ) throws(ReplicateDesignError) -> DesignAnalysis {
        guard observations.count == sheet.rows.count else {
            throw .observationCount(expected: sheet.rows.count, found: observations.count)
        }
        if let compare {
            for name in [compare.first, compare.second] where !sheet.conditions.contains(name) {
                throw .unknownCondition(name, available: sheet.conditions)
            }
            if compare.first == compare.second { throw .sameCondition(compare.first) }
        }
        var exceptions: [DesignException] = []
        let conditions = sheet.conditions.map { condition in
            summarize(condition, sheet: sheet, observations: observations, applyExclusions: applyExclusions,
                      confidenceLevel: confidenceLevel, exceptions: &exceptions)
        }
        var comparison: DesignComparison?
        if let compare,
           let first = conditions.first(where: { $0.condition == compare.first }),
           let second = conditions.first(where: { $0.condition == compare.second }) {
            let paired = sheet.rows.contains { [compare.first, compare.second].contains($0.condition) && $0.pairID != nil }
            comparison = paired
                ? pairedComparison(first, second, level: confidenceLevel, exceptions: &exceptions)
                : welchComparison(first, second, level: confidenceLevel)
        }
        return DesignAnalysis(conditions: conditions, comparison: comparison, exceptions: exceptions)
    }

    /// The report for every endpoint, each with and without the sheet's exclusions.
    public static func report(
        _ sheet: SampleSheet,
        endpoints: [(name: String, band: QuantBand, observations: [DesignObservation])],
        compare: (first: String, second: String)? = nil,
        confidenceLevel: Double = 0.95
    ) throws(ReplicateDesignError) -> ReplicateDesignReport {
        var reports: [DesignEndpointReport] = []
        for endpoint in endpoints {
            let all = try analyze(sheet, observations: endpoint.observations, applyExclusions: false, compare: compare, confidenceLevel: confidenceLevel)
            let kept = sheet.rows.contains(where: \.isExcluded)
                ? try analyze(sheet, observations: endpoint.observations, applyExclusions: true, compare: compare, confidenceLevel: confidenceLevel)
                : all
            reports.append(DesignEndpointReport(name: endpoint.name, band: endpoint.band, allData: all, afterExclusions: kept))
        }
        let exclusions = sheet.rows.filter(\.isExcluded).map {
            DesignExclusion(line: $0.line, spectrum: $0.spectrum, specimen: $0.specimen, batch: $0.batch,
                            condition: $0.condition, reason: $0.exclusionReason ?? "")
        }
        return ReplicateDesignReport(unitLevel: sheet.unitLevel, confidenceLevel: confidenceLevel, endpoints: reports, exclusions: exclusions)
    }

    static func summarize(
        _ condition: String,
        sheet: SampleSheet,
        observations: [DesignObservation],
        applyExclusions: Bool,
        confidenceLevel: Double,
        exceptions: inout [DesignException]
    ) -> DesignConditionSummary {
        var counts = DesignCounts()
        // Units, then specimens, in sheet order; each specimen's values in row order.
        var unitOrder: [DesignUnitID] = []
        var specimensOfUnit: [DesignUnitID: [String]] = [:]
        var values: [String: [(spectrum: String, value: Double)]] = [:]
        var batchOfSpecimen: [String: String] = [:]
        var pairOfUnit: [DesignUnitID: String] = [:]
        for (index, row) in sheet.rows.enumerated() where row.condition == condition {
            counts.listedSpectra += 1
            if applyExclusions, row.isExcluded { counts.excludedSpectra += 1; continue }
            let unit = row.unit(at: sheet.unitLevel)
            if specimensOfUnit[unit] == nil { unitOrder.append(unit) }
            if !(specimensOfUnit[unit]?.contains(row.specimen) ?? false) { specimensOfUnit[unit, default: []].append(row.specimen) }
            batchOfSpecimen[row.specimen] = row.batch
            if let pair = row.pairID { pairOfUnit[unit] = pair }
            func note(_ kind: DesignExceptionKind, _ detail: String) {
                exceptions.append(DesignException(kind: kind, condition: condition, unit: unit.description,
                                                  specimen: row.specimen, spectrum: row.spectrum, detail: detail))
            }
            switch observations[index] {
            case let .value(value) where value.isFinite:
                values[row.specimen, default: []].append((row.spectrum, value))
                counts.measuredSpectra += 1
            case .value:
                counts.failedMeasurements += 1
                note(.failedMeasurement, "The measured value is not a finite number.")
            case .missingSpectrum:
                counts.missingSpectra += 1
                note(.missingSpectrum, "No input spectrum matches line \(row.line).")
            case let .failed(reason):
                counts.failedMeasurements += 1
                note(.failedMeasurement, reason)
            }
        }

        var units: [DesignUnitSummary] = []
        for unit in unitOrder {
            var specimens: [DesignSpecimenSummary] = []
            for specimen in specimensOfUnit[unit] ?? [] {
                let scans = values[specimen] ?? []
                guard let statistics = SummaryStatistics(scans.map(\.value), confidenceLevel: confidenceLevel) else { continue }
                if scans.count == 1 {
                    exceptions.append(DesignException(kind: .singleTechnicalObservation, condition: condition, unit: unit.description,
                        specimen: specimen, spectrum: scans[0].spectrum, detail: "One technical scan: the specimen has no within-specimen spread."))
                }
                specimens.append(DesignSpecimenSummary(specimen: specimen, batch: batchOfSpecimen[specimen] ?? unit.batch,
                                                       spectra: scans.map(\.spectrum), statistics: statistics))
            }
            let within: SummaryStatistics?
            switch unit.level {
            case .specimen: within = specimens.first?.statistics
            case .batch: within = SummaryStatistics(specimens.map(\.statistics.mean), confidenceLevel: confidenceLevel)
            }
            guard let within else {
                exceptions.append(DesignException(kind: .noMeasuredValues, condition: condition, unit: unit.description, specimen: nil, spectrum: nil,
                    detail: "No spectrum of this unit gave a value, so it is not in the statistics."))
                continue
            }
            if unit.level == .batch, specimens.count == 1 {
                exceptions.append(DesignException(kind: .singleSpecimen, condition: condition, unit: unit.description, specimen: specimens[0].specimen,
                    spectrum: nil, detail: "One specimen with values: the batch has no within-batch spread."))
            }
            counts.specimens += specimens.count
            units.append(DesignUnitSummary(unit: unit, pairID: pairOfUnit[unit], mean: within.mean, withinUnit: within, specimens: specimens))
        }
        counts.batches = Set(units.flatMap { $0.specimens.map(\.batch) }).count
        counts.independentUnits = units.count
        if units.count == 1 {
            exceptions.append(DesignException(kind: .singleUnit, condition: condition, unit: units[0].unit.description, specimen: nil, spectrum: nil,
                detail: "One independent unit: the condition has no SD or confidence interval, however many scans it has."))
        }
        let screen = screenOutliers(units, condition: condition, exceptions: &exceptions)
        return DesignConditionSummary(
            condition: condition, counts: counts,
            statistics: SummaryStatistics(units.map(\.mean), confidenceLevel: confidenceLevel),
            outlierScreen: screen, units: units
        )
    }

    /// Lists unit means whose robust z exceeds ``outlierThreshold`` for review.
    static func screenOutliers(_ units: [DesignUnitSummary], condition: String, exceptions: inout [DesignException]) -> DesignOutlierScreen {
        guard units.count >= 3 else { return .notAssessedTooFewUnits }
        let means = units.map(\.mean)
        let center = median(means)
        let mad = median(means.map { abs($0 - center) })
        guard mad > 0 else { return .notAssessedNoSpread }
        for unit in units {
            let z = 0.6745 * (unit.mean - center) / mad
            guard abs(z) > outlierThreshold else { continue }
            exceptions.append(DesignException(kind: .reviewOutlier, condition: condition, unit: unit.unit.description, specimen: nil, spectrum: nil,
                detail: "Robust z = \(String(format: "%.2f", z)) (|z| > 3.5). Check this unit; it is not excluded."))
        }
        return .assessed
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
