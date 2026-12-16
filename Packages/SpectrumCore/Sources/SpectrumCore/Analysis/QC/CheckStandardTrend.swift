import Foundation

/// Judges later check-standard runs against a frozen ``CheckStandardBaseline``.
///
/// For each metric of each run:
/// - z = (x − μ₀) / σ₀, with μ₀ and σ₀ the baseline mean and sample SD. Outside
///   when |z| > `zLimit` (3 by default).
/// - Optionally an EWMA, zₜ = λxₜ + (1 − λ)zₜ₋₁ with z₀ = μ₀, and the
///   time-varying limits μ₀ ± L·σ₀·√(λ/(2 − λ)·[1 − (1 − λ)²ᵗ]) (NIST/SEMATECH
///   e-Handbook of Statistical Methods, §6.3.2.4, "EWMA Control Charts"). t counts
///   the runs where the metric was measured, so a missing value skips a step. The
///   EWMA needs a known run order, so it is not assessed when any run is undated,
///   unless the caller assumes the given order.
///
/// Both limits assume independent, roughly normal runs from a stable process, with
/// μ₀ and σ₀ known; they come from a few reference runs, so the actual false-alarm
/// rate is higher than the nominal one and is not measured here. The baseline is
/// read, never updated: a drifted instrument does not move its own limits.
public enum CheckStandardTrend {
    public static func evaluate(
        _ runs: [CheckStandardRun],
        against baseline: CheckStandardBaseline,
        options: CheckStandardTrendOptions = CheckStandardTrendOptions()
    ) throws(CheckStandardError) -> CheckStandardTrendReport {
        guard options.zLimit.isFinite, options.zLimit > 0 else { throw .invalidLimit(options.zLimit) }
        guard options.ewmaLimit.isFinite, options.ewmaLimit > 0 else { throw .invalidLimit(options.ewmaLimit) }
        if let lambda = options.ewmaLambda, !(lambda > 0 && lambda <= 1) { throw .invalidLambda(lambda) }

        let dated = runs.allSatisfy { $0.acquired != nil }
        // Two runs with one time (a date-only stamp, say) have no known order between them.
        let times = runs.compactMap(\.acquired).sorted()
        let tied = dated && zip(times, times.dropFirst()).contains { $0 == $1 }
        let order: CheckStandardRunOrder = dated && !tied ? .acquisition : (options.assumeInputOrder ? .assumedInputOrder : .unknown)
        let ordered = order == .acquisition
            ? runs.enumerated().sorted { ($0.element.acquired!, $0.offset) < ($1.element.acquired!, $1.offset) }.map(\.element)
            : runs

        var warnings = baseline.warnings
        if options.ewmaLambda != nil, order == .unknown {
            if tied {
                warnings.append("Some runs share an acquisition time, so their order is unknown and the EWMA was not assessed. Give times that differ, or assume the input order explicitly.")
            } else {
                warnings.append("\(runs.filter { $0.acquired == nil }.count) of \(runs.count) runs have no acquisition date, so the run order is unknown and the EWMA was not assessed. Give dates, or assume the input order explicitly.")
            }
        }
        if options.ewmaLambda != nil, runs.count == 1 {
            warnings.append("The EWMA starts again at the baseline mean on every call, so one run cannot show accumulated drift. Pass every run since the reference period together.")
        }
        if baseline.profile.unknownFields.count > 0 {
            warnings.append("The baseline profile does not declare its \(baseline.profile.unknownFields.joined(separator: ", ")), so it cannot show that these runs share its measurement context.")
        }

        // Per metric: the EWMA so far and how many measured runs fed it.
        var ewma = [String: (value: Double, steps: Int)]()
        var results: [CheckStandardTrendRun] = []
        for run in ordered {
            var notes: [String] = []
            let unitsMatch = run.xUnit == baseline.xUnit && run.yUnit == baseline.yUnit
            if !unitsMatch {
                notes.append("In \(run.xUnit.symbol) / \(run.yUnit.rawValue), not the baseline's \(baseline.xUnit.symbol) / \(baseline.yUnit.rawValue), so it was not compared.")
            }
            // A run from the reference period or before it is not a later run: judging it
            // would feed the EWMA out of order, so it is not assessed at all.
            var early = false
            if let acquired = run.acquired, let last = baseline.lastAcquired, acquired <= last {
                early = true
                notes.append("Acquired \(acquired), not after the reference period (which ends \(last)), so it was not assessed.")
            }
            var metrics: [CheckStandardTrendMetric] = []
            for metric in baseline.metrics {
                let stat = baseline.statistics(for: metric.id)
                let measurement = run.value(of: metric.id)
                var row = CheckStandardTrendMetric(metric: metric.id, value: unitsMatch ? measurement?.value : nil, outcome: .notAssessed)
                if !unitsMatch {
                    row.reason = "Different units from the baseline."
                } else if early {
                    row.reason = "Acquired during or before the reference period."
                } else if let reason = stat?.notAssessedReason ?? (stat == nil ? "Not in the baseline." : nil) {
                    row.reason = reason
                } else if measurement?.value == nil {
                    row.reason = measurement?.notAssessedReason ?? "Not measured."
                } else if let value = measurement?.value, let mean = stat?.mean, let sd = stat?.standardDeviation {
                    row.z = (value - mean) / sd
                    var crossed: [String] = []
                    if abs(row.z!) > options.zLimit {
                        crossed.append("z = \(String(format: "%.2f", row.z!)) is beyond ±\(Spectrum.number(options.zLimit))")
                    }
                    var ewmaAssessed = true
                    if let lambda = options.ewmaLambda {
                        if order == .unknown {
                            ewmaAssessed = false
                            row.ewmaNotAssessedReason = "Run order unknown."
                        } else {
                            let previous = ewma[metric.id] ?? (mean, 0)
                            let steps = previous.steps + 1
                            let value = lambda * value + (1 - lambda) * previous.value
                            ewma[metric.id] = (value, steps)
                            let half = options.ewmaLimit * sd * (lambda / (2 - lambda) * (1 - pow(1 - lambda, 2 * Double(steps)))).squareRoot()
                            (row.ewma, row.ewmaLower, row.ewmaUpper) = (value, mean - half, mean + half)
                            if value < mean - half || value > mean + half {
                                crossed.append("EWMA \(Spectrum.number(value)) is outside \(Spectrum.number(mean - half))–\(Spectrum.number(mean + half))")
                            }
                        }
                    }
                    if !crossed.isEmpty {
                        row.outcome = .outsideLimits
                        row.reason = crossed.joined(separator: "; ") + "."
                    } else if ewmaAssessed {
                        row.outcome = .withinLimits
                    } else {
                        row.reason = "z is within ±\(Spectrum.number(options.zLimit)), but the EWMA could not be assessed: the run order is unknown."
                    }
                }
                if options.ewmaLambda != nil, row.ewma == nil, row.ewmaNotAssessedReason == nil {
                    row.ewmaNotAssessedReason = row.reason
                }
                metrics.append(row)
            }
            let outcome: CheckStandardOutcome = metrics.contains { $0.outcome == .outsideLimits } ? .outsideLimits
                : metrics.contains { $0.outcome == .notAssessed } ? .notAssessed : .withinLimits
            switch outcome {
            case .outsideLimits:
                notes.append("Outside the frozen limits: inspect the instrument and the standard, or reacquire, before interpreting samples measured with it. The spectrum was not changed.")
            case .notAssessed:
                notes.append("Not assessed on every metric: this is not a pass.")
            case .withinLimits: break
            }
            results.append(CheckStandardTrendRun(name: run.name, acquired: run.acquired, dateSource: run.dateSource,
                                                 outcome: outcome, metrics: metrics, notes: notes))
        }
        return CheckStandardTrendReport(
            schemaVersion: CheckStandardTrendReport.currentSchemaVersion, baselineID: baseline.id,
            profile: baseline.profile, options: options, order: order, baseline: baseline.statistics,
            baselineFirstAcquired: baseline.firstAcquired, baselineLastAcquired: baseline.lastAcquired,
            runs: results, warnings: warnings)
    }

    /// Measures each spectrum for the baseline's metrics, then evaluates them.
    public static func evaluate(
        spectra: [(spectrum: Spectrum, acquired: QCAcquisitionTime?, dateSource: QCDateSource)],
        against baseline: CheckStandardBaseline,
        options: CheckStandardTrendOptions = CheckStandardTrendOptions()
    ) throws(CheckStandardError) -> CheckStandardTrendReport {
        let runs = spectra.map {
            CheckStandardRun(measuring: $0.spectrum, metrics: baseline.metrics, acquired: $0.acquired, dateSource: $0.dateSource)
        }
        return try evaluate(runs, against: baseline, options: options)
    }
}
