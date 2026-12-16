import Foundation

/// Writes a `FigureScene` as a one-page PDF 1.4 document, in pure Swift (no
/// CoreGraphics), so `spectrumkit figure -f pdf` works on Linux as well as macOS.
///
/// Paths, fills, strokes (width, dashes, caps and joins) and rectangular clips are
/// native PDF operators, so the figure stays vector. Text is set in the base-14
/// fonts Helvetica and Helvetica-Bold, which every PDF reader supplies, so nothing is
/// embedded: a system-font or named-font figure falls back to Helvetica here, and
/// medium weight reads as regular. Widths for placing text come from the standard
/// Helvetica metrics (Adobe AFM) for ASCII and are approximate for other characters.
/// Superscript digits and the superscript minus, which Helvetica's WinAnsi set lacks
/// (as in "cm⁻¹"), are drawn as raised small digits. Structure drawings that exist
/// only as SVG (`FigureImage` without `shapes`) are left out; the app's own PDF
/// export draws them.
public struct PDFWriter: Sendable {
    public var palette: FigurePalette

    public init(palette: FigurePalette = .light) {
        self.palette = palette
    }

    public func data(for scene: FigureScene, title: String? = nil) -> Data {
        var content = Content(palette: palette)
        content.out += "1 0 0 -1 0 \(Self.number(scene.height)) cm\n"
        for element in scene.elements { content.write(element) }
        return Self.document(content: content, width: scene.width, height: scene.height, title: title)
    }

    // MARK: Document structure

