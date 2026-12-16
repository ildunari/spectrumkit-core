import Foundation

/// Recognises and reads tables of x/y column pairs, the layout
/// ``SpectrumTableExport`` writes when combined spectra are on different x grids:
///
///     A [Wavenumber (cm-1)],A [Absorbance],B [Wavenumber (cm-1)],B [Absorbance]
///     4000.0,0.1,1000.0,5.0
///     3000.0,0.2,900.0,6.0
///     2000.0,0.3,,
///
/// so that file imports back as the spectra it came from.
enum CSVPairedLayout {
    /// True when there are at least two pairs and, in every pair, the x header
    /// is "Name [x quantity]" and the y header "Name [...]" with the same name.
    /// The pairs may name different x units (a wavenumber spectrum next to a
    /// wavelength one); each spectrum then takes its own pair's unit.
    static func matches(headers: [String?], isNumeric: [Bool]) -> Bool {
        guard headers.count >= 4, headers.count.isMultiple(of: 2), isNumeric.allSatisfy({ $0 }) else { return false }
        for start in stride(from: 0, to: headers.count, by: 2) {
            guard let x = headers[start].flatMap(nameAndBracket),
                  let y = headers[start + 1].flatMap(nameAndBracket),
                  x.name == y.name,
                  headerXUnit(headers[start]) != nil
            else { return false }
        }
        return true
    }

    /// The x unit an exported x title such as "A [Wavenumber (cm-1)]" names.
    static func headerXUnit(_ header: String?) -> XUnit? {
        guard let bracket = header.flatMap(nameAndBracket)?.bracket,
              CSVUnitGuesser.headerNamesX(bracket) else { return nil }
        return CSVUnitGuesser.xUnitFromHeader(CSVUnitGuesser.normalized(bracket))
    }

    /// True when a paired plan's x headers all name a unit and not the same one;
    /// false when they agree, so the plan's `xUnit` applies.
    static func hasMixedXUnits(_ plan: CSVImportPlan) -> Bool {
        guard plan.layout == .pairedXY else { return false }
        let units = plan.columns.filter { $0.role == .x }.map { headerXUnit($0.header) }
        return units.count > 1 && units.allSatisfy { $0 != nil } && Set(units).count > 1
    }

    /// The name part of an exported y title such as "B, dried [Absorbance]", or
    /// nil when the header does not end in one of ``YUnit``'s export titles. The
    /// export's spreadsheet-safety `'` is removed, so "'=control [Absorbance]"
    /// gives "=control" (``ExportCell/formulaUnescaped(_:)``).
    static func exportedName(_ header: String) -> String? {
        guard let parts = nameAndBracket(header),
              YUnit.allCases.contains(where: { $0.exportTitle == parts.bracket }) else { return nil }
        return ExportCell.formulaUnescaped(parts.name)
    }

    /// One spectrum per y column, each on the nearest x column to its left. Rows
    /// below the last filled cell of a pair are its padding and are left out;
    /// other empty cells follow the plan's missing-value policy.
    static func spectra(from plan: CSVImportPlan) throws(CSVImportError) -> [Spectrum] {
        let yColumns = plan.yColumns
        guard !yColumns.isEmpty else { throw .noYColumns }
        // Mixed x units come from each pair's header; otherwise the plan's
        // (possibly user-chosen) unit is used for every pair.
        let perPairUnits = hasMixedXUnits(plan)
        var spectra: [Spectrum] = []
        for column in yColumns {
            guard let xIndex = plan.columns.last(where: { $0.role == .x && $0.index < column.index })?.index else {
                throw .noXColumn
            }
            let filled = plan.rows.lastIndex { cells in
                !CSVNumberParser.isMissing(cells[xIndex]) || !CSVNumberParser.isMissing(cells[column.index])
            }
            var xs: [Double] = [], ys: [Double] = [], lines: [Int] = []
            for row in plan.rows.indices.prefix(filled.map { $0 + 1 } ?? 0) {
                let cells = plan.rows[row], line = plan.rowLines[row]
                guard let x = try CSVImporter.cellValue(cells[xIndex], line: line, column: xIndex, plan: plan),
                      let y = try CSVImporter.cellValue(cells[column.index], line: line, column: column.index, plan: plan)
                else { continue }
                xs.append(x)
                ys.append(y)
                lines.append(line)
            }
            guard !xs.isEmpty else { throw .emptySpectrum(column: column.index) }
            let xUnit = perPairUnits ? headerXUnit(plan.columns.first { $0.index == xIndex }?.header) ?? plan.xUnit : plan.xUnit
            try CSVImporter.checkMonotonic(xs, lines: lines)
            do {
                spectra.append(try Spectrum(
                    name: column.name, xValues: xs, yValues: ys, xUnit: xUnit, yUnit: column.yUnit))
            } catch {
                throw .invalidSpectrum(column: column.index, error)
            }
        }
        return spectra
    }

    /// Splits "Name [Bracket]" at its last " [".
    private static func nameAndBracket(_ header: String) -> (name: String, bracket: String)? {
        guard header.hasSuffix("]"), let open = header.range(of: " [", options: .backwards) else { return nil }
        let bracket = header[open.upperBound..<header.index(before: header.endIndex)]
        return (String(header[..<open.lowerBound]), String(bracket))
    }
}
