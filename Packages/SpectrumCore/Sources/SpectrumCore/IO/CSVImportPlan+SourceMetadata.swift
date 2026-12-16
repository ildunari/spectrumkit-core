import Foundation

extension CSVImportPlan {
    /// The notes a delimited-text import stores on its `SourceFile` (and so in an
    /// export manifest's input `metadata`): how the table was read, as confirmed in
    /// the app's mapping sheet or set with the command line's options. The app and
    /// `spectrumkit` both write these, so a project looks the same either way.
    ///
    /// Keys: `delimiter`, `decimal_separator`, `header_line` (when there is one),
    /// `first_data_line`, `x_unit`, `x_column` (one shared x column) or `x_columns`
    /// with `layout` `pairedXY` (x/y pairs), `y_columns` (1-based, in order),
    /// `y_units` (each y column's unit as imported, `YUnit` raw values, in the same
    /// order: the sheet lets the user change a column's unit), `missing_values` and
    /// `preamble`. `y_units` and the paired keys were added later; sources imported
    /// before them simply lack those keys.
    public var sourceMetadata: [String: String] {
        var metadata: [String: String] = [
            "delimiter": delimiter.rawValue,
            "decimal_separator": decimalSeparator.rawValue,
            "first_data_line": "\(firstDataLine)",
            "x_unit": xUnit.rawValue,
            "missing_values": missingValues.rawValue,
        ]
        if let line = headerLine { metadata["header_line"] = "\(line)" }
        if let x = xColumn { metadata["x_column"] = "\(x.index + 1)" }
        if layout == .pairedXY {
            metadata["layout"] = layout.rawValue
            metadata["x_columns"] = columns.filter { $0.role == .x }.map { "\($0.index + 1)" }.joined(separator: ",")
        }
        metadata["y_columns"] = yColumns.map { "\($0.index + 1)" }.joined(separator: ",")
        metadata["y_units"] = yColumns.map(\.yUnit.rawValue).joined(separator: ",")
        if !preamble.isEmpty { metadata["preamble"] = preamble.joined(separator: "\n") }
        return metadata
    }
}
