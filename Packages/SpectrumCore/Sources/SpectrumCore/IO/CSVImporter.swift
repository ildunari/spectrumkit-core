import Foundation

/// Reads CSV and TSV spectra in two steps, so the app can show what it found
/// before anything is imported:
///
/// 1. `plan(text:sourceName:options:)` detects the delimiter, decimal mark,
///    header row, x column, y columns (one spectrum each) and likely units.
/// 2. After the user confirms or edits the plan, `spectra(from:)` builds one
///    `Spectrum` per y column, keeping the file's point order and exact values.
public enum CSVImporter {
    /// Plans an import from file bytes. See `plan(text:sourceName:options:)`.
    public static func plan(
        data: Data,
        sourceName: String,
        options: CSVImportOptions = CSVImportOptions()
    ) throws(CSVImportError) -> CSVImportPlan {
        try plan(text: CSVTextReader.decode(data), sourceName: sourceName, options: options)
    }

    /// Plans an import from text.
    ///
    /// - Parameters:
    ///   - sourceName: The file name without its extension. It names the spectrum
    ///     when the file has one y column, and prefixes unnamed columns otherwise.
    ///   - options: Overrides for anything the detection got wrong.
    public static func plan(
        text: String,
        sourceName: String,
        options: CSVImportOptions = CSVImportOptions()
    ) throws(CSVImportError) -> CSVImportPlan {
        let text = CSVTextReader.strippingBOM(text)
        let format = try CSVFormatDetector.detect(
            text, delimiter: options.delimiter, decimal: options.decimalSeparator)
        let decimal = format.decimal
        let records = try CSVTextReader.records(text, delimiter: format.delimiter)

        // Locate the header and the numeric block.
        let headerIndex: Int?
        let dataStart: Int
        switch options.header {
        case .line(let line):
            guard line >= 1, line <= records.count else { throw .headerLineOutOfRange(line: line) }
            headerIndex = line - 1
            dataStart = line
        case .automatic, .none:
            guard let first = records.firstIndex(where: { CSVFormatDetector.isNumericRow($0, decimal: decimal) })
            else { throw .noNumericData }
            dataStart = first
            if case .none = options.header {
                headerIndex = nil
            } else {
                // The header is the last non-blank line above the numbers, if it
                // has at least two cells and is mostly text.
                headerIndex = records[..<first].lastIndex(where: { !$0.isEmpty }).flatMap { index in
                    let record = records[index]
                    let text = record.count - CSVFormatDetector.numericCellCount(record, decimal: decimal)
                    return record.count >= 2 && text * 2 > record.count ? index : nil
                }
            }
        }

        // Trailing rows with no numbers at all are a footer, not bad data.
        var dataEnd = records.count
        while dataEnd > dataStart,
              CSVFormatDetector.numericCellCount(records[dataEnd - 1], decimal: decimal) == 0 {
            dataEnd -= 1
        }

        var rows: [[String]] = []
        var rowLines: [Int] = []
        for index in dataStart..<dataEnd where !records[index].isEmpty {
            rows.append(records[index])
            rowLines.append(index + 1)
        }
        guard !rows.isEmpty else { throw .noNumericData }
        let columnCount = rows.map(\.count).max()!
        guard columnCount >= 2 else { throw .tooFewColumns }
        rows = rows.map { $0.count < columnCount ? $0 + Array(repeating: "", count: columnCount - $0.count) : $0 }

        let headers: [String?] = (0..<columnCount).map { column in
            guard let headerIndex, column < records[headerIndex].count else { return nil }
            let text = records[headerIndex][column]
            return text.isEmpty ? nil : text
        }
        let preambleEnd = headerIndex ?? dataStart
        let preamble = records[..<preambleEnd].filter { !$0.isEmpty }.map(lineText)
        let trailer = records[dataEnd...].filter { !$0.isEmpty }.map(lineText)

        // Describe each column.
        let numericValues: [[Double]] = (0..<columnCount).map { column in
            rows.compactMap { CSVNumberParser.number($0[column], decimal: decimal) }
        }
        let isNumeric: [Bool] = (0..<columnCount).map { column in
            let filled = rows.filter { !CSVNumberParser.isMissing($0[column]) }.count
            return !numericValues[column].isEmpty && numericValues[column].count * 2 >= filled
        }

        // SpectrumKit's own combined export of spectra on different x grids writes
        // x/y pairs; read those back as pairs rather than as one x and many y.
        let paired = CSVPairedLayout.matches(headers: headers, isNumeric: isNumeric)
        let xIndex = paired ? 0 : CSVUnitGuesser.xColumnIndex(headers: headers, isNumeric: isNumeric)
        let xGuess = CSVUnitGuesser.xUnit(
            header: headers[xIndex], values: numericValues[xIndex], defaultUnit: options.defaultXUnit)

        let yIndices = (0..<columnCount).filter {
            paired ? !$0.isMultiple(of: 2)
                : $0 != xIndex && isNumeric[$0] && !CSVUnitGuesser.looksLikeIndexColumn(headers[$0])
        }
        let columns = (0..<columnCount).map { index -> CSVColumn in
            let isX = paired ? index.isMultiple(of: 2) : index == xIndex
            let role: CSVColumnRole = isX ? .x : (yIndices.contains(index) ? .y : .ignored)
            let yGuess = CSVUnitGuesser.yUnit(
                header: headers[index], values: numericValues[index], defaultUnit: options.defaultYUnit)
            return CSVColumn(
                index: index,
                header: headers[index],
                isNumeric: isNumeric[index],
                preview: rows.prefix(5).map { $0[index] },
                role: role,
                name: spectrumName(
                    header: headers[index], column: index, sourceName: sourceName,
                    isOnlyYColumn: yIndices == [index]),
                yUnit: yGuess.unit,
                yUnitSource: yGuess.source)
        }

        return CSVImportPlan(
            sourceName: sourceName,
            delimiter: format.delimiter,
            decimalSeparator: decimal,
            headerLine: headerIndex.map { $0 + 1 },
            firstDataLine: rowLines[0],
            preamble: preamble,
            trailer: trailer,
            columns: columns,
            xUnit: xGuess.unit,
            xUnitSource: xGuess.source,
            missingValues: .reject,
            layout: paired ? .pairedXY : .sharedX,
            rows: rows,
            rowLines: rowLines)
    }

