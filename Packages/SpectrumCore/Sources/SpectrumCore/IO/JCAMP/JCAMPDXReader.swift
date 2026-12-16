import Foundation

/// A decoded JCAMP-DX file: one spectrum per data block, each with the header
/// values its block carries.
public struct JCAMPDXFile: Sendable, Hashable {
    public struct Block: Sendable, Hashable {
        public let spectrum: Spectrum
        /// Every `##LABEL=` in the block, keyed by the label as written (for example
        /// `TITLE`, `DATA TYPE`, `$CORRECTIONDATE`), plus the reader's own notes
        /// listed on ``JCAMPDXReader``.
        public let metadata: [String: String]
    }

    public let blocks: [Block]
    /// Headers of blocks that hold no table, such as a LINK file's outer block
    /// (`DATA TYPE=LINK`, `BLOCKS`, `ORIGIN`). Empty for a single-block file.
    public let linkMetadata: [String: String]

    public var spectra: [Spectrum] { blocks.map(\.spectrum) }
    /// The first block's metadata; the whole file's for the usual single-block file.
    public var metadata: [String: String] { blocks.first?.metadata ?? [:] }

    /// What a project's source record keeps: block 1's headers, the LINK block's under
    /// `link: `, and every later block's under `block N: ` with `block_count`. The app
    /// and the command-line tool both store this.
    public var sourceMetadata: [String: String] {
        var result = metadata
        for (key, value) in linkMetadata { result["link: \(key)"] = value }
        guard blocks.count > 1 else { return result }
        result["block_count"] = "\(blocks.count)"
        for (index, block) in blocks.enumerated().dropFirst() {
            for (key, value) in block.metadata { result["block \(index + 1): \(key)"] = value }
        }
        return result
    }
}

public enum JCAMPDXError: Error, Equatable, Sendable {
    /// The text does not start with a `##` label.
    case notJCAMPDX
    /// No block holds an `##XYDATA`, `##XYPOINTS` or `##PEAK TABLE` table.
    case missingData
    /// A table form other than `(X++(Y..Y))`, `(XY..XY)`, `(XYW..XYW)` or `(XYM..XYM)`.
    case unsupportedDataForm(String)
    /// A JCAMP-DX feature this reader does not decode, such as `NTUPLES`.
    case unsupportedFeature(String)
    /// The x unit is not one ``XUnit`` covers, such as `HZ` for NMR.
    case unsupportedXUnit(String)
    /// A header the x axis cannot be built without.
    case missingHeader(String)
    /// A data line holds something that is not a JCAMP-DX number, or uses a
    /// compression token where it cannot apply. `line` counts from 1.
    case invalidData(line: Int)
    /// A DIF line's first y disagrees with the previous line's last y, which means
    /// the data is damaged or was decoded wrong.
    case checkValueMismatch(line: Int)
    /// A `?` placeholder for a missing value.
    case missingValue(line: Int)
    /// `##NPOINTS` disagrees with the number of values in the table.
    case pointCountMismatch(declared: Int, decoded: Int)
    /// The table expands to more values than `##NPOINTS` (or, without it, ten
    /// million) allows, for example through a huge DUP count in a damaged file.
    case tooManyPoints(limit: Int)
    /// A header that must be a number, such as `XFACTOR` or `NPOINTS`, holds
    /// something else (a decimal comma, a truncated value, an out-of-range count).
    case invalidHeader(String)
    /// The x written at the start of a data line is not where the header's x axis
    /// puts that line's first point, so a line is missing, repeated or out of order.
    case xCheckMismatch(line: Int)
    /// A LINK block's `##BLOCKS` count is larger than the number of blocks that
    /// follow it, so the file was cut short.
    case blockCountMismatch(declared: Int, found: Int)
    case invalidSpectrum(SpectrumError)
}

