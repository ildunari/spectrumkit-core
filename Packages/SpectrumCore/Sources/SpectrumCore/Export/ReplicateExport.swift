import Foundation

/// Writes replicate statistics: one row per group and measurement, and a mean
/// spectrum with its spread at every point.
public enum ReplicateExport {
    public static let summaryHeader = [
        "Group", "Measurement", "Replicates", "Used", "Failed", "Not run", "Mean", "SD", "RSD %",
        "CI level", "CI low", "CI high", "Min", "Max",
    ]

    /// Long format: one row per group and measurement, so any number of
    /// measurements fits the same columns. "Replicates" is the group size, "Used"
    /// how many members had this measurement, "Failed" how many were left out
    /// because a step failed, "Not run" how many a stopped run never reached.
    public static func summaryTable(
        _ summaries: [ReplicateGroupSummary],
        recipe: Recipe,
        format: DelimitedFormat,
        numberStyle: ExportNumberStyle = .roundTrip
    ) -> String {
        var writer = DelimitedTextWriter(format: format)
        writer.appendRow(summaryHeader.map(ExportCell.text))
        let measurements = BatchMeasurement.all(in: recipe)
        for summary in summaries {
            for measurement in measurements {
                let stats = summary.statistics[measurement]
                writer.appendRow([
                    .text(summary.group.name),
                    .text(measurement.label(in: recipe)),
                    .number(String(summary.group.memberIDs.count)),
                    .number(String(stats?.count ?? 0)),
                    .number(String(summary.failedIDs.count)),
                    .number(String(summary.missingIDs.count)),
                    .number(stats.map { numberStyle.format($0.mean) } ?? ""),
                    .number(stats?.standardDeviation.map(numberStyle.format) ?? ""),
                    .number(stats?.relativeStandardDeviationPercent.map(numberStyle.format) ?? ""),
                    .number(stats.map { numberStyle.format($0.confidenceLevel) } ?? ""),
                    .number(stats?.confidenceInterval.map { numberStyle.format($0.lowerBound) } ?? ""),
                    .number(stats?.confidenceInterval.map { numberStyle.format($0.upperBound) } ?? ""),
                    .number(stats.map { numberStyle.format($0.minimum) } ?? ""),
                    .number(stats.map { numberStyle.format($0.maximum) } ?? ""),
                ])
            }
        }
        return writer.text
    }

    /// The header for ``spectrumTable(_:band:format:numberStyle:)``.
    public static func spectrumHeader(_ statistics: ReplicateSpectrumStatistics, band: ReplicateBand) -> [String] {
        let band = band.asciiLabel
        return [statistics.mean.xUnit.exportTitle, "Mean \(statistics.mean.yUnit.exportTitle)", "SD", "\(band) low", "\(band) high", "Replicates"]
    }

    /// x, mean, SD and the band's edges at every point of the mean spectrum.
    public static func spectrumTable(
        _ statistics: ReplicateSpectrumStatistics,
        band: ReplicateBand = .confidence95,
        format: DelimitedFormat,
        numberStyle: ExportNumberStyle = .roundTrip
    ) -> String {
        var writer = DelimitedTextWriter(format: format)
        writer.appendRow(spectrumHeader(statistics, band: band).map(ExportCell.text))
        let edges = statistics.bounds(band)
        for index in statistics.mean.xValues.indices {
            writer.appendRow([
                .number(numberStyle.format(statistics.mean.xValues[index])),
                .number(numberStyle.format(statistics.mean.yValues[index])),
                .number(numberStyle.format(statistics.standardDeviation[index])),
                .number(numberStyle.format(edges.lower[index])),
                .number(numberStyle.format(edges.upper[index])),
                .number(String(statistics.count)),
            ])
        }
        return writer.text
    }
}
