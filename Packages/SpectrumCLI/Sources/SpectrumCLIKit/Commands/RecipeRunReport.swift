import Foundation
import SpectrumCore

// The results `recipe run` prints or writes: one item per spectrum.

extension RecipeRunCommand {
    struct Report: Encodable {
        struct RecipeID: Encodable {
            var id: UUID
            var name: String
            var version: Int
        }

        struct Item: Encodable {
            struct Measurement: Encodable {
                var name: String
                var range: [Double]
                /// The x unit `range` was saved in; nil (omitted) for legacy recipes.
                var rangeUnit: XUnit?
                /// The range actually integrated, in the processed spectrum's `xUnit`;
                /// narrower than `range` when the data stop short.
                var measuredRange: [Double]?
                var area: Double?
                var centroid: Double?
            }

            struct Fit: Encodable {
                var name: String
                var range: [Double]
                /// The x unit `range` was saved in; nil (omitted) for legacy recipes.
                var rangeUnit: XUnit?
                /// The y unit the fit requires (primarily for templates); nil when unspecified.
                var yUnit: YUnit?
                /// Nil when the fit did not run or failed; the flags say why.
                var components: [RecipeFitComponentSummary]?
                var rSquared: Double?
                var warnings: [String]
            }

            struct Bands: Encodable {
                /// The band-rule catalog that made the matches.
                var catalogVersion: String
                var matches: [RecipeBandMatch]
            }

            var name: String
            var entryID: UUID?
            var status: String
            var flags: [String]
            /// What this spectrum's override changed, one line each.
            var overrides: [String]?
            var pointCount: Int?
            /// Units of the processed spectrum (`measuredRange`, `centroid`, `area`,
            /// `peaks`, `components`); nil when processing failed.
            var xUnit: XUnit?
            var yUnit: YUnit?
            var peaks: [PeakList.Peak]?
            /// Position of the most prominent peak.
            var strongestPeak: Double?
            var integrations: [Measurement]
            /// One per recipe fit; nil when the recipe fits nothing.
            var fits: [Fit]?
            /// Nil when the recipe assigns no bands, or they could not be assigned.
            var bands: Bands?
            /// One per recipe quantification; nil when the recipe quantifies nothing.
            var quantifications: [Quantification]?
            /// The spectra averaged and the blanks subtracted; nil when the recipe has no group steps.
            var group: BatchGroupSummary?
            /// The best library matches, best first; nil when the recipe does not
            /// search the library or it could not be searched.
            var libraryMatches: [ReferenceHit]?
        }

        struct Quantification: Encodable {
            var name: String
            var unit: String
            var method: String
            var methodVersion: Int
            /// Nil when the prediction failed (see the flags) or is below a limit.
            var concentration: Double?
            /// "LOD" or "LOQ" when the prediction is below that limit, so no
            /// number is reported.
            var belowLimit: String?
            /// Confidence interval, for calibration lines.
            var lower: Double?
            var upper: Double?
        }

        var recipe: RecipeID
        var results: [Item]
    }

    /// Writes `results` for `items` in `output`'s format: the batch export's table
    /// for CSV, TSV and XLSX, the report for JSON and tables.
    func emitResults(_ results: [BatchItemResult], items: [LoadedSpectrum], recipe: Recipe, to output: OutputOptions, in context: CLIContext) throws {
        let report = Report(
            recipe: .init(id: recipe.id, name: recipe.name, version: recipe.version),
            results: zip(items, results).map { item, result in
                Report.Item(
                    name: result.name,
                    entryID: item.entryID,
                    status: result.status.rawValue,
                    flags: result.flags.map(\.message),
                    overrides: result.override?.descriptions(in: recipe),
                    pointCount: result.processed?.pointCount,
                    xUnit: result.processed?.xUnit,
                    yUnit: result.processed?.yUnit,
                    peaks: recipe.analysis.peaks == nil ? nil : result.peaks,
                    strongestPeak: result.strongestPeak?.position,
                    integrations: recipe.analysis.integrations.map { integration in
                        let value = result.integrations[integration.id]
                        return .init(
                            name: integration.name,
                            range: [integration.range.lowerBound, integration.range.upperBound],
                            rangeUnit: integration.xUnit,
                            measuredRange: value.map { [$0.range.lowerBound, $0.range.upperBound] },
                            area: value?.area, centroid: value?.centroid
                        )
                    },
                    fits: recipe.analysis.fits.isEmpty ? nil : recipe.analysis.fits.map { fit in
                        let summary = result.fits[fit.id]
                        return .init(
                            name: fit.name,
                            range: [fit.range.lowerBound, fit.range.upperBound],
                            rangeUnit: fit.xUnit,
                            yUnit: fit.yUnit,
                            components: summary?.components, rSquared: summary?.rSquared,
                            warnings: summary?.warnings.map { BatchFlag.fitWarning(name: fit.name, warning: $0).message } ?? []
                        )
                    },
                    bands: result.bandAssignment.map { .init(catalogVersion: $0.catalogVersion, matches: $0.matches) },
                    quantifications: recipe.analysis.quantifications.isEmpty ? nil : recipe.analysis.quantifications.map { quantification in
                        let prediction = result.quantifications[quantification.id]
                        return Report.Quantification(
                            name: quantification.name, unit: quantification.method.concentrationUnit,
                            method: quantification.method.name, methodVersion: quantification.method.version,
                            concentration: prediction?.reportableConcentration, belowLimit: prediction?.limitBelow,
                            lower: prediction?.reportableInterval?.lowerBound, upper: prediction?.reportableInterval?.upperBound
                        )
                    },
                    group: result.group,
                    libraryMatches: result.libraryHits
                )
            }
        )
        switch output.format {
        case .csv, .tsv, .xlsx:
            try output.emitTable("Results", in: context) { BatchResultsExport.table(results, recipe: recipe, format: $0) }
        case .json, .table: try output.emit(report, tables: [Self.table(report)], in: context)
        }
    }