/// Reads JCAMP-DX 4.24 and 5.x infrared files (`.dx`, `.jdx`, `.jcamp`).
///
/// Supported:
/// - `##XYDATA=(X++(Y..Y))` in AFFN, PAC, SQZ, DIF and DUP forms (see ``ASDFDecoder``),
///   with XFACTOR and YFACTOR.
/// - `##XYPOINTS` and `##PEAK TABLE` in `(XY..XY)`, `(XYW..XYW)` and `(XYM..XYM)` form.
///   Only x and y are kept, so a peak table becomes a spectrum of its peak tops.
/// - Several blocks in one file (a LINK file): each block with data becomes a spectrum.
///
/// - Infrared `##NTUPLES` files (several spectra as pages, such as a time series):
///   each page becomes a spectrum (see `JCAMPNTuples.swift`).
///
/// Not supported: other `##NTUPLES` data (NMR real and imaginary pages, mass
/// spectra), `##RADATA` interferograms, and x units other than wavenumber,
/// nanometres and micrometres.
///
/// Choices where files disagree with the standard or with themselves:
/// - The x values are spaced evenly from `##FIRSTX` to `##LASTX`, as the standard
///   defines them. The x written at the start of each line is rounded in several
///   writers, so it only serves as a check: a line that starts more than about half a
///   point away from where the header puts it (a missing or repeated line) is an
///   error. Without LASTX, FIRSTX plus `##DELTAX` steps is used.
/// - Damaged files fail instead of hanging: a header that should be a number but is
///   not (`YFACTOR=0,001`) is an error, and no table may expand past `##NPOINTS`
///   (ten million without it).
/// - `##FIRSTY`, `##MINY` and `##MAXY` are kept as metadata but not checked; real
///   exports often get them wrong (a PerkinElmer file gives FIRSTY in percent while
///   its data is a fraction).
/// - Transmittance stored as a fraction (all values at or below 2) is multiplied by
///   100, because ``YUnit/transmittancePercent`` runs from 0 to 100. The metadata then
///   holds `y_scaled_to_percent = true`.
///
/// Reader notes added to the metadata: `data_label` (`XYDATA`, `XYPOINTS` or
/// `PEAK TABLE`), `data_form` (such as `(X++(Y..Y))`) and `y_scaled_to_percent`.
public enum JCAMPDXReader {
    public static let fileExtensions = ["dx", "jdx", "jcamp"]

    /// True when the text starts (after a byte-order mark and blank space) with a
    /// `##` label and names JCAMP-DX or a title in its first lines.
    public static func canRead(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        let trimmed = head.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
        guard trimmed.hasPrefix("##") else { return false }
        // A whole labelled record such as ##TITLE= or ##JCAMP-DX=, not just the text
        // "##TITLE" somewhere (a CSV header "##TITLE,x,y" is not JCAMP-DX).
        for line in trimmed.split(whereSeparator: \.isNewline) {
            let body = line.drop { $0 == " " || $0 == "\t" }
            guard body.hasPrefix("##"), let equals = body.firstIndex(of: "=") else { continue }
            let key = normalizedKey(String(body[body.index(body.startIndex, offsetBy: 2)..<equals]))
            if key == "TITLE" || key.hasPrefix("JCAMP") { return true }
        }
        return false
    }

    /// Decodes a whole file.
    /// - Parameter name: the display name, usually the file name without its
    ///   extension. When nil, the block's `##TITLE` is used. In a file with several
    ///   data blocks each spectrum is named after the file and its block title.
    public static func read(_ data: Data, name: String? = nil) throws(JCAMPDXError) -> JCAMPDXFile {
        // Older instrument software writes Latin-1 (a degree sign or µ in a comment).
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return try read(text: text, name: name)
    }

