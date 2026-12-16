import Foundation

// Data exports (roadmap M9): processed spectra, peak lists and the band report as
// CSV or TSV. Column titles spell units in ASCII ("cm-1", not "cm⁻¹") so a file
// opened straight from Finder in Excel, which assumes a legacy encoding for CSV,
// shows the headers correctly.

extension XUnit {
    /// Axis name and unit for an exported column title.
    public var exportTitle: String {
        switch self {
        case .wavenumber: "Wavenumber (cm-1)"
        case .wavelengthNanometers: "Wavelength (nm)"
        case .wavelengthMicrometers: "Wavelength (um)"
        case .ramanShift: "Raman shift (cm-1)"
        case .pixel: "Pixel"
        case .electronVolts: "Energy (eV)"
        case .kiloElectronVolts: "Energy (keV)"
        case .terahertz: "Frequency (THz)"
        }
    }

    public var asciiSymbol: String {
        switch self {
        case .wavenumber: "cm-1"
        case .wavelengthNanometers: "nm"
        case .wavelengthMicrometers: "um"
        case .ramanShift: "cm-1"
        case .pixel: "px"
        case .electronVolts: "eV"
        case .kiloElectronVolts: "keV"
        case .terahertz: "THz"
        }
    }
}

extension YUnit {
    public var exportTitle: String {
        switch self {
        case .absorbance: "Absorbance"
        case .transmittancePercent: "Transmittance (%)"
        case .arbitrary: "Intensity (a.u.)"
        case .reflectancePercent: "Reflectance (%)"
        case .kubelkaMunk: "Kubelka-Munk F(R)"
        }
    }
}

/// How spectrum exports handle `%T <= 0` points when converting percent transmittance to absorbance.
public enum ExportNonPositiveTransmittancePolicy: String, Sendable, Hashable, CaseIterable, Codable {
    /// Clamps `%T <= 0` to ``YAxisConversion/minimumTransmittancePercent`` (A = 6),
    /// matching how the plot displays transmittance in absorbance.
    case clip
    /// Fails with ``ProcessingError/nonPositiveTransmittance(x:)`` instead of modifying values.
    case fail
}

/// One exported file: a suggested name (with extension) and its contents.
public struct ExportedTextFile: Sendable, Hashable {
    public var fileName: String
    public var text: String

    public init(fileName: String, text: String) {
        self.fileName = fileName
        self.text = text
    }

    public var data: Data { Data(text.utf8) }
}

// MARK: - Spectra

/// Writes spectra (normally the processed ones the plot shows) as tables.
public enum SpectrumTableExport {
    public enum Layout: String, Sendable, Hashable, CaseIterable, Codable {
        /// One table. Spectra that share their x values exactly get one x column;
        /// otherwise each spectrum gets its own x and y columns.
        case combined
        /// One file per spectrum, each with an x and a y column.
        case separateFiles
    }

    public struct Options: Sendable, Hashable {
        public var format: DelimitedFormat
        public var layout: Layout
        /// Converts y values to this unit where possible (absorbance ↔ %T); nil keeps
        /// each spectrum's own unit. Intensity in arbitrary units is never converted.
        public var yUnit: YUnit?
        public var numberStyle: ExportNumberStyle
        /// How `%T <= 0` points are handled when converting to absorbance. Defaults
        /// to `.clip` (matching plot display); pass `.fail` to reject them.
        public var nonPositiveTransmittance: ExportNonPositiveTransmittancePolicy

        public init(
            format: DelimitedFormat = .csv,
            layout: Layout = .combined,
            yUnit: YUnit? = nil,
            numberStyle: ExportNumberStyle = .roundTrip,
            nonPositiveTransmittance: ExportNonPositiveTransmittancePolicy = .clip
        ) {
            self.format = format
            self.layout = layout
            self.yUnit = yUnit
            self.numberStyle = numberStyle
            self.nonPositiveTransmittance = nonPositiveTransmittance
        }
    }

