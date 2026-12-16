import Foundation

// Text the app puts on the clipboard for spreadsheets: tab-separated, a header row,
// numbers with a "." decimal mark and no grouping, as the TSV export writes them.
// Column titles follow the export ("Name [Absorbance]"), so pasting the text back
// into SpectrumKit (`PastedTable`) gives back the names and units.

/// Tab-separated tables for Edit > Copy Cursor Values and Copy Data.
public enum ClipboardText {
    /// One spectrum's value at the cursor: nil where the cursor is outside it.
    public struct CursorValue: Sendable, Hashable {
        public var name: String
        public var yUnit: YUnit
        public var value: Double?

        public init(name: String, yUnit: YUnit, value: Double?) {
            self.name = name
            self.yUnit = yUnit
            self.value = value
        }
    }

    /// A header row naming x and each spectrum, then one row: the cursor's x and
    /// each spectrum's y there. A spectrum the cursor is outside gets an empty cell.
    public static func cursorValues(
        x: Double, xUnit: XUnit, values: [CursorValue], numberStyle: ExportNumberStyle = .roundTrip
    ) -> String {
        var writer = DelimitedTextWriter(format: .tsv)
        writer.appendRow([ExportCell.text(xUnit.exportTitle)] + values.map { .text("\($0.name) [\($0.yUnit.exportTitle)]") })
        writer.appendRow([ExportCell.number(numberStyle.format(x))] + values.map { .number($0.value.map(numberStyle.format) ?? "") })
        return writer.text
    }

    /// The spectra's x and y columns as the combined TSV export writes them: one
    /// shared x column when every spectrum has the same x values, otherwise an x
    /// and a y column per spectrum. `yUnit` converts y where possible
    /// (``SpectrumTableExport/Options/yUnit``). Empty text for no spectra.
    public static func spectraTable(_ spectra: [Spectrum], yUnit: YUnit? = nil) -> String {
        let options = SpectrumTableExport.Options(format: .tsv, layout: .combined, yUnit: yUnit)
        return SpectrumTableExport.files(for: spectra, options: options).first?.text ?? ""
    }
}