    public static func read(text: String, name: String? = nil) throws(JCAMPDXError) -> JCAMPDXFile {
        let rawBlocks = try parseBlocks(text)
        // Checked across every block, so a LINK file never drops an NTUPLES or RADATA
        // (interferogram) child and imports only half the acquisition.
        if rawBlocks.contains(where: { $0.value(for: "RADATA") != nil }) {
            throw .unsupportedFeature("RADATA")
        }
        // Infrared NTUPLES pages become ordinary blocks; anything else (NMR, mass
        // spectra) is rejected there.
        var expanded: [RawBlock] = []
        for raw in rawBlocks {
            expanded += raw.value(for: "NTUPLES") == nil ? [raw] : try JCAMPNTuples.pageBlocks(raw)
        }
        let dataBlocks = expanded.filter { $0.dataLabel != nil }
        guard !dataBlocks.isEmpty else { throw .missingData }

        // A LINK block declares how many blocks follow it; fewer means a cut-off file.
        // Blocks without a table (a structure, say) still count.
        let linkIndex = rawBlocks.firstIndex { $0.dataLabel == nil && $0.value(for: "BLOCKS") != nil }
        if let linkIndex, let declared = try rawBlocks[linkIndex].count(for: "BLOCKS") {
            let found = rawBlocks.count - linkIndex - 1
            if found < declared { throw .blockCountMismatch(declared: declared, found: found) }
        }

        var blocks: [JCAMPDXFile.Block] = []
        for (index, raw) in dataBlocks.enumerated() {
            let title = raw.value(for: "TITLE").flatMap { $0.isEmpty ? nil : $0 }
            let spectrumName: String
            if dataBlocks.count == 1 {
                spectrumName = name ?? title ?? "JCAMP-DX spectrum"
            } else {
                let blockName = title ?? "block \(index + 1)"
                spectrumName = name.map { "\($0) – \(blockName)" } ?? blockName
            }
            blocks.append(try decode(raw, name: spectrumName))
        }
        // Only the outer LINK block, so a structure child's TITLE or ORIGIN does not
        // overwrite the outer values.
        var linkMetadata: [String: String] = [:]
        if let linkIndex {
            for entry in rawBlocks[linkIndex].labels { linkMetadata[entry.label] = entry.value }
        }
        return JCAMPDXFile(blocks: blocks, linkMetadata: linkMetadata)
    }

    // MARK: - Blocks

    struct RawBlock {
        var labels: [(label: String, key: String, value: String)] = []
        var dataLabel: String?
        var dataForm = ""
        var dataLines: [(number: Int, text: Substring)] = []
        /// The `##PAGE=` sections of an `##NTUPLES` block, each with its own labels
        /// and `##DATA TABLE` (see `JCAMPNTuples.swift`).
        var pages: [RawBlock] = []

        var isEmpty: Bool { labels.isEmpty && dataLabel == nil && pages.isEmpty }

        /// The last value given for a label, compared the JCAMP-DX way: case, spaces,
        /// dashes, slashes and underscores are ignored.
        func value(for key: String) -> String? {
            labels.last { $0.key == key }?.value
        }

        /// Nil when the label is absent; an error when it is present but not a finite number.
        func number(for key: String) throws(JCAMPDXError) -> Double? {
            guard let entry = labels.last(where: { $0.key == key }) else { return nil }
            guard let number = Double(entry.value.trimmingCharacters(in: .whitespaces)), number.isFinite else {
                throw .invalidHeader(entry.label)
            }
            return number
        }

        /// A whole, non-negative count such as NPOINTS.
        func count(for key: String) throws(JCAMPDXError) -> Int? {
            guard let number = try number(for: key) else { return nil }
            guard number >= 0, number <= Double(Int32.max), number.rounded() == number else {
                throw .invalidHeader(labels.last { $0.key == key }?.label ?? key)
            }
            return Int(number)
        }
    }

    /// `DATA TYPE`, `DATATYPE` and `data_type` all become `DATATYPE`.
    static func normalizedKey(_ label: String) -> String {
        String(label.uppercased().filter { !" -/_\t".contains($0) })
    }

    private static let dataKeys: [String: String] = [
        "XYDATA": "XYDATA", "XYPOINTS": "XYPOINTS", "PEAKTABLE": "PEAK TABLE",
    ]