    /// The files for `spectra`; one for `.combined`, one per spectrum otherwise.
    /// `baseName` names the combined file. Uses `.clip` for `%T <= 0` -> absorbance;
    /// pass `.fail` to ``exportFiles(for:options:baseName:)`` to fail instead.
    public static func files(for spectra: [Spectrum], options: Options, baseName: String = "Spectra") -> [ExportedTextFile] {
        guard !spectra.isEmpty else { return [] }
        let columns = spectra.map { (try? convertedColumn(for: $0, yUnit: options.yUnit, policy: .clip)) ?? rawColumn(for: $0) }
        return files(from: columns, spectra: spectra, options: options, baseName: baseName)
    }

    /// Throwing counterpart to ``files(for:options:baseName:)`` that honours
    /// `options.nonPositiveTransmittance` (`.clip` or `.fail`).
    public static func exportFiles(
        for spectra: [Spectrum], options: Options, baseName: String = "Spectra"
    ) throws(ProcessingError) -> [ExportedTextFile] {
        guard !spectra.isEmpty else { return [] }
        let columns = try spectra.map { spectrum throws(ProcessingError) in
            try convertedColumn(for: spectrum, yUnit: options.yUnit, policy: options.nonPositiveTransmittance)
        }
        return files(from: columns, spectra: spectra, options: options, baseName: baseName)
    }

    private static func files(
        from columns: [Column], spectra: [Spectrum], options: Options, baseName: String
    ) -> [ExportedTextFile] {
        switch options.layout {
        case .combined:
            let name = ExportFileName.sanitized(baseName, fallback: "Spectra") + "." + options.format.fileExtension
            return [ExportedTextFile(fileName: name, text: combinedTable(columns, options: options))]
        case .separateFiles:
            let names = ExportFileName.uniqued(spectra.map { ExportFileName.sanitized($0.name, fallback: "Spectrum") })
            return zip(names, columns).map { name, column in
                ExportedTextFile(fileName: name + "." + options.format.fileExtension, text: combinedTable([column], options: options))
            }
        }
    }

    /// Whether every spectrum has the same x values, so `.combined` writes a single x column.
    public static func sharesXValues(_ spectra: [Spectrum]) -> Bool {
        guard let first = spectra.first else { return true }
        return spectra.dropFirst().allSatisfy { $0.xValues == first.xValues && $0.xUnit == first.xUnit }
    }

    private struct Column {
        var name: String
        var xUnit: XUnit
        var yUnit: YUnit
        var x: [Double]
        var y: [Double]
    }

    private static func rawColumn(for spectrum: Spectrum) -> Column {
        Column(name: spectrum.name, xUnit: spectrum.xUnit, yUnit: spectrum.yUnit, x: spectrum.xValues, y: spectrum.yValues)
    }

    private static func convertedColumn(
        for spectrum: Spectrum,
        yUnit target: YUnit?,
        policy: ExportNonPositiveTransmittancePolicy
    ) throws(ProcessingError) -> Column {
        guard let target, target != spectrum.yUnit, YAxisConversion.canConvert(from: spectrum.yUnit, to: target) else {
            return rawColumn(for: spectrum)
        }
        switch policy {
        case .fail:
            let converted = try spectrum.converted(to: target)
            return rawColumn(for: converted)
        case .clip:
            // A conversion that overflows (absorbance far below zero as %T) keeps the
            // stored unit, as the plot does (`PlotYDisplay.resolve`).
            if let converted = YAxisConversion.convert(spectrum.yValues, from: spectrum.yUnit, to: target),
               converted.allSatisfy(\.isFinite) {
                return Column(name: spectrum.name, xUnit: spectrum.xUnit, yUnit: target, x: spectrum.xValues, y: converted)
            }
            return rawColumn(for: spectrum)
        }
    }

    private static func combinedTable(_ columns: [Column], options: Options) -> String {
        var writer = DelimitedTextWriter(format: options.format)
        emitRows(columns, options: options) { writer.appendRow($0) }
        return writer.text
    }