    /// Objects: 1 catalog, 2 pages, 3 page, 4 contents, 5 Helvetica, 6 Helvetica-Bold,
    /// 7 info, then one graphics state per distinct opacity.
    private static func document(content: Content, width: Double, height: Double, title: String?) -> Data {
        let alphas = content.alphas
        let firstState = 8
        var objects: [String] = []
        objects.append("<< /Type /Catalog /Pages 2 0 R >>")
        objects.append("<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        var resources = "/Font << /F1 5 0 R /F2 6 0 R >>"
        if !alphas.isEmpty {
            resources += " /ExtGState << " + alphas.indices.map { "/GS\($0) \(firstState + $0) 0 R" }.joined(separator: " ") + " >>"
        }
        objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(number(width)) \(number(height))] /Contents 4 0 R /Resources << \(resources) >> >>")
        objects.append("<< /Length \(content.out.utf8.count) >>\nstream\n\(content.out)endstream")
        objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>")
        var info = "<< /Creator (SpectrumKit)"
        if let title { info += " /Title " + textString(title) }
        objects.append(info + " >>")
        for alpha in alphas {
            objects.append("<< /Type /ExtGState /CA \(number(alpha)) /ca \(number(alpha)) >>")
        }

        var bytes = Array("%PDF-1.4\n".utf8) + [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count)
            bytes += Array("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let xref = bytes.count
        var table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets {
            table += String(repeating: "0", count: 10 - String(offset).count) + String(offset) + " 00000 n \n"
        }
        table += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 7 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        bytes += Array(table.utf8)
        return Data(bytes)
    }

    /// A PDF text string: a literal for ASCII, UTF-16BE hex otherwise.
    private static func textString(_ string: String) -> String {
        if string.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7F }) {
            return "(" + escapedLiteral(Array(string.utf8)) + ")"
        }
        var hex = "FEFF"
        for unit in string.utf16 {
            let digits = String(unit, radix: 16, uppercase: true)
            hex += String(repeating: "0", count: 4 - digits.count) + digits
        }
        return "<" + hex + ">"
    }

    /// Bytes inside a PDF literal string: parentheses and backslashes escaped,
    /// anything outside printable ASCII as an octal escape, so the stream stays ASCII.
    static func escapedLiteral(_ bytes: [UInt8]) -> String {
        var out = ""
        for byte in bytes {
            switch byte {
            case 0x28: out += "\\("
            case 0x29: out += "\\)"
            case 0x5C: out += "\\\\"
            case 0x20...0x7E: out.unicodeScalars.append(Unicode.Scalar(byte))
            default:
                let octal = String(byte, radix: 8)
                out += "\\" + String(repeating: "0", count: 3 - octal.count) + octal
            }
        }
        return out
    }

    /// Up to three decimals with trailing zeros trimmed.
    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        var text = String(format: "%.3f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" || text.isEmpty ? "0" : text
    }

    // MARK: Content stream

    /// The page's drawing operators. The page is flipped once (`1 0 0 -1 0 H cm`), so
    /// scene points go in unchanged, y down.
    private struct Content {
        let palette: FigurePalette
        var out = ""
        /// Distinct opacities below 1, each a graphics state `/GSn`.
        var alphas: [Double] = []

        init(palette: FigurePalette) { self.palette = palette }

        mutating func write(_ element: FigureElement) {
            switch element {
            case .fill(let path, let paint):
                guard !path.subpaths.isEmpty, path.subpaths.contains(where: { $0.count >= 2 }) else { return }
                out += "q\n"
                setColor(paint, stroking: false)
                appendPath(path, closing: true)
                out += "f\nQ\n"

            case .stroke(let path, let paint, let stroke):
                guard !path.isEmpty else { return }
                out += "q\n"
                setColor(paint, stroking: true)
                out += "\(PDFWriter.number(max(stroke.width, 0))) w\n"
                out += stroke.isRound ? "1 J\n" : "0 J\n"
                out += stroke.bevelsJoins ? "2 j\n" : (stroke.isRound ? "1 j\n" : "0 j\n")
                // Zero-length or negative dashes are invalid in PDF; a solid line then.
                let dash = stroke.dash.filter { $0.isFinite && $0 >= 0 }
                if !dash.isEmpty, dash.contains(where: { $0 > 0 }) {
                    out += "[" + dash.map(PDFWriter.number).joined(separator: " ") + "] 0 d\n"
                }
                appendPath(path, closing: path.isClosed)
                out += "S\nQ\n"

            case .text(let text):
                writeText(text)

            case .clipped(let rect, let children):
                guard !children.isEmpty else { return }
                out += "q\n\(PDFWriter.number(rect.x)) \(PDFWriter.number(rect.y)) \(PDFWriter.number(rect.width)) \(PDFWriter.number(rect.height)) re W n\n"
                for child in children { write(child) }
                out += "Q\n"

            case .legend(let legend):
                writeLegend(legend)

            case .image(let image):
                for shape in image.shapes ?? [] { write(shape) }
            }
        }

        /// Fills always close their subpaths; a stroke closes them only for a closed path.
        private mutating func appendPath(_ path: FigurePath, closing: Bool) {
            for subpath in path.subpaths {
                guard let first = subpath.first else { continue }
                out += "\(PDFWriter.number(first.x)) \(PDFWriter.number(first.y)) m\n"
                for point in subpath.dropFirst() { out += "\(PDFWriter.number(point.x)) \(PDFWriter.number(point.y)) l\n" }
                if closing { out += "h\n" }
            }
        }

        private mutating func setColor(_ paint: FigurePaint, stroking: Bool) {
            let color = palette.color(paint.color)
            let alpha = min(max(color.alpha * paint.opacity, 0), 1)
            if alpha < 1 {
                let index: Int
                if let known = alphas.firstIndex(where: { abs($0 - alpha) < 1e-6 }) {
                    index = known
                } else {
                    alphas.append(alpha)
                    index = alphas.count - 1
                }
                out += "/GS\(index) gs\n"
            }
            let channels = [color.red, color.green, color.blue].map { PDFWriter.number(min(max($0, 0), 1)) }.joined(separator: " ")
            out += channels + (stroking ? " RG\n" : " rg\n")
        }

        // MARK: Text

        private mutating func writeText(_ text: FigureText) {
            let runs = PDFText.runs(text.string)
            guard !runs.isEmpty else { return }
            let bold = text.font.weight == .semibold || text.font.weight == .bold
            let size = text.font.size
            let width = PDFText.width(runs, bold: bold, size: size)
            // Baseline origin in the text's own frame, then rotated about its position
            // (degrees, clockwise on the y-down page).
            let originX = -text.anchor.x * width
            let originY = text.baselineOffset
            let angle = text.rotation * Double.pi / 180
            let cosine = cos(angle), sine = sin(angle)
            let x = text.position.x + originX * cosine - originY * sine
            let y = text.position.y + originX * sine + originY * cosine
            out += "q\n"
            setColor(text.paint, stroking: false)
            // The page is y down, so the text matrix flips the glyphs back upright.
            let matrix = [cosine, sine, sine, -cosine, x, y].map(PDFWriter.number).joined(separator: " ")
            out += "BT\n\(matrix) Tm\n"
            var raised = false
            for run in runs {
                let runSize = run.isSuperscript ? size * PDFText.superscriptScale : size
                out += "/\(bold ? "F2" : "F1") \(PDFWriter.number(runSize)) Tf\n"
                if run.isSuperscript != raised {
                    out += "\(PDFWriter.number(run.isSuperscript ? size * PDFText.superscriptRise : 0)) Ts\n"
                    raised = run.isSuperscript
                }
                out += "(\(PDFWriter.escapedLiteral(run.bytes))) Tj\n"
            }
            out += "ET\nQ\n"
        }

        /// The legend box as the scene's own primitives (`FigureLegend.elements()`).
        private mutating func writeLegend(_ legend: FigureLegend) {
            for element in legend.elements() { write(element) }
        }
    }
}