    /// Builds one spectrum per y column from a confirmed plan.
    ///
    /// Points keep the file's order (FTIR exports often run high to low) and the
    /// exact values the text spells out. x must be strictly increasing or strictly
    /// decreasing; uneven spacing is fine. A `.pairedXY` plan reads each y column
    /// against its own x column.
    public static func spectra(from plan: CSVImportPlan) throws(CSVImportError) -> [Spectrum] {
        let xColumns = plan.columns.filter { $0.role == .x }
        guard !xColumns.isEmpty else { throw .noXColumn }
        if plan.layout == .pairedXY, xColumns.count > 1 { return try CSVPairedLayout.spectra(from: plan) }
        guard xColumns.count == 1 else { throw .multipleXColumns }
        let xIndex = xColumns[0].index
        if plan.xUnitSource != .header, let header = xColumns[0].header, CSVUnitGuesser.namesElectronEnergy(header) {
            throw .electronEnergyAxis(header: header)
        }
        let yColumns = plan.yColumns
        guard !yColumns.isEmpty else { throw .noYColumns }

        // Read x, dropping rows with a missing x when the policy allows.
        var keptRows: [Int] = []
        var xValues: [Double] = []
        for (row, cells) in plan.rows.enumerated() {
            guard let x = try cellValue(cells[xIndex], line: plan.rowLines[row], column: xIndex, plan: plan) else {
                continue
            }
            keptRows.append(row)
            xValues.append(x)
        }
        try checkMonotonic(xValues, lines: keptRows.map { plan.rowLines[$0] })

        var spectra: [Spectrum] = []
        for column in yColumns {
            var xs: [Double] = []
            var ys: [Double] = []
            xs.reserveCapacity(xValues.count)
            ys.reserveCapacity(xValues.count)
            for (position, row) in keptRows.enumerated() {
                let line = plan.rowLines[row]
                guard let y = try cellValue(plan.rows[row][column.index], line: line, column: column.index, plan: plan)
                else { continue }
                xs.append(xValues[position])
                ys.append(y)
            }
            guard !xs.isEmpty else { throw .emptySpectrum(column: column.index) }
            do {
                spectra.append(try Spectrum(
                    name: column.name, xValues: xs, yValues: ys, xUnit: plan.xUnit, yUnit: column.yUnit))
            } catch {
                throw .invalidSpectrum(column: column.index, error)
            }
        }
        return spectra
    }

    /// The cell's number, `nil` for a missing cell the policy lets us skip, or an error.
    static func cellValue(
        _ cell: String, line: Int, column: Int, plan: CSVImportPlan
    ) throws(CSVImportError) -> Double? {
        if let value = CSVNumberParser.number(cell, decimal: plan.decimalSeparator) { return value }
        guard CSVNumberParser.isMissing(cell) else {
            throw .nonNumericValue(line: line, column: column, text: cell)
        }
        switch plan.missingValues {
        case .reject: throw .missingValue(line: line, column: column)
        case .skipPoint: return nil
        }
    }

    static func checkMonotonic(_ values: [Double], lines: [Int]) throws(CSVImportError) {
        var direction: XOrder?
        for i in values.indices.dropFirst() {
            let previous = values[i - 1]
            let current = values[i]
            if current == previous { throw .duplicateX(line: lines[i], value: current) }
            let step: XOrder = current > previous ? .ascending : .descending
            if direction == nil {
                direction = step
            } else if step != direction {
                throw .unsortedX(line: lines[i])
            }
        }
    }

    /// A non-data line for display: its non-empty cells, space-separated.
    private static func lineText(_ record: [String]) -> String {
        record.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The y column's spectrum name. A header in the export's "Name [Unit]" form
    /// gives back just the name, so an export re-imports under its own names.
    private static func spectrumName(header: String?, column: Int, sourceName: String, isOnlyYColumn: Bool) -> String {
        if isOnlyYColumn { return sourceName }
        if let header { return CSVPairedLayout.exportedName(header) ?? header }
        return "\(sourceName) (column \(column + 1))"
    }
}
