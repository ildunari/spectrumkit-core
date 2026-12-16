import Foundation

/// Writes spectra as JCAMP-DX 4.24 text (`.jdx`), the plain-text exchange format most
/// spectroscopy software reads (Spectragryph, OMNIC, OPUS, KnowItAll, Python's
/// jcamp package).
///
/// Choices:
/// - Evenly spaced points (every step within one part per million of the average) are
///   written as `##XYDATA=(X++(Y..Y))`; any other spacing as `##XYPOINTS=(XY..XY)`,
///   one x, y pair per line. Readers rebuild evenly spaced x from FIRSTX, LASTX and
///   NPOINTS, so nothing else is needed.
/// - Numbers are written in plain decimal form (AFFN) with full precision and factors
///   of 1, so the values read back as written. No compression is used.
/// - Transmittance is written as a fraction (0 to 1) with `YUNITS=TRANSMITTANCE`, as the
///   standard defines it; ``JCAMPDXReader`` scales it back to percent. A spectrum with a
///   value beyond ±200 %T (a fraction above 2, which readers would take for percent)
///   is written in percent with `YUNITS=PERCENT TRANSMITTANCE` instead.
/// - Every line stays within the standard's 80 characters, except a header value
///   (such as a long title) that is longer on its own. Text is printable ASCII, as the
///   standard requires (``ascii(_:)``).
/// - Intensity in arbitrary units is written as `ARBITRARY UNITS`.
/// - A spectrum is labelled `INFRARED SPECTRUM`; SpectrumKit is an FTIR tool, and a
///   wavelength axis in nm here is near- or mid-infrared. An eV axis is labelled
///   `UV/VIS SPECTRUM`, keV `X-RAY SPECTRUM` and THz `TERAHERTZ SPECTRUM`. A Raman shift axis is
///   labelled `RAMAN SPECTRUM` instead, with `XUNITS=1/CM`, so ``JCAMPDXReader`` reads
///   it back as Raman shift rather than as an absolute wavenumber.
/// - Percent reflectance is written as `PERCENT REFLECTANCE`, and Kubelka–Munk as
///   `KUBELKA-MUNK`.
/// - Several spectra in one file form a LINK file: an outer block with `##BLOCKS`
///   and one block per spectrum, which ``JCAMPDXReader`` and most readers accept.
public enum JCAMPDXWriter {
    public static let fileExtension = "jdx"

    public struct Options: Sendable, Hashable {
        /// Converts y values to this unit where possible (absorbance ↔ %T); nil keeps
        /// each spectrum's own unit. Arbitrary intensity is never converted.
        public var yUnit: YUnit?
        /// Converts x values to this unit where every point converts; nil keeps each
        /// spectrum's own unit.
        public var xUnit: XUnit?
        /// `##ORIGIN`, which the standard requires: who or what made the data.
        public var origin: String
        /// `##OWNER`, which the standard requires.
        public var owner: String
        /// How `%T <= 0` points are handled when converting to absorbance. Defaults
        /// to `.clip` (matching plot display); pass `.fail` to reject them.
        public var nonPositiveTransmittance: ExportNonPositiveTransmittancePolicy

        public init(
            yUnit: YUnit? = nil,
            xUnit: XUnit? = nil,
            origin: String = "SpectrumKit",
            owner: String = "",
            nonPositiveTransmittance: ExportNonPositiveTransmittancePolicy = .clip
        ) {
            self.yUnit = yUnit
            self.xUnit = xUnit
            self.origin = origin
            self.owner = owner
            self.nonPositiveTransmittance = nonPositiveTransmittance
        }
    }

    /// One spectrum to write, with optional notes written as `$$` comment lines
    /// after the header (for example the processing steps behind it).
    public struct Item: Sendable, Hashable {
        public var spectrum: Spectrum
        public var notes: [String]

        public init(_ spectrum: Spectrum, notes: [String] = []) {
            self.spectrum = spectrum
            self.notes = notes
        }
    }

