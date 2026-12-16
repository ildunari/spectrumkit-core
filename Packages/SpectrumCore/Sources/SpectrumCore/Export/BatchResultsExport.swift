import Foundation

/// Writes a batch run's results: one row per spectrum with its status, flags, any
/// per-spectrum override (``RecipeOverride``), the
/// recipe and version that made it, its peaks, and each integration's area,
/// centroid and the x range it was actually measured over (narrower than the
/// recipe's when the data stop short; see ``BatchFlag/partialRange(name:requested:actual:)``).
/// After the integrations come each fit's components (center and area of peak 1,
/// 2, … up to ``RecipeFit/componentCapacity``) and R², then the likely band groups
/// and the band-rule catalog version, when the recipe has those stages.
public enum BatchResultsExport {
    public static func header(for recipe: Recipe) -> [String] {
        var header = ["Spectrum", "Status", "Flags", "Overrides", "Recipe", "Recipe version", "Points", "Peaks", "Strongest peak"]
        if let grouping = recipe.analysis.grouping {
            if grouping.replicates != nil { header += ["Replicates", "Averaged spectra"] }
            if grouping.blank != nil { header.append("Blank") }
        }
        for integration in recipe.analysis.integrations {
            header.append("\(integration.name) area")
            header.append("\(integration.name) centroid")
            header.append("\(integration.name) measured from")
            header.append("\(integration.name) measured to")
        }
        for fit in recipe.analysis.fits {
            for number in stride(from: 1, through: fit.componentCapacity, by: 1) {
                header.append("\(fit.name) peak \(number) center")
                header.append("\(fit.name) peak \(number) area")
            }
            header.append("\(fit.name) R²")
        }
        if recipe.analysis.bandAssignment != nil {
            header += ["Assignments", "Band catalog"]
        }
        for quantification in recipe.analysis.quantifications {
            header += [quantification.label, "\(quantification.name) lower", "\(quantification.name) upper", "\(quantification.name) method"]
        }
        if recipe.analysis.librarySearch != nil {
            header += ["Best match", "Match score", "Other matches"]
        }
        return header
    }

    public static func table(_ results: [BatchItemResult], recipe: Recipe, format: DelimitedFormat, numberStyle: ExportNumberStyle = .roundTrip) -> String {
        var writer = DelimitedTextWriter(format: format)
        writer.appendRow(header(for: recipe).map(ExportCell.text))
        for result in results {
            let strongest = result.strongestPeak
            var row: [ExportCell] = [
                .text(result.name),
                .text(result.status.rawValue),
                .text(BatchFlag.summary(result.flags)),
                .text(result.override?.descriptions(in: recipe).joined(separator: "; ") ?? ""),
                .text(recipe.name),
                .number(String(result.recipeVersion)),
                .number(result.processed.map { String($0.pointCount) } ?? ""),
                .number(recipe.analysis.peaks == nil || result.processed == nil ? "" : String(result.peaks.count)),
                .number(strongest.map { numberStyle.format($0.position) } ?? ""),
            ]
            if let grouping = recipe.analysis.grouping {
                if grouping.replicates != nil {
                    row.append(.number(result.group.map { String($0.members.count) } ?? ""))
                    row.append(.text(result.group?.members.joined(separator: "; ") ?? ""))
                }
                if grouping.blank != nil { row.append(.text(result.group?.blanks.joined(separator: "; ") ?? "")) }
            }
            for integration in recipe.analysis.integrations {
                let value = result.integrations[integration.id]
                row.append(.number(value.map { numberStyle.format($0.area) } ?? ""))
                row.append(.number(value?.centroid.map(numberStyle.format) ?? ""))
                row.append(.number(value.map { numberStyle.format($0.range.lowerBound) } ?? ""))
                row.append(.number(value.map { numberStyle.format($0.range.upperBound) } ?? ""))
            }
            for fit in recipe.analysis.fits {
                let summary = result.fits[fit.id]
                for index in 0..<fit.componentCapacity {
                    let component = summary.flatMap { index < $0.components.count ? $0.components[index] : nil }
                    row.append(.number(component.map { numberStyle.format($0.center) } ?? ""))
                    row.append(.number(component?.area.map(numberStyle.format) ?? ""))
                }
                row.append(.number(summary?.rSquared.map(numberStyle.format) ?? ""))
            }
            if recipe.analysis.bandAssignment != nil {
                row.append(.text(result.bandAssignment.map { $0.matches.map(\.label).joined(separator: "; ") } ?? ""))
                row.append(.text(result.bandAssignment?.catalogVersion ?? ""))
            }
            for quantification in recipe.analysis.quantifications {
                let prediction = result.quantifications[quantification.id]
                row.append(ExportCell(inferring: prediction?.reportText(numberStyle.format) ?? ""))
                row.append(.number(prediction?.reportableInterval.map { numberStyle.format($0.lowerBound) } ?? ""))
                row.append(.number(prediction?.reportableInterval.map { numberStyle.format($0.upperBound) } ?? ""))
                row.append(.text("\(quantification.method.name) v\(quantification.method.version)"))
            }
            if recipe.analysis.librarySearch != nil {
                let hits = result.libraryHits ?? []
                row.append(.text(hits.first?.name ?? ""))
                row.append(.number(hits.first.map { numberStyle.format($0.score) } ?? ""))
                row.append(.text(hits.dropFirst().map { "\($0.name) (\(String(format: "%.3f", $0.score)))" }.joined(separator: "; ")))
            }
            writer.appendRow(row)
        }
        return writer.text
    }
}