/// Helvetica text for the PDF writer: WinAnsi bytes, superscript runs and widths.
enum PDFText {
    /// Superscript digits are set at this fraction of the size, raised by `superscriptRise` em.
    static let superscriptScale = 0.62
    static let superscriptRise = 0.38

    struct Run {
        var bytes: [UInt8]
        var isSuperscript: Bool
    }

    /// The string as WinAnsi runs, superscripts split out.
    static func runs(_ string: String) -> [Run] {
        var runs: [Run] = []
        func append(_ byte: UInt8, superscript: Bool) {
            if let last = runs.last, last.isSuperscript == superscript {
                runs[runs.count - 1].bytes.append(byte)
            } else {
                runs.append(Run(bytes: [byte], isSuperscript: superscript))
            }
        }
        for scalar in string.unicodeScalars {
            if let ascii = superscript(scalar) {
                append(ascii, superscript: true)
            } else {
                append(winAnsi(scalar), superscript: false)
            }
        }
        return runs
    }

    /// The ASCII character a superscript digit or sign stands for.
    private static func superscript(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar.value {
        case 0x2070: 0x30
        case 0xB9: 0x31
        case 0xB2: 0x32
        case 0xB3: 0x33
        case 0x2074...0x2079: UInt8(0x34 + scalar.value - 0x2074)
        case 0x207A: 0x2B
        case 0x207B: 0x2D
        default: nil
        }
    }

    /// Windows-1252 byte for a character; a character the font lacks becomes "?".
    static func winAnsi(_ scalar: Unicode.Scalar) -> UInt8 {
        switch scalar.value {
        case 0x20...0x7E, 0xA0...0xFF: return UInt8(scalar.value)
        case 0x2212: return 0x96 // minus sign: the en dash is the nearest in width
        case 0x2013: return 0x96
        case 0x2014: return 0x97
        case 0x2018: return 0x91
        case 0x2019: return 0x92
        case 0x201C: return 0x93
        case 0x201D: return 0x94
        case 0x2022: return 0x95
        case 0x2026: return 0x85
        case 0x20AC: return 0x80
        case 0x2122: return 0x99
        case 0x3BC: return 0xB5 // Greek mu
        case 0x09, 0x0A: return 0x20
        default: return 0x3F
        }
    }

    /// Text width in points: standard Helvetica advances for ASCII, an average for the rest.
    static func width(_ runs: [Run], bold: Bool, size: Double) -> Double {
        var thousandths = 0.0
        for run in runs {
            let scale = run.isSuperscript ? superscriptScale : 1
            for byte in run.bytes { thousandths += Double(advance(byte, bold: bold)) * scale }
        }
        return thousandths * size / 1000
    }

    static func advance(_ byte: UInt8, bold: Bool) -> Int {
        switch byte {
        case 0x20...0x7E: return (bold ? boldWidths : regularWidths)[Int(byte) - 0x20]
        case 0xB0: return 400 // degree
        case 0xD7, 0xB1: return 584 // multiplication, plus-minus
        case 0xB7: return 278 // middle dot
        case 0x96: return 556 // en dash
        case 0x97: return 1000 // em dash
        case 0x95: return 350 // bullet
        default: return 556
        }
    }

    /// Helvetica advance widths (Adobe AFM) for the codes 32 to 126 in WinAnsi, where
    /// 0x27 is the straight quote.
    private static let regularWidths = [
        278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278,
        556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556,
        1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778,
        667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556,
        333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556,
        556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
    ]

    /// Helvetica-Bold.
    private static let boldWidths = [
        278, 333, 474, 556, 556, 889, 722, 238, 333, 333, 389, 584, 278, 333, 278, 278,
        556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 333, 333, 584, 584, 584, 611,
        975, 722, 722, 722, 722, 667, 611, 778, 722, 278, 556, 722, 611, 833, 722, 778,
        667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 333, 278, 333, 584, 556,
        333, 556, 611, 556, 611, 556, 333, 611, 611, 278, 278, 556, 278, 889, 611, 611,
        611, 611, 389, 556, 333, 611, 556, 778, 556, 556, 500, 389, 280, 389, 584,
    ]
}
