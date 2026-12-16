import Foundation
import SpectrumCore

/// The `-f table|csv|tsv|xlsx` form of a ``SeriesTable``: the rows, the per-band
/// descriptors, replicate levels when a coordinate repeats, and the series checks.
enum SeriesTableText {
    static func tables(_ table: SeriesTable) -> [TextTable] {
        let coordinate = "\(table.axis.label) (\(table.axis.unit))"
        let rows = TextTable(
            title: "Series",
            header: ["Spectrum", coordinate] + table.bands.map(\.name),
            cells: table.rows.map { row in
                [.text(row.spectrum), .number(Format.number(row.coordinate))] + row.cells.map(cell)
            }
        )
        let summaries = TextTable(
            title: "Bands",
            header: ["Band", "Measured", "Not assessed", "Coordinates (n)", "Spearman rho", "First", "Last", "Change"],
            cells: table.summaries.map { summary in
                [
                    .text(summary.band), .number(String(summary.measuredCount)), .number(String(summary.notAssessedCount)),
                    .number(String(summary.trend.n)),
                    summary.trend.spearmanRho.map { .number(Format.number($0, digits: 4)) }
                        ?? .text("not assessed: \(summary.trend.notAssessed?.rawValue ?? "")"),
                    endpoint(summary.first, coordinate: table.axis.unit), endpoint(summary.last, coordinate: table.axis.unit),
                    .number(Format.optional(summary.change)),
                ]
            }
        )
        var tables = [rows, summaries]
        if !table.duplicateCoordinates.isEmpty {
            let duplicates = Set(table.duplicateCoordinates)
            tables.append(TextTable(
                title: "Replicates",
                header: ["Band", coordinate, "n", "Mean", "SD"],
                numericColumns: [1, 2, 3, 4],
                rows: table.summaries.flatMap { summary in
                    summary.levels.filter { duplicates.contains($0.coordinate) }.map { level in
                        [summary.band, Format.number(level.coordinate), String(level.count), Format.number(level.mean),
                         Format.optional(level.standardDeviation)]
                    }
                }
            ))
        }
        let spacing = switch table.spacing.assessment {
        case .uniform: "uniform"
        case .nonUniform: "non-uniform (steps \(table.spacing.steps.map { Format.number($0) }.joined(separator: ", ")))"
        case .notAssessed: "not assessed (fewer than 3 coordinates)"
        }
        tables.append(TextTable(
            title: "Checks",
            header: ["Check", "Result"],
            numericColumns: [],
            rows: [
                ["Units", "x \(table.xUnit.symbol), y \(table.yUnit.rawValue)"],
                ["Coordinate spacing", spacing],
                ["Duplicate coordinates", table.duplicateCoordinates.isEmpty ? "none" : table.duplicateCoordinates.map { Format.number($0) }.joined(separator: ", ")],
                ["Flags", table.flags.isEmpty ? "none" : table.flags.map(\.rawValue).joined(separator: " ")],
                ["Spearman rho", "rank correlation of coordinate means; not a significance test, no p-value"],
            ]
        ))
        return tables
    }

    private static func cell(_ cell: SeriesCell) -> ExportCell {
        if let value = cell.value { return .number(Format.number(value)) }
        return .text("not assessed: \(cell.notAssessed?.rawValue ?? "")")
    }

    private static func endpoint(_ endpoint: SeriesEndpoint?, coordinate unit: String) -> ExportCell {
        guard let endpoint else { return .text("") }
        let replicates = endpoint.count > 1 ? ", mean of \(endpoint.count)" : ""
        return .text("\(Format.number(endpoint.value)) at \(Format.number(endpoint.coordinate)) \(unit)\(replicates)")
    }
}