    /// Comment lines recording the processing steps behind a spectrum, one per enabled
    /// step, each the step as `project.json` stores it, so another SpectrumKit can see
    /// exactly what was done: `SpectrumKit step 1: {"kind":"baselineAdaptive",…}`.
    /// A note longer than one 80-character line continues on the next `$$` lines;
    /// joining them with nothing in between gives the note back.
    public static func historyNotes(_ steps: [ProcessingStep]) -> [String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // The same date encoding as `project.json` (the exact Double), so the JSON
        // decodes with the project decoder.
        encoder.dateEncodingStrategy = .deferredToDate
        return steps.filter(\.isEnabled).enumerated().map { index, step in
            let json = (try? encoder.encode(step)).map { asciiJSON(String(decoding: $0, as: UTF8.self)) } ?? step.kind.rawValue
            return "SpectrumKit step \(index + 1): \(json)"
        }
    }

    /// The files for `items`: one LINK file for `.combined` (a plain single-block file
    /// when there is one spectrum), one file per spectrum for `.separateFiles`.
    /// Strict callers that want `%T <= 0` -> absorbance conversion failures reported
    /// as a typed error should call ``exportFiles(for:layout:options:baseName:)``.
    public static func files(
        for items: [Item], layout: SpectrumTableExport.Layout, options: Options = Options(), baseName: String = "Spectra"
    ) -> [ExportedTextFile] {
        guard !items.isEmpty else { return [] }
        switch layout {
        case .combined:
            let fallback = items.count == 1 ? "Spectrum" : "Spectra"
            let name = items.count == 1 ? items[0].spectrum.name : baseName
            let title = items.count == 1 ? items[0].spectrum.name : baseName
            return [ExportedTextFile(
                fileName: ExportFileName.sanitized(name, fallback: fallback) + "." + fileExtension,
                text: text(for: items, title: title, options: options)
            )]
        case .separateFiles:
            let names = ExportFileName.uniqued(items.map { ExportFileName.sanitized($0.spectrum.name, fallback: "Spectrum") })
            return zip(names, items).map { name, item in
                ExportedTextFile(fileName: name + "." + fileExtension, text: text(for: [item], title: item.spectrum.name, options: options))
            }
        }
    }

    /// Throwing counterpart to ``files(for:layout:options:baseName:)`` that validates
    /// convertible y-unit changes (such as `%T <= 0` -> absorbance) via
    /// ``Spectrum/converted(to:)`` instead of clamping or falling back.
    public static func exportFiles(
        for items: [Item], layout: SpectrumTableExport.Layout, options: Options = Options(), baseName: String = "Spectra"
    ) throws(ProcessingError) -> [ExportedTextFile] {
        guard !items.isEmpty else { return [] }
        switch layout {
        case .combined:
            let fallback = items.count == 1 ? "Spectrum" : "Spectra"
            let name = items.count == 1 ? items[0].spectrum.name : baseName
            let title = items.count == 1 ? items[0].spectrum.name : baseName
            return [ExportedTextFile(
                fileName: ExportFileName.sanitized(name, fallback: fallback) + "." + fileExtension,
                text: try exportText(for: items, title: title, options: options)
            )]
        case .separateFiles:
            let names = ExportFileName.uniqued(items.map { ExportFileName.sanitized($0.spectrum.name, fallback: "Spectrum") })
            return try zip(names, items).map { name, item throws(ProcessingError) in
                ExportedTextFile(
                    fileName: name + "." + fileExtension,
                    text: try exportText(for: [item], title: item.spectrum.name, options: options)
                )
            }
        }
    }