    /// Preflights the known table dimensions before converting values or allocating
    /// cells, then captures typed rows directly. No whole TSV or fallback parse.
    static func spreadsheetSheet(_ spectra: [Spectrum], options: Options, name: String) throws -> SpreadsheetWorkbook.Sheet {
        let safeName = SpreadsheetSheetName.sanitized(name)
        let points = spectra.map(\.pointCount).max() ?? 0
        guard points < SpreadsheetWorkbook.maxRows else {
            throw SpreadsheetWorkbook.Error.tooManyRows(sheet: safeName, rows: points + 1)
        }
        let shared = sharesXValues(spectra)
        let columns = shared ? spectra.count + 1 : spectra.count * 2
        guard columns <= SpreadsheetWorkbook.maxColumns else {
            throw SpreadsheetWorkbook.Error.tooManyColumns(sheet: safeName, columns: columns)
        }
        var rows: [[ExportCell]] = []
        rows.reserveCapacity(points + 1)
        let converted = try spectra.map { try convertedColumn(for: $0, yUnit: options.yUnit, policy: options.nonPositiveTransmittance) }
        try emitRows(converted, options: options) { row in
            if rows.count % 4096 == 0 { try Task.checkCancellation() }
            // Validate every row before retaining it, including the header's names.
            try SpreadsheetWorkbook.checkCellLengths(.init(name: name, rows: [row]), name: safeName, rowOffset: rows.count)
            rows.append(row)
        }
        return SpreadsheetWorkbook.Sheet(name: name, rows: rows)
    }

    private static func emitRows(_ columns: [Column], options: Options, write: ([ExportCell]) throws -> Void) rethrows {
        let style = options.numberStyle
        let shared = columns.count == 1 || columns.dropFirst().allSatisfy { $0.x == columns[0].x && $0.xUnit == columns[0].xUnit }

        // Titles carry spectrum names, so they are text cells (spreadsheet-safe);
        // values are number cells and are never altered.
        let number = { (value: Double) in ExportCell.number(style.format(value)) }
        if shared {
            try write([.text(columns[0].xUnit.exportTitle)] + columns.map { .text("\($0.name) [\($0.yUnit.exportTitle)]") })
            for i in columns[0].x.indices {
                try write([number(columns[0].x[i])] + columns.map { number($0.y[i]) })
            }
        } else {
            try write(columns.flatMap { [ExportCell.text("\($0.name) [\($0.xUnit.exportTitle)]"), .text("\($0.name) [\($0.yUnit.exportTitle)]")] })
            let rows = columns.map(\.x.count).max() ?? 0
            for i in 0..<rows {
                try write(columns.flatMap { column in
                    i < column.x.count ? [number(column.x[i]), number(column.y[i])] : [ExportCell.number(""), .number("")]
                })
            }
        }
    }
}

// MARK: - Peak lists

/// Writes picked peaks for one or more spectra as one table.
public enum PeakTableExport {
    /// The peaks of one spectrum, with what the table needs to label them.
    public struct Source: Sendable, Hashable {
        public var spectrumName: String
        public var xUnit: XUnit
        public var yUnit: YUnit
        public var peaks: [PeakList.Peak]
        /// True when the peaks were picked before the spectrum's latest processing change.
        public var isStale: Bool

        public init(spectrumName: String, xUnit: XUnit, yUnit: YUnit, peaks: [PeakList.Peak], isStale: Bool = false) {
            self.spectrumName = spectrumName
            self.xUnit = xUnit
            self.yUnit = yUnit
            self.peaks = peaks
            self.isStale = isStale
        }
    }

    public static let header = ["Spectrum", "Position", "Height", "FWHM", "Area", "X unit", "Y unit", "Up to date"]

