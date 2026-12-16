import Foundation
import SpectrumCore

// Tables for `recipe qualify -f table|csv|tsv|xlsx`: verdicts, measurements,
// replicate spread and raw quality, one table each. JSON prints the whole
// RecipeQualificationResult instead.

extension RecipeQualifyCommand {
    static func tables(_ result: RecipeQualificationResult) -> [TextTable] {
        var tables = [verdicts(result), measurements(result)]
        if !result.objective.referenceRegions.isEmpty { tables.append(regions(result)) }
        if !result.replicates.isEmpty { tables.append(replicateTable(result)) }
        tables.append(quality(result))
        return tables
    }

    static func verdicts(_ result: RecipeQualificationResult) -> TextTable {
        let rows = result.outcomes.map { outcome -> [String] in
            let band = result.objective.bands.first { $0.name == outcome.band }
            let pairs = outcome.disagreements.map { pair in
                "\(pair.first) vs \(pair.second): \(Format.number(pair.difference, digits: 3))" + (pair.spectrum.map { " (\($0))" } ?? "")
            }
            return [
                outcome.band, band?.measurement.rawValue ?? "", band.map { Format.range($0.range) } ?? "",
                outcome.verdict.rawValue, Format.optional(outcome.largestDifference, digits: 3),
                "\(Format.number(outcome.tolerance)) \(outcome.toleranceUnit)", (pairs + outcome.reasons).joined(separator: "; "),
            ]
        }
        return TextTable(title: "Verdicts", header: ["Band", "Measurement", "Range", "Verdict", "Largest difference", "Tolerance", "Detail"],
                         numericColumns: [4], rows: rows)
    }

    static func measurements(_ result: RecipeQualificationResult) -> TextTable {
        var rows: [[String]] = []
        for spectrum in result.spectra {
            for run in spectrum.candidates {
                let removed = run.removedSignal
                for measurement in run.measurements {
                    let note = run.failureReason ?? measurement.notAssessedReason ?? (run.notes.isEmpty ? "" : run.notes.joined(separator: "; "))
                    rows.append([
                        spectrum.name, run.candidate, measurement.band, Format.optional(measurement.value),
                        Format.optional(measurement.deltaVsControl), Format.optional(measurement.deltaVsControlPercent, digits: 3),
                        Format.optional(removed?.rms), Format.optional(removed?.maxAbsolute),
                        Format.optional(removed?.bandShare.map { 100 * $0 }, digits: 3),
                        removed.map { Format.number(100 * $0.bandPointFraction, digits: 3) } ?? "",
                        removed.map { String($0.deletedPoints) } ?? "",
                        run.failed ? "failed" : (measurement.value == nil ? "not assessed" : "ok"),
                        note.isEmpty ? (run.removedSignalNotAssessed ?? "") : note,
                    ])
                }
            }
        }
        return TextTable(
            title: "Measurements",
            header: ["Spectrum", "Candidate", "Band", "Value", "Δ vs control", "Δ %", "Removed RMS", "Removed max",
                     "Removed in bands %", "Band points %", "Deleted points", "Status", "Note"],
            numericColumns: [3, 4, 5, 6, 7, 8, 9, 10], rows: rows
        )
    }

    static func regions(_ result: RecipeQualificationResult) -> TextTable {
        var rows: [[String]] = []
        for spectrum in result.spectra {
            for run in spectrum.candidates {
                for residual in run.referenceRegions {
                    rows.append([spectrum.name, run.candidate, residual.region, String(residual.points),
                                 Format.optional(residual.mean), Format.optional(residual.rmsAboutMean), residual.notAssessedReason ?? ""])
                }
            }
        }
        return TextTable(title: "Reference regions", header: ["Spectrum", "Candidate", "Region", "Points", "Mean", "RMS about mean", "Note"],
                         numericColumns: [3, 4, 5], rows: rows)
    }

    static func replicateTable(_ result: RecipeQualificationResult) -> TextTable {
        let rows = result.replicates.map { summary -> [String] in
            let stats = summary.statistics
            return [
                summary.group, summary.candidate, summary.band, "\(summary.measuredCount)/\(summary.memberCount)",
                Format.optional(stats?.mean), Format.optional(stats?.standardDeviation),
                Format.optional(stats?.relativeStandardDeviationPercent, digits: 3),
                summary.notAssessedReason.map { "not assessed: \($0)" } ?? "",
            ]
        }
        return TextTable(title: "Replicates", header: ["Group", "Candidate", "Band", "Used", "Mean", "SD", "RSD %", "Note"],
                         numericColumns: [4, 5, 6], rows: rows)
    }

    static func quality(_ result: RecipeQualificationResult) -> TextTable {
        let rows = result.spectra.map { spectrum -> [String] in
            let report = spectrum.rawQuality
            let found = report.indicators.map { "\($0.severity.rawValue): \($0.title)" }
            let state = report.notAssessedReason.map { "not assessed: \($0)" } ?? (found.isEmpty ? "nothing flagged" : found.joined(separator: "; "))
            return [spectrum.name, Format.optional(report.signalToNoise, digits: 3), Format.optional(spectrum.samplingInterval), state]
        }
        return TextTable(title: "Raw quality", header: ["Spectrum", "S/N", "Sampling interval", "Findings"], numericColumns: [1, 2], rows: rows)
    }
}