    /// One file holding `items`: a single block for one spectrum, a LINK file for more.
    public static func text(for items: [Item], title: String, options: Options = Options()) -> String {
        guard items.count > 1 else {
            return items.first.map { block(for: $0, spectrum: prepared($0.spectrum, options: options), options: options, blockID: nil) } ?? ""
        }
        var lines = [
            "##TITLE=\(clean(title))",
            "##JCAMP-DX=4.24",
            "##DATA TYPE=LINK",
            "##BLOCKS=\(items.count)",
            "##ORIGIN=\(clean(options.origin))",
            "##OWNER=\(clean(options.owner))",
        ]
        for (index, item) in items.enumerated() {
            let spectrum = prepared(item.spectrum, options: options)
            lines.append(block(for: item, spectrum: spectrum, options: options, blockID: index + 1).trimmingCharacters(in: .newlines))
        }
        lines.append("##END=")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Throwing counterpart to ``text(for:title:options:)`` that reports `%T <= 0`
    /// conversion errors via ``ProcessingError/nonPositiveTransmittance(x:)``.
    public static func exportText(
        for items: [Item], title: String, options: Options = Options()
    ) throws(ProcessingError) -> String {
        guard items.count > 1 else {
            guard let first = items.first else { return "" }
            return block(for: first, spectrum: try prepare(first.spectrum, options: options), options: options, blockID: nil)
        }
        var lines = [
            "##TITLE=\(clean(title))",
            "##JCAMP-DX=4.24",
            "##DATA TYPE=LINK",
            "##BLOCKS=\(items.count)",
            "##ORIGIN=\(clean(options.origin))",
            "##OWNER=\(clean(options.owner))",
        ]
        for (index, item) in items.enumerated() {
            let spectrum = try prepare(item.spectrum, options: options)
            lines.append(block(for: item, spectrum: spectrum, options: options, blockID: index + 1).trimmingCharacters(in: .newlines))
        }
        lines.append("##END=")
        return lines.joined(separator: "\n") + "\n"
    }

    /// The spectrum as it is written: x and y converted where asked and possible,
    /// honouring `options.nonPositiveTransmittance` (`.clip` or `.fail`).
    public static func prepare(_ spectrum: Spectrum, options: Options) throws(ProcessingError) -> Spectrum {
        var result = spectrum
        if let target = options.xUnit, let converted = result.convertingX(to: target) {
            result = converted
        }
        if let target = options.yUnit, target != result.yUnit, YAxisConversion.canConvert(from: result.yUnit, to: target) {
            switch options.nonPositiveTransmittance {
            case .fail:
                result = try result.converted(to: target)
            case .clip:
                if let convertedY = YAxisConversion.convert(result.yValues, from: result.yUnit, to: target),
                   convertedY.allSatisfy(\.isFinite),
                   let converted = try? Spectrum(
                       id: result.id, name: result.name, xValues: result.xValues, yValues: convertedY,
                       xUnit: result.xUnit, yUnit: target
                   ) {
                    result = converted
                }
            }
        }
        return result
    }

    /// Non-throwing preparation using `.clip`, matching ``SpectrumTableExport/files(for:options:baseName:)``.
    public static func prepared(_ spectrum: Spectrum, options: Options) -> Spectrum {
        var clipped = options
        clipped.nonPositiveTransmittance = .clip
        return (try? prepare(spectrum, options: clipped)) ?? spectrum
    }

    private static func block(for item: Item, spectrum: Spectrum, options: Options, blockID: Int?) -> String {
        // JCAMP-DX transmittance is a fraction, unless a value beyond 200 %T would make
        // the fraction look like percent to a reader.
        let percentT = spectrum.yUnit == .transmittancePercent
            && spectrum.yValues.contains { abs($0) > 200 }
        let scale = spectrum.yUnit == .transmittancePercent && !percentT ? 0.01 : 1
        let y = spectrum.yValues.map { $0 * scale }
        let x = spectrum.xValues
        let even = isEvenlySpaced(x)

        var lines = [
            "##TITLE=\(clean(spectrum.name))",
            "##JCAMP-DX=4.24",
            "##DATA TYPE=\(dataType(for: item.spectrum.xUnit))",
        ]
        if let blockID { lines.append("##BLOCK_ID=\(blockID)") }
        lines += [
            "##ORIGIN=\(clean(options.origin))",
            "##OWNER=\(clean(options.owner))",
            "##XUNITS=\(xUnitLabel(spectrum.xUnit))",
            "##YUNITS=\(percentT ? "PERCENT TRANSMITTANCE" : yUnitLabel(spectrum.yUnit))",
            "##XFACTOR=1",
            "##YFACTOR=1",
            "##FIRSTX=\(number(x[0]))",
            "##LASTX=\(number(x[x.count - 1]))",
        ]
        if even, x.count > 1 {
            lines.append("##DELTAX=\(number((x[x.count - 1] - x[0]) / Double(x.count - 1)))")
        }
        lines += [
            "##FIRSTY=\(number(y[0]))",
            "##MINY=\(number(y.min() ?? 0))",
            "##MAXY=\(number(y.max() ?? 0))",
            "##NPOINTS=\(x.count)",
        ]
        lines += item.notes.flatMap { $0.split(whereSeparator: \.isNewline) }.flatMap { commentLines(ascii(String($0))[...]) }
        if even {
            lines.append("##XYDATA=(X++(Y..Y))")
            lines += evenlySpacedLines(x: x, y: y)
        } else {
            lines.append("##XYPOINTS=(XY..XY)")
            lines += zip(x, y).map { "\(number($0)), \(number($1))" }
        }
        lines.append("##END=")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Lines of up to 80 characters: the x of the line's first point, then y values.
    /// The x is where FIRSTX, LASTX and NPOINTS put that point, which is what readers
    /// check it against.
    private static func evenlySpacedLines(x: [Double], y: [Double]) -> [String] {
        let count = x.count
        let step = count > 1 ? (x[count - 1] - x[0]) / Double(count - 1) : 0
        var lines: [String] = []
        var index = 0
        while index < count {
            var line = number(index == count - 1 ? x[count - 1] : x[0] + step * Double(index))
            var written = 0
            while index < count {
                let value = " " + number(y[index])
                if written > 0, line.count + value.count > 80 { break }
                line += value
                written += 1
                index += 1
            }
            lines.append(line)
        }
        return lines
    }

    /// `$$ ` comment lines of at most 80 characters holding `note`, split anywhere;
    /// joining the parts after `$$ ` gives the note back.
    static func commentLines(_ note: Substring) -> [String] {
        let width = 77
        var lines: [String] = []
        var rest = note[...]
        repeat {
            let part = rest.prefix(width)
            lines.append("$$ " + part)
            rest = rest.dropFirst(part.count)
        } while !rest.isEmpty
        return lines
    }

    /// True when every step is within one part per million of the average step (and
    /// the points run one way), so the x values can be rebuilt from FIRSTX and LASTX.
    static func isEvenlySpaced(_ x: [Double]) -> Bool {
        guard x.count > 2 else { return x.count == 1 || (x.count == 2 && x[0] != x[1]) }
        let step = (x[x.count - 1] - x[0]) / Double(x.count - 1)
        guard step != 0 else { return false }
        let tolerance = abs(step) * 1e-6
        for i in 1..<x.count where abs((x[i] - x[i - 1]) - step) > tolerance {
            return false
        }
        return true
    }

    /// Plain decimal text with full precision. Swift writes very small or large values
    /// with an exponent ("1e-05"); JCAMP-DX AFFN allows one but some readers do not, so
    /// those are written as a decimal with an uppercase E and a signed exponent.
    static func number(_ value: Double) -> String {
        guard value != 0 else { return "0" }
        let text = "\(value)"
        guard let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) else { return text }
        var mantissa = String(text[..<e])
        if !mantissa.contains(".") { mantissa += ".0" }
        var exponent = String(text[text.index(after: e)...])
        if !exponent.hasPrefix("-"), !exponent.hasPrefix("+") { exponent = "+" + exponent }
        return mantissa + "E" + exponent
    }

    /// The `DATA TYPE` that goes with the measured axis (not an export conversion's target), so the technique metadata does not contradict it.
    static func dataType(for unit: XUnit) -> String {
        switch unit {
        case .ramanShift: "RAMAN SPECTRUM"
        case .electronVolts: "UV/VIS SPECTRUM"
        case .kiloElectronVolts: "X-RAY SPECTRUM"
        case .terahertz: "TERAHERTZ SPECTRUM"
        case .wavenumber, .wavelengthNanometers, .wavelengthMicrometers, .pixel: "INFRARED SPECTRUM"
        }
    }

    static func xUnitLabel(_ unit: XUnit) -> String {
        switch unit {
        case .wavenumber: "1/CM"
        case .wavelengthNanometers: "NANOMETERS"
        case .wavelengthMicrometers: "MICROMETERS"
        case .ramanShift: "1/CM"
        case .pixel: "PIXELS"
        case .electronVolts: "EV"
        case .kiloElectronVolts: "KEV"
        case .terahertz: "THZ"
        }
    }

    static func yUnitLabel(_ unit: YUnit) -> String {
        switch unit {
        case .absorbance: "ABSORBANCE"
        case .transmittancePercent: "TRANSMITTANCE"
        case .arbitrary: "ARBITRARY UNITS"
        case .reflectancePercent: "PERCENT REFLECTANCE"
        case .kubelkaMunk: "KUBELKA-MUNK"
        }
    }

    /// A header value on one line, in printable ASCII, with no `$$` that would start a
    /// comment.
    private static func clean(_ text: String) -> String {
        var line = ascii(text.split(whereSeparator: \.isNewline).joined(separator: " "))
        while line.contains("$$") { line = line.replacingOccurrences(of: "$$", with: "$") }
        return line
    }

    /// `text` in the printable ASCII that JCAMP-DX allows: accents dropped (é → e),
    /// common symbols spelled out (µ → u, β → beta, ⁻¹ → -1, – → -), and anything
    /// else written as `?`.
    static func ascii(_ text: String) -> String {
        var result = ""
        for scalar in text.decomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar.value >= 0x20, scalar.value < 0x7F {
                result.unicodeScalars.append(scalar)
            } else if scalar == "\t" {
                result += " "
            } else if let spelled = asciiSpellings[scalar] {
                result += spelled
            } else if scalar.properties.generalCategory == .nonspacingMark {
                continue
            } else {
                result += "?"
            }
        }
        return result
    }

