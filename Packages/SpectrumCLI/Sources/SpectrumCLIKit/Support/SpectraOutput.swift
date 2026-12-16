import Foundation
import SpectrumCore

extension OutputOptions {
    /// Writes spectra: the spectra JSON (default, readable by other commands), a
    /// CSV/TSV table of the values or an XLSX workbook of it, or a summary table.
    /// `sheetPerSpectrum` puts each spectrum on its own sheet of one workbook (XLSX only).
    func emitSpectra(
        _ items: [LoadedSpectrum],
        in context: CLIContext,
        layout: SpectrumTableExport.Layout = .combined,
        yUnit: YUnit? = nil,
        baseName: String = "Spectra",
        sheetPerSpectrum: Bool = false
    ) throws {
        let spectra = items.map(\.spectrum)
        switch format {
        case .json:
            if layout == .separateFiles {
                guard let output, output != "-" else {
                    throw CLIError("--layout separate writes one file per spectrum; give a folder with --output.")
                }
                let folder = context.url(for: output)
                let names = ExportFileName.uniqued(items.map { ExportFileName.sanitized($0.spectrum.name, fallback: "Spectrum") })
                var written: [String] = []
                for (item, name) in zip(items, names) {
                    let url = folder.appendingPathComponent(name + ".json")
                    let data = try JSONOutput.encode(SpectraDocument(spectra: [SpectrumRecord(item)]), pretty: pretty)
                    try FileWriting.write(data, to: url)
                    written.append(url.path)
                }
                if !written.isEmpty {
                    context.write(written.joined(separator: "\n") + "\n")
                }
            } else {
                try emit(JSONOutput.encode(SpectraDocument(spectra: items.map(SpectrumRecord.init)), pretty: pretty), in: context)
            }
        case .table:
            try emit(SpectrumSummary.table(items).aligned(), in: context)
        case .csv, .tsv, .xlsx:
            let options = SpectrumTableExport.Options(
                format: format == .csv ? .csv : .tsv, layout: layout, yUnit: yUnit,
                nonPositiveTransmittance: .fail
            )
            if format == .xlsx, sheetPerSpectrum || layout == .combined {
                try emit(SpectrumTableExport.workbook(for: spectra, options: options, sheetPerSpectrum: sheetPerSpectrum), in: context)
                return
            }
            let files = format == .xlsx
                ? try SpectrumTableExport.xlsxFiles(for: spectra, options: options, baseName: baseName)
                : try SpectrumTableExport.exportFiles(for: spectra, options: options, baseName: baseName).map(ExportedBinaryFile.init)
            if layout == .separateFiles {
                guard let output, output != "-" else {
                    throw CLIError("--layout separate writes one file per spectrum; give a folder with --output.")
                }
                let folder = context.url(for: output)
                for file in files {
                    try FileWriting.write(file.data, to: folder.appendingPathComponent(file.fileName))
                }
                context.write(files.map { folder.appendingPathComponent($0.fileName).path }.joined(separator: "\n") + "\n")
            } else {
                try emit(files.first?.data ?? Data(), in: context)
            }
        }
    }
}

/// One row of facts per spectrum, for `info` and `--format table`.
struct SpectrumSummary: Encodable {
    var name: String
    var entryID: UUID?
    var file: String?
    var sourceFormat: String?
    var pointCount: Int
    var xUnit: XUnit
    var yUnit: YUnit
    var xMin: Double
    var xMax: Double
    var yMin: Double
    var yMax: Double
    /// ascending, descending or unordered.
    var xOrder: String
    /// Median distance between neighbouring x values.
    var xSpacing: Double?
    var evenlySpaced: Bool
    var metadata: [String: String]
    var history: [String]

    init(_ item: LoadedSpectrum) {
        let s = item.spectrum
        name = s.name
        entryID = item.entryID
        file = item.source?.file
        sourceFormat = item.source?.format
        pointCount = s.pointCount
        xUnit = s.xUnit
        yUnit = s.yUnit
        xMin = s.xRange.lowerBound
        xMax = s.xRange.upperBound
        yMin = s.yRange.lowerBound
        yMax = s.yRange.upperBound
        switch SampleOrder.detect(s.xValues) {
        case .ascending: xOrder = "ascending"
        case .descending: xOrder = "descending"
        case .unordered: xOrder = "unordered"
        }
        let steps = zip(s.xValues.dropFirst(), s.xValues).map { abs($0 - $1) }.sorted()
        let median = steps.isEmpty ? nil : steps[steps.count / 2]
        xSpacing = median
        if let median, median > 0, let low = steps.first, let high = steps.last {
            evenlySpaced = (high - low) <= 1e-3 * median
        } else {
            evenlySpaced = false
        }
        metadata = item.source?.metadata ?? [:]
        history = item.history.map(\.kind.rawValue)
    }

    static func table(_ items: [LoadedSpectrum]) -> TextTable {
        TextTable(
            header: ["Spectrum", "Points", "X unit", "X from", "X to", "Y unit", "Y min", "Y max", "Steps"],
            numericColumns: [1, 3, 4, 6, 7, 8], rows: items.map(SpectrumSummary.init).map { s in
                [
                    s.name, "\(s.pointCount)", s.xUnit.asciiSymbol,
                    Format.number(s.xOrder == "descending" ? s.xMax : s.xMin),
                    Format.number(s.xOrder == "descending" ? s.xMin : s.xMax),
                    s.yUnit.exportTitle, Format.number(s.yMin), Format.number(s.yMax),
                    "\(s.history.count)",
                ]
            }
        )
    }
}
