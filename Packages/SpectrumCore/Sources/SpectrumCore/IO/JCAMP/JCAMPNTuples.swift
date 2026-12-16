import Foundation

/// Turns an infrared `##NTUPLES` block into one ordinary block per `##PAGE`.
///
/// An NTUPLES block stores several spectra on one axis (a time series, a set of
/// temperatures) as pages. The block lists its variables in columns:
///
///     ##NTUPLES= INFRARED SPECTRUM
///     ##VAR_NAME= WAVENUMBER, ABSORBANCE, PAGE NUMBER
///     ##SYMBOL= X, Y, N
///     ##UNITS= 1/CM, ABSORBANCE,
///     ##FIRST= 4000, , 1
///     ##LAST= 400, , 3
///     ##FACTOR= 1, 0.001, 1
///     ##VAR_DIM= 1801, 1801, 3
///     ##PAGE= N=1
///     ##DATA TABLE= (X++(Y..Y)), XYDATA
///     …
///     ##END NTUPLES= INFRARED SPECTRUM
///
/// Each page becomes a block with XUNITS, YUNITS, FIRSTX, LASTX, XFACTOR, YFACTOR and
/// NPOINTS taken from the columns its table names, and is then decoded like any
/// other block. Labels a page sets itself (its own `##NPOINTS` or `##FIRSTX`) win.
///
/// Limited on purpose: only NTUPLES whose type says INFRARED or IR SPECTRUM, with a table of one
/// x and one y variable in `(X++(Y..Y))` or `(XY..XY)` form. NMR pages (real and
/// imaginary parts) and mass spectra are rejected as unsupported.
enum JCAMPNTuples {
    static func pageBlocks(_ block: JCAMPDXReader.RawBlock) throws(JCAMPDXError) -> [JCAMPDXReader.RawBlock] {
        guard let kind = block.value(for: "NTUPLES"), isInfrared(kind) else {
            throw .unsupportedFeature("NTUPLES")
        }
        let symbols = columns(block, "SYMBOL").map { $0.uppercased() }
        guard !symbols.isEmpty else { throw .missingHeader("SYMBOL") }
        guard !block.pages.isEmpty else { throw .missingData }

        let title = block.value(for: "TITLE").flatMap { $0.isEmpty ? nil : $0 }
        return try block.pages.map { (page: JCAMPDXReader.RawBlock) throws(JCAMPDXError) -> JCAMPDXReader.RawBlock in
            guard let table = page.dataLabel == nil ? nil : page.dataForm else { throw .missingData }
            let (form, label, x, y) = try parseTable(table)
            guard let xColumn = symbols.firstIndex(of: x), let yColumn = symbols.firstIndex(of: y) else {
                throw .missingHeader("SYMBOL")
            }
            var result = JCAMPDXReader.RawBlock()
            // The block's own labels first (metadata), minus TITLE, which is rebuilt, and
            // the NTUPLES markers, which the decoder would reject.
            result.labels = block.labels.filter { !["TITLE", "NTUPLES", "ENDNTUPLES"].contains($0.key) }
            result.labels.append(("NTUPLES TYPE", "NTUPLESTYPE", kind))
            let pageName = page.value(for: "PAGE").map { "page \($0)" } ?? "page"
            let synthesized: [(String, String?)] = [
                ("TITLE", [title, pageName].compactMap { $0 }.joined(separator: " – ")),
                ("DATATYPE", kind),
                ("XUNITS", column(block, "UNITS", xColumn)),
                ("YUNITS", column(block, "UNITS", yColumn)),
                ("FIRSTX", column(block, "FIRST", xColumn)),
                ("LASTX", column(block, "LAST", xColumn)),
                ("XFACTOR", column(block, "FACTOR", xColumn)),
                ("YFACTOR", column(block, "FACTOR", yColumn)),
                ("NPOINTS", column(block, "VARDIM", yColumn)),
            ]
            for case let (key, value?) in synthesized where !value.isEmpty {
                result.labels.append((key, key, value))
            }
            result.labels += page.labels
            result.dataLabel = label
            result.dataForm = form
            result.dataLines = page.dataLines
            return result
        }
    }

    /// `INFRARED SPECTRUM`, or `IR SPECTRUM` as the NTUPLES vocabulary also spells it.
    static func isInfrared(_ kind: String) -> Bool {
        let words = kind.uppercased().split(whereSeparator: { !$0.isLetter })
        return words.contains("INFRARED") || words.contains("IR")
    }

    /// `(X++(Y..Y)), XYDATA` → the form spelled with Y (as `JCAMPDXReader` decodes
    /// it), the data label, and the x and y symbols.
    static func parseTable(_ value: String) throws(JCAMPDXError) -> (form: String, label: String, x: String, y: String) {
        let compact = value.filter { !$0.isWhitespace }.uppercased()
        let parts = compact.split(separator: ",", maxSplits: 1).map(String.init)
        let form = parts.first ?? ""
        let label = parts.count > 1 ? (parts[1].contains("POINTS") ? "XYPOINTS" : "XYDATA") : "XYDATA"
        // (X++(Y..Y)): x before "++", y inside the inner parentheses.
        if form.hasPrefix("("), let plus = form.range(of: "++("), form.hasSuffix("))") {
            let x = String(form[form.index(after: form.startIndex)..<plus.lowerBound])
            let inner = form[plus.upperBound..<form.index(form.endIndex, offsetBy: -2)]
            let y = String(inner.split(separator: ".").first ?? "")
            guard !x.isEmpty, !y.isEmpty, inner == "\(y)..\(y)" else { throw .unsupportedDataForm(value) }
            return ("(X++(Y..Y))", label, x, y)
        }
        // (XY..XY): two single-letter symbols repeated.
        if form.hasPrefix("("), form.hasSuffix(")") {
            let body = form.dropFirst().dropLast()
            let halves = body.components(separatedBy: "..")
            if halves.count == 2, halves[0] == halves[1], halves[0].count == 2 {
                let symbols = Array(halves[0]).map(String.init)
                return ("(XY..XY)", "XYPOINTS", symbols[0], symbols[1])
            }
        }
        throw .unsupportedDataForm(value)
    }

    /// A comma-separated column list such as `##UNITS= 1/CM, ABSORBANCE,`, which may
    /// run over several lines.
    private static func columns(_ block: JCAMPDXReader.RawBlock, _ key: String) -> [String] {
        guard let value = block.value(for: key) else { return [] }
        return value.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func column(_ block: JCAMPDXReader.RawBlock, _ key: String, _ index: Int) -> String? {
        let values = columns(block, key)
        return values.indices.contains(index) ? values[index] : nil
    }
}