    static func parseBlocks(_ text: String) throws(JCAMPDXError) -> [RawBlock] {
        var blocks: [RawBlock] = []
        var current = RawBlock()
        var inData = false
        var sawLabel = false
        // Every ##TITLE= opens a block and every ##END= closes one; a LINK block stays
        // open around its children.
        var openBlocks = 0
        // The NTUPLES page being read; its labels and table go to the page, not the block.
        var page: RawBlock?
        // True between ##NTUPLES= and ##END NTUPLES=.
        var ntuplesOpen = false

        func closePage() {
            if let open = page { current.pages.append(open) }
            page = nil
        }

        func close() {
            closePage()
            if !current.isEmpty { blocks.append(current) }
            current = RawBlock()
            inData = false
        }

        var lineNumber = 0
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            lineNumber += 1
            let content = stripComment(line)
            let trimmed = content.drop { $0 == "\u{FEFF}" || $0 == " " || $0 == "\t" }

            guard trimmed.hasPrefix("##") else {
                if !sawLabel {
                    if trimmed.isEmpty { continue }
                    throw .notJCAMPDX
                }
                if inData {
                    if page != nil { page?.dataLines.append((lineNumber, content)) } else { current.dataLines.append((lineNumber, content)) }
                } else if !trimmed.isEmpty, page != nil {
                    // A page label continued on the next line.
                    if let last = page?.labels.indices.last { page?.labels[last].value.appendLine(trimmed) }
                    // `##DATA TABLE=` with its form on the next line: the table starts after it.
                    if page?.labels.last?.key == "DATATABLE", page?.dataForm.isEmpty == true {
                        page?.dataForm = String(trimmed)
                        inData = true
                    }
                } else if !trimmed.isEmpty, let last = current.labels.indices.last {
                    // A value continued on the next line, such as ##$CORRECTIONDATE.
                    current.labels[last].value.appendLine(trimmed)
                }
                continue
            }
            sawLabel = true
            let body = trimmed.dropFirst(2)
            let label: Substring
            let value: Substring
            if let equals = body.firstIndex(of: "=") {
                label = body[..<equals]
                value = body[body.index(after: equals)...]
            } else {
                label = body
                value = ""
            }
            let labelText = label.trimmingCharacters(in: .whitespaces)
            let valueText = value.trimmingCharacters(in: .whitespaces)
            let key = normalizedKey(labelText)

            if key == "TITLE" {
                if !current.isEmpty { close() }
                openBlocks += 1
            }
            if key == "END" {
                // An NTUPLES block must close its pages before the block ends.
                if ntuplesOpen { throw .missingHeader("END NTUPLES") }
                close()
                openBlocks = max(0, openBlocks - 1)
                continue
            }
            inData = false
            if key == "NTUPLES" { ntuplesOpen = true }
            if current.value(for: "NTUPLES") != nil {
                if key == "PAGE" {
                    closePage()
                    page = RawBlock()
                } else if key == "ENDNTUPLES" {
                    closePage()
                    ntuplesOpen = false
                }
                if page != nil {
                    page?.labels.append((labelText, key, valueText))
                    if key == "DATATABLE" {
                        page?.dataLabel = "DATA TABLE"
                        page?.dataForm = valueText
                        inData = !valueText.isEmpty
                    }
                    continue
                }
            }
            current.labels.append((labelText, key, valueText))
            if let dataLabel = dataKeys[key] {
                current.dataLabel = dataLabel
                current.dataForm = valueText
                inData = true
            }
        }
        guard sawLabel else { throw .notJCAMPDX }
        // A block still open at the end of the text lost its ##END, so the file was cut
        // off and its last table may be short.
        if !current.isEmpty || openBlocks > 0 { throw .missingHeader("END") }
        return blocks
    }

    /// Drops a `$$` comment. Private labels start with `##$`, a single dollar sign.
    private static func stripComment(_ line: Substring) -> Substring {
        guard let range = line.range(of: "$$") else { return line }
        return line[..<range.lowerBound]
    }

    // MARK: - Decoding

    static func decode(_ block: RawBlock, name: String) throws(JCAMPDXError) -> JCAMPDXFile.Block {
        if block.value(for: "NTUPLES") != nil { throw .unsupportedFeature("NTUPLES") }

        var metadata: [String: String] = [:]
        for entry in block.labels { metadata[entry.label] = entry.value }
        metadata["data_label"] = block.dataLabel
        let form = block.dataForm.filter { !$0.isWhitespace }.uppercased()
        metadata["data_form"] = form

        let xFactor = try block.number(for: "XFACTOR") ?? 1
        let yFactor = try block.number(for: "YFACTOR") ?? 1
        // A zero factor would flatten every value into a valid-looking spectrum.
        if xFactor == 0 { throw .invalidHeader("XFACTOR") }
        if yFactor == 0 { throw .invalidHeader("YFACTOR") }
        let declaredCount = try block.count(for: "NPOINTS")

        var xValues: [Double]
        var yValues: [Double]
        switch form {
        case "(X++(Y..Y))", "(X++(R..R))":
            // A huge declared NPOINTS does not lift the cap.
            let lines = try decodeEvenlySpaced(block, maximumCount: min(declaredCount ?? maximumPointCount, maximumPointCount))
            yValues = lines.flatMap { $0.line.y }.map { $0 * yFactor }
            if let declaredCount, declaredCount != yValues.count {
                throw .pointCountMismatch(declared: declaredCount, decoded: yValues.count)
            }
            xValues = try evenlySpacedX(block, count: yValues.count, firstLineX: lines[0].line.x * xFactor)
            try checkLineX(lines, xValues: xValues, xFactor: xFactor)
        case "(XY..XY)", "(XYW..XYW)", "(XYM..XYM)":
            let stride = form == "(XY..XY)" ? 2 : 3
            let values = try decodePoints(block, stride: stride, categoricalThird: form == "(XYM..XYM)", maximumCount: min(declaredCount ?? maximumPointCount, maximumPointCount))
            xValues = values.map { $0.x * xFactor }
            yValues = values.map { $0.y * yFactor }
            if let declaredCount, declaredCount != yValues.count {
                throw .pointCountMismatch(declared: declaredCount, decoded: yValues.count)
            }
        default:
            throw .unsupportedDataForm(block.dataForm)
        }

        let xUnit = try xUnit(forLabel: block.value(for: "XUNITS"), dataType: block.value(for: "DATATYPE"))
        let yLabel = block.value(for: "YUNITS")
        let yUnit = yUnit(forLabel: yLabel)
        // A label that says percent (%T, PERCENT TRANSMITTANCE) is never rescaled, so a
        // dark sample at 0.5 %T stays at 0.5. Plain TRANSMITTANCE may be either.
        let saysPercent = yLabel.map { normalizedKey($0).contains("%") || normalizedKey($0).contains("PERCENT") } ?? false
        if yUnit == .transmittancePercent, !saysPercent, let peak = yValues.map(abs).max(), peak <= 2 {
            yValues = yValues.map { $0 * 100 }
            metadata["y_scaled_to_percent"] = "true"
        }

        do throws(SpectrumError) {
            let spectrum = try Spectrum(name: name, xValues: xValues, yValues: yValues, xUnit: xUnit, yUnit: yUnit)
            return JCAMPDXFile.Block(spectrum: spectrum, metadata: metadata)
        } catch {
            throw .invalidSpectrum(error)
        }
    }

    /// No table may expand past this many values, whatever NPOINTS says.
    static let maximumPointCount = 10_000_000

    /// The decoded lines, each with its line number in the file.
    private static func decodeEvenlySpaced(
        _ block: RawBlock, maximumCount: Int
    ) throws(JCAMPDXError) -> [(line: ASDFDecoder.Line, number: Int)] {
        var decoder = ASDFDecoder(maximumCount: maximumCount)
        var numbers: [Int] = []
        for line in block.dataLines {
            do {
                try decoder.append(line: line.text)
            } catch {
                switch error {
                case .checkValueMismatch: throw .checkValueMismatch(line: line.number)
                case .missingValue: throw .missingValue(line: line.number)
                case .tooManyValues: throw .tooManyPoints(limit: maximumCount)
                default: throw .invalidData(line: line.number)
                }
            }
            if decoder.lines.count > numbers.count { numbers.append(line.number) }
        }
        guard !decoder.lines.isEmpty else { throw .missingData }
        return Array(zip(decoder.lines, numbers))
    }

    /// Compares the x written at the start of each data line with the x the header
    /// gives that line's first point. The tolerance is half a point spacing plus half
    /// an XFACTOR step, because writers round the line x (the Shimadzu samples to a
    /// whole number of XFACTOR units, the Bruker one to a whole wavenumber). A missing,
    /// repeated or swapped line moves the x by a whole line of points and is caught.
    private static func checkLineX(
        _ lines: [(line: ASDFDecoder.Line, number: Int)], xValues: [Double], xFactor: Double
    ) throws(JCAMPDXError) {
        guard xValues.count > 1 else { return }
        let tolerance = abs(xValues[1] - xValues[0]) / 2 + abs(xFactor) / 2
        var start = 0
        for (line, number) in lines {
            let index = line.startsWithCheckValue ? start - 1 : start
            if index >= 0, index < xValues.count, abs(line.x * xFactor - xValues[index]) > tolerance {
                throw .xCheckMismatch(line: number)
            }
            start += line.y.count
        }
    }

    /// `count` x values from FIRSTX to LASTX, spaced like NumPy's `linspace`.
    private static func evenlySpacedX(_ block: RawBlock, count: Int, firstLineX: Double) throws(JCAMPDXError) -> [Double] {
        let first = try block.number(for: "FIRSTX") ?? firstLineX
        let last: Double
        if let lastX = try block.number(for: "LASTX") {
            last = lastX
        } else if let delta = try block.number(for: "DELTAX") {
            last = first + delta * Double(count - 1)
        } else if count == 1 {
            last = first
        } else {
            throw .missingHeader("LASTX")
        }
        guard count > 1 else { return count == 1 ? [first] : [] }
        let step = (last - first) / Double(count - 1)
        var values = (0..<count).map { first + Double($0) * step }
        values[count - 1] = last
        return values
    }

    /// Point tables are always AFFN (JCAMP-DX 4.24 section 5.9), so fields are split on
    /// separators and read as plain numbers: `1E3,2` is the pair (1000, 2). In
    /// `(XYM..XYM)` the M is a multiplicity letter (S, D, T, Q, M, U) and is dropped.
    private static func decodePoints(
        _ block: RawBlock, stride: Int, categoricalThird: Bool = false, maximumCount: Int
    ) throws(JCAMPDXError) -> [(x: Double, y: Double)] {
        var points: [(x: Double, y: Double)] = []
        var pending: [Substring] = []
        var depth = 0
        for line in block.dataLines {
            // Groups may be wrapped in parentheses: (x,y) (x,y). Only a group inside
            // parentheses may continue on the next line (section 5.1.1).
            for character in line.text {
                if character == "(" { depth += 1 } else if character == ")" { depth -= 1 }
            }
            pending += line.text.split { " \t,;()".contains($0) }
            if depth > 0 { continue }
            depth = 0
            let fields = pending
            pending = []
            guard fields.count % stride == 0 else { throw .invalidData(line: line.number) }
            for start in Swift.stride(from: 0, to: fields.count, by: stride) {
                let group = fields[start..<(start + stride)]
                if group.contains("?") { throw .missingValue(line: line.number) }
                let numeric = categoricalThird ? group.prefix(2) : group[...]
                var values: [Double] = []
                for field in numeric {
                    guard let value = Double(field), value.isFinite else { throw .invalidData(line: line.number) }
                    values.append(value)
                }
                points.append((values[0], values[1]))
            }
            guard points.count <= maximumCount else { throw .tooManyPoints(limit: maximumCount) }
        }
        if depth > 0 || !pending.isEmpty { throw .invalidData(line: block.dataLines.last?.number ?? 0) }
        guard !points.isEmpty else { throw .missingData }
        return points
    }

    // MARK: - Units

    static func xUnit(forLabel label: String?, dataType: String? = nil) throws(JCAMPDXError) -> XUnit {
        // Infrared files without XUNITS are on a wavenumber axis. Another data type
        // (UV/VIS, Raman) could be on any axis, so there the header is required.
        guard let label, !label.isEmpty else {
            if let dataType, !dataType.uppercased().contains("INFRARED") { throw .missingHeader("XUNITS") }
            return .wavenumber
        }
        switch normalizedKey(label) {
        case "1CM", "CM1", "CM^1", "CM⁻¹", "WAVENUMBER", "WAVENUMBERS", "WAVENUMBERS(1CM)", "WAVENUMBERS(CM1)", "WAVENUMBER(1CM)", "WAVENUMBER(CM1)":
            // A Raman spectrum's cm⁻¹ axis is a shift from the laser line.
            if let dataType, dataType.uppercased().contains("RAMAN") { return .ramanShift }
            return .wavenumber
        case "PIXEL", "PIXELS":
            return .pixel
        case "NANOMETERS", "NANOMETRES", "NM":
            return .wavelengthNanometers
        case "MICROMETERS", "MICROMETRES", "MICRONS", "UM", "µM", "ΜM":
            return .wavelengthMicrometers
        case "EV", "ELECTRONVOLTS", "ELECTRONVOLT", "ELECTRONVOLTS(EV)",
             "KEV", "KILOELECTRONVOLTS", "KILOELECTRONVOLT", "KILOELECTRONVOLTS(KEV)":
            // Photoelectron and Auger spectra (XPS, UPS, AES) give electron binding or
            // kinetic energies, which are not photon energies and must not convert to
            // wavelength; refuse them rather than read them as photon eV.
            if let dataType, isElectronSpectrum(dataType) { throw .unsupportedXUnit(label) }
            return normalizedKey(label).hasPrefix("K") ? .kiloElectronVolts : .electronVolts
        case "THZ", "TERAHERTZ", "TERAHERTZ(THZ)":
            return .terahertz
        default:
            throw .unsupportedXUnit(label)
        }
    }

    /// A data type naming a photoelectron or Auger electron spectrum.
    static func isElectronSpectrum(_ dataType: String) -> Bool {
        let text = dataType.uppercased()
        return ["XPS", "UPS", "AES", "EELS", "PHOTOELECTRON", "AUGER", "ESCA", "BINDING", "KINETIC", "ENERGY LOSS"].contains { text.contains($0) }
    }

    static func yUnit(forLabel label: String?) -> YUnit {
        guard let label else { return .arbitrary }
        let key = normalizedKey(label)
        if key.contains("ABSORBANCE") || key == "A" || key == "ABS" { return .absorbance }
        if key.contains("TRANSMITTANCE") || key.contains("TRANSMISSION") || key == "%T" || key == "T%" || key == "T" {
            return .transmittancePercent
        }
        if key.contains("KUBELKA") || key == "KM" { return .kubelkaMunk }
        // Plain REFLECTANCE is usually a fraction, so only explicit percent labels are %R.
        if key.contains("PERCENTREFLECTANCE")
            || key == "%R"
            || key == "R%"
            || (key.contains("REFLECTANCE") && key.contains("%")) {
            return .reflectancePercent
        }
        return .arbitrary
    }
}

private extension String {
    /// Adds a continuation line to a label value; an empty value takes the line as it is.
    mutating func appendLine(_ line: Substring) {
        self = isEmpty ? String(line) : self + "\n" + line
    }
}
