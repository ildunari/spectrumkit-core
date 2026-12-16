import Foundation
import SpectrumCore

/// The `replicates design` report as text, CSV, TSV or XLSX tables: summaries,
/// comparisons, exceptions and exclusions.
extension ReplicateDesignCommand {
    static func tables(_ report: Report) -> [TextTable] {
        let design = report.design
        let sets = design.endpoints.flatMap { endpoint in
            [(endpoint.name, "all", endpoint.allData), (endpoint.name, "after exclusions", endpoint.afterExclusions)]
                .filter { $0.1 == "all" || !design.exclusions.isEmpty }
        }
        let level = String(format: "%g%% CI", design.confidenceLevel * 100)
        var tables = [TextTable(
            title: "Independent unit: \(design.unitLevel.rawValue). n counts units, not scans.",
            header: ["Endpoint", "Data", "Condition", "Units (n)", "Specimens", "Batches", "Spectra used", "Excluded", "Missing", "Failed", "Mean", "SD", "RSD %", level],
            numericColumns: [3, 4, 5, 6, 7, 8, 9, 10, 11, 12],
            rows: sets.flatMap { endpoint, data, analysis in
                analysis.conditions.map { condition in
                    let counts = condition.counts
                    let stats = condition.statistics
                    return [
                        endpoint, data, condition.condition, String(counts.independentUnits), String(counts.specimens),
                        String(counts.batches), String(counts.measuredSpectra), String(counts.excludedSpectra),
                        String(counts.missingSpectra), String(counts.failedMeasurements),
                        Format.optional(stats?.mean), Format.optional(stats?.standardDeviation),
                        Format.optional(stats?.relativeStandardDeviationPercent), interval(stats?.confidenceInterval),
                    ]
                }
            }
        )]
        let comparisons = sets.compactMap { endpoint, data, analysis in analysis.comparison.map { (endpoint, data, $0) } }
        if !comparisons.isEmpty {
            tables.append(TextTable(
                title: "Differences (second − first) at the independent-unit level",
                header: ["Endpoint", "Data", "Comparison", "Method", "n first", "n second", "Difference", "SE", "df", level, "p", "Note"],
                numericColumns: [4, 5, 6, 7, 8, 10],
                rows: comparisons.map { endpoint, data, comparison in
                    [
                        endpoint, data, "\(comparison.second) − \(comparison.first)",
                        comparison.method == .paired ? "paired t" : "Welch t",
                        String(comparison.firstCount), String(comparison.secondCount),
                        Format.optional(comparison.difference), Format.optional(comparison.standardError),
                        Format.optional(comparison.degreesOfFreedom), interval(comparison.confidenceInterval),
                        Format.optional(comparison.pValue), comparison.detail ?? "",
                    ]
                }
            ))
        }
        let exceptions = sets.flatMap { endpoint, data, analysis in analysis.exceptions.map { (endpoint, data, $0) } }
        if !exceptions.isEmpty {
            tables.append(TextTable(
                title: "Exceptions to review",
                header: ["Endpoint", "Data", "Kind", "Condition", "Unit", "Specimen", "Spectrum", "Detail"],
                numericColumns: [],
                rows: exceptions.map { endpoint, data, item in
                    [endpoint, data, item.kind.rawValue, item.condition, item.unit ?? "", item.specimen ?? "", item.spectrum ?? "", item.detail]
                }
            ))
        }
        if !design.exclusions.isEmpty {
            tables.append(TextTable(
                title: "Exclusions from the sample sheet",
                header: ["Line", "Spectrum", "Specimen", "Batch", "Condition", "Reason"],
                numericColumns: [0],
                rows: design.exclusions.map { [String($0.line), $0.spectrum, $0.specimen, $0.batch, $0.condition, $0.reason] }
            ))
        }
        return tables
    }

    private static func interval(_ range: ClosedRange<Double>?) -> String {
        range.map { "\(Format.number($0.lowerBound)) to \(Format.number($0.upperBound))" } ?? ""
    }
}
