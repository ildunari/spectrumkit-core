import Foundation
import SpectrumCore

/// Table, CSV and XLSX layout of a ``QuantValidationReport``.
enum QuantifyValidateTables {
    static func tables(_ report: QuantValidationReport, unit: String) -> [TextTable] {
        let suffix = unit.isEmpty ? "" : " (\(unit))"
        func metricCells(_ m: QuantErrorMetrics?) -> [String] {
            guard let m else { return ["", "", "", "", ""] }
            return [String(m.count), Format.number(m.rmse), Format.number(m.bias), Format.optional(m.sep), Format.optional(m.rSquared, digits: 5)]
        }
        var summaryRows = [
            ["Method, observation-weighted", "assessed", "no"] + metricCells(report.observationWeighted) + [""],
            ["Method, sample-balanced", report.sampleBalanced.status.rawValue, "no"]
                + metricCells(report.sampleBalanced.metrics) + [report.sampleBalanced.reason ?? ""],
        ]
        for baseline in report.baselines {
            let name = baseline.kind == .trainingMean ? "Training-mean baseline" : "Single-band baseline"
            summaryRows.append([name, baseline.status.rawValue, baseline.kind == .singleBand ? "on calibration" : "no"]
                + metricCells(baseline.metrics) + [baseline.reason ?? ""])
        }
        let summary = TextTable(
            title: "External test (locked method)",
            header: ["Predictor", "Status", "Refit", "N", "RMSEP\(suffix)", "Bias", "SEP", "R²", "Note"],
            cells: summaryRows.map { row in row.enumerated().map { (3...7).contains($0) && !$1.isEmpty ? .number($1) : .text($1) } })

        var groupRows: [[String]] = []
        for (name, groups) in [("batch", report.byBatch), ("day", report.byDay), ("instrument", report.byInstrument),
                               ("concentration", report.byConcentration)] {
            for g in groups {
                let label = g.lowerBound != nil || g.upperBound != nil
                    ? "\(g.label) [\(Format.optional(g.lowerBound))–\(Format.optional(g.upperBound))]" : g.label
                groupRows.append([name, label, String(g.observations), String(g.samples),
                                  Format.number(g.metrics.rmse), Format.number(g.metrics.bias)])
            }
        }
        let groups = TextTable(title: "External error by group", header: ["Grouping", "Group", "Observations", "Samples", "RMSEP", "Bias"],
                               numericColumns: [2, 3, 4, 5], rows: groupRows)

        var cvRows: [[String]] = []
        for cv in report.crossValidation {
            cvRows.append([cv.kind.rawValue, cv.factor?.rawValue ?? "sample", cv.refit ? "yes (calibration data)" : "no (saved)",
                           cv.status.rawValue, cv.folds.map(String.init) ?? "",
                           Format.optional(cv.metrics?.rmse), Format.optional(cv.metrics?.bias), cv.reason ?? ""])
            for g in cv.groups {
                cvRows.append(["  held out", g.label, "", "", "", Format.number(g.metrics.rmse), Format.number(g.metrics.bias),
                               "\(g.observations) observations"])
            }
        }
        let cv = TextTable(title: "Calibration cross-validation",
                           header: ["Kind", "Grouped by", "Refit", "Status", "Folds", "RMSECV", "Bias", "Note"],
                           cells: cvRows.map { row in row.enumerated().map { [4, 5, 6].contains($0) && !$1.isEmpty ? .number($1) : .text($1) } })

        var tables = [summary, groups, cv]
        if let p = report.permutationControl {
            tables.append(TextTable(
                title: "Permuted-target control (refits on calibration data)",
                header: ["Statistic", "Value"], cells: [
                    [.text("Status"), .text(p.status.rawValue + (p.reason.map { ": \($0)" } ?? ""))],
                    [.text("Permutations (seed)"), .text("\(p.permutedRMSECV.count) of \(p.requested) (seed \(p.seed)), \(p.failed) failed")],
                    [.text("Shuffled unit"), .text(p.unit)],
                    [.text("Components (fixed)"), .text(p.components.map(String.init) ?? "line")],
                    [.text("Real RMSECV"), .number(Format.optional(p.realRMSECV))],
                    [.text("Median permuted RMSECV"), .number(Format.optional(p.medianPermutedRMSECV))],
                    [.text("Lowest permuted RMSECV"), .number(Format.optional(p.minimumPermutedRMSECV))],
                    [.text("Permutations at or below real"), .number(String(p.atOrBelowReal))],
                ]))
        }
        tables.append(TextTable(
            title: "Independence from calibration", header: ["Column", "Outcome", "Shared values", "Note"],
            numericColumns: [], rows: report.leakage.map {
                [$0.factor.rawValue, $0.outcome.rawValue, $0.shared.joined(separator: " "), $0.reason ?? ""]
            } + (report.identicalToCalibration.map { [["spectrum data", $0.isEmpty ? "independent" : "shared", $0.joined(separator: " "),
                                                       $0.isEmpty ? "" : "external spectra identical to calibration spectra"]] } ?? [])))
        tables.append(TextTable(title: "Prediction warnings", header: ["Warning", "Spectra"], numericColumns: [1],
                                rows: report.warningCounts.map { [$0.warning.rawValue, String($0.count)] }))
        tables.append(TextTable(
            title: "Predictions",
            header: ["Spectrum", "Sample", "Batch", "Day", "Instrument", "Reference", "Predicted", "Error", "T²", "Q", "Flags"],
            numericColumns: [5, 6, 7, 8, 9], rows: report.predictions.map { p in
                [p.name, p.design.sampleID ?? "", p.design.batch ?? "", p.design.day ?? "", p.design.instrument ?? "",
                 Format.number(p.reference), Format.number(p.predicted), Format.number(p.error),
                 Format.optional(p.hotellingT2), Format.optional(p.residualQ), p.warnings.map(\.rawValue).joined(separator: " ")]
            }))
        tables.append(TextTable(title: "Method card", header: ["Method card"], numericColumns: [],
                                rows: report.card.text.split(separator: "\n").map { [String($0)] }))
        return tables
    }
}