    /// One row per peak, spectra in the given order and peaks by position, high to
    /// low for wavenumber (as the plot reads) and low to high otherwise.
    public static func table(_ sources: [Source], format: DelimitedFormat, numberStyle: ExportNumberStyle = .roundTrip) -> String {
        var writer = DelimitedTextWriter(format: format)
        writer.appendRow(header)
        for source in sources {
            let descending = source.xUnit.isConventionallyReversed
            let peaks = source.peaks.sorted { descending ? $0.position > $1.position : $0.position < $1.position }
            for peak in peaks {
                writer.appendRow([
                    .text(source.spectrumName),
                    .number(numberStyle.format(peak.position)),
                    .number(numberStyle.format(peak.height)),
                    .number(peak.fwhm.map(numberStyle.format) ?? ""),
                    .number(peak.area.map(numberStyle.format) ?? ""),
                    .text(source.xUnit.asciiSymbol),
                    .text(source.yUnit.exportTitle),
                    .text(source.isStale ? "no" : "yes"),
                ])
            }
        }
        return writer.text
    }
}

// MARK: - Band report

/// Writes the band report's groups table (docs/design/plot.md, Band report).
public enum BandReportExport {
    public static let reportHeader = [
        "Group", "Range low (cm-1)", "Range high (cm-1)", "Matched peak (cm-1)", "Confidence (%)",
        "Support", "Below threshold", "Rule", "Alternatives", "Explanation",
    ]

    /// One row per rule match, highest confidence first, then one row per peak no
    /// group used, so the file holds every number behind the labels. Confidence is
    /// calibrated on the band-rule benchmark, not a measured probability for this
    /// sample; the column says "Confidence" as the app does.
    ///
    /// With a `comparison`, a "Change" column says whether each group appears, is
    /// unchanged, shifted or overlaps compared with the before spectrum.
    public static func table(_ report: BandRuleReport, threshold: Double = 0.6, comparison: BandComparison? = nil, format: DelimitedFormat) -> String {
        var writer = DelimitedTextWriter(format: format)
        let number = ExportNumberStyle.decimals(1)
        writer.appendRow(comparison == nil ? reportHeader : reportHeader + ["Change"])
        for match in report.matches {
            let range = match.rule.primaryBands.first?.range
            var row = [
                match.rule.group,
                range.map { number.format($0.lowerBound) } ?? "",
                range.map { number.format($0.upperBound) } ?? "",
                match.primaryPeak.map { number.format($0.position) } ?? "",
                ExportNumberStyle.decimals(0).format(match.confidence * 100),
                match.supportSummary,
                match.confidence < threshold ? "yes" : "no",
                match.rule.id,
                match.alternatives.joined(separator: "; "),
                match.explanation.first ?? "",
            ]
            if let comparison { row.append(comparison.change(for: match.rule.id).title) }
            writer.appendRow(row)
        }
        for peak in report.unassignedPeaks.sorted(by: { $0.position > $1.position }) {
            let row = ["Unassigned", "", "", number.format(peak.position), "", "", "", "", "", ""]
            writer.appendRow(comparison == nil ? row : row + [""])
        }
        return writer.text
    }

    public static let assignmentHeader = [
        "Spectrum", "Group", "Position low (cm-1)", "Position high (cm-1)", "Confidence (%)", "Rule", "Edited by user",
    ]

    /// The project's stored assignments, for when no live report is open. `names`
    /// maps assignment entry ids to spectrum names (`Project.assignmentSpectrumNames`).
    public static func table(_ assignments: [BandAssignment], spectrumNames names: [UUID: String], format: DelimitedFormat) -> String {
        var writer = DelimitedTextWriter(format: format)
        let number = ExportNumberStyle.decimals(1)
        writer.appendRow(assignmentHeader)
        for assignment in assignments {
            let (low, high): (Double, Double) = switch assignment.location {
            case .position(let x): (x, x)
            case .range(let range): (range.lowerBound, range.upperBound)
            }
            writer.appendRow([
                .text(assignment.entryID.flatMap { names[$0] } ?? ""),
                .text(assignment.groupName),
                .number(number.format(low)),
                .number(number.format(high)),
                .number(assignment.confidence.map { ExportNumberStyle.decimals(0).format($0 * 100) } ?? ""),
                .text(assignment.ruleID ?? ""),
                .text(assignment.isUserEdited ? "yes" : "no"),
            ])
        }
        return writer.text
    }
}