    /// The batch export's columns, with numbers rounded for reading.
    static func table(_ report: Report) -> TextTable {
        var header = ["Spectrum", "Status", "Points", "Peaks", "Strongest peak"]
        let names = report.results.first?.integrations.map(\.name) ?? []
        for name in names { header += ["\(name) area", "\(name) centroid"] }
        let fitNames = report.results.first?.fits?.map(\.name) ?? []
        for name in fitNames { header += ["\(name) peaks", "\(name) R²"] }
        let hasBands = report.results.contains { $0.bands != nil }
        if hasBands { header.append("Bands") }
        for quantification in report.results.first?.quantifications ?? [] {
            header.append(quantification.unit.isEmpty ? quantification.name : "\(quantification.name) (\(quantification.unit))")
        }
        let hasGroups = report.results.contains { $0.group != nil }
        if hasGroups { header += ["Replicates", "Blank"] }
        let hasMatches = report.results.contains { $0.libraryMatches != nil }
        if hasMatches { header += ["Best match", "Score"] }
        let hasOverrides = report.results.contains { $0.overrides != nil }
        if hasOverrides { header.append("Overrides") }
        header.append("Flags")
        let rows = report.results.map { item -> [ExportCell] in
            var row: [ExportCell] = [
                .text(item.name), .text(item.status), .number(item.pointCount.map(String.init) ?? ""),
                .number(item.peaks.map { String($0.count) } ?? ""), .number(Format.optional(item.strongestPeak)),
            ]
            for measurement in item.integrations {
                row += [.number(Format.optional(measurement.area)), .number(Format.optional(measurement.centroid))]
            }
            for fit in item.fits ?? [] {
                let peaks = fit.components?.map { component in
                    "\(Format.number(component.center, digits: 5)) (area \(Format.optional(component.area, digits: 4)))"
                }
                row += [.text(peaks?.joined(separator: "; ") ?? ""), .number(Format.optional(fit.rSquared, digits: 5))]
            }
            if hasBands {
                row.append(.text(item.bands.map { $0.matches.map(\.label).joined(separator: "; ") } ?? ""))
            }
            for quantification in item.quantifications ?? [] {
                var text = quantification.belowLimit.map { "< \($0)" } ?? Format.optional(quantification.concentration, digits: 4)
                if let lower = quantification.lower, let upper = quantification.upper {
                    text += " (\(Format.number(lower, digits: 4))–\(Format.number(upper, digits: 4)))"
                }
                let hasInterval = quantification.lower != nil && quantification.upper != nil
                row.append(quantification.belowLimit == nil && !hasInterval ? .number(text) : .text(text))
            }
            if hasGroups {
                row += [.number(item.group.map { String($0.members.count) } ?? ""), .text(item.group?.blanks.joined(separator: "; ") ?? "")]
            }
            if hasMatches {
                let best = item.libraryMatches?.first
                row += [.text(best?.name ?? ""), .number(Format.optional(best?.score, digits: 3))]
            }
            if hasOverrides { row.append(.text(item.overrides?.joined(separator: "; ") ?? "")) }
            row.append(.text(item.flags.joined(separator: "; ")))
            return row
        }
        return TextTable(title: "\(report.recipe.name), version \(report.recipe.version)", header: header, cells: rows)
    }
}