    private static let asciiSpellings: [Unicode.Scalar: String] = [
        "\u{00A0}": " ", "\u{00B5}": "u", "\u{03BC}": "u", "\u{00B0}": "deg", "\u{00B1}": "+/-", "\u{00D7}": "x",
        "\u{2010}": "-", "\u{2011}": "-", "\u{2012}": "-", "\u{2013}": "-", "\u{2014}": "-", "\u{2212}": "-", "\u{207B}": "-",
        "\u{2018}": "'", "\u{2019}": "'", "\u{201C}": "\"", "\u{201D}": "\"",
        "\u{2070}": "0", "\u{00B9}": "1", "\u{00B2}": "2", "\u{00B3}": "3", "\u{2074}": "4", "\u{2075}": "5",
        "\u{2076}": "6", "\u{2077}": "7", "\u{2078}": "8", "\u{2079}": "9",
        "\u{03B1}": "alpha", "\u{03B2}": "beta", "\u{03B3}": "gamma", "\u{03B4}": "delta", "\u{03BB}": "lambda", "\u{03BD}": "nu",
        "\u{0394}": "Delta",
    ]

    /// JSON with every character outside ASCII written as a `\uXXXX` escape, which
    /// decodes to the same value. Outside strings JSON is ASCII already.
    static func asciiJSON(_ json: String) -> String {
        var result = ""
        for scalar in json.unicodeScalars {
            if scalar.isASCII {
                result.unicodeScalars.append(scalar)
            } else {
                for unit in String(scalar).utf16 { result += "\\u" + String(format: "%04x", unit) }
            }
        }
        return result
    }
}
