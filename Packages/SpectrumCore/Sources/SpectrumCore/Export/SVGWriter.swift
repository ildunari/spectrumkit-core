import Foundation

/// An sRGB color with alpha, 0 to 1 per channel.
public struct FigureRGBA: Sendable, Hashable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// From a 0xRRGGBB value.
    public init(hex: UInt32, alpha: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    /// "#rrggbb", alpha left out.
    public var hexString: String {
        func byte(_ v: Double) -> String {
            let b = Int((min(max(v, 0), 1) * 255).rounded())
            let digits = String(b, radix: 16)
            return digits.count == 1 ? "0" + digits : digits
        }
        return "#" + byte(red) + byte(green) + byte(blue)
    }
}

/// Concrete colors for each `FigureColor` role, for backends that cannot use the
/// app's dynamic colors. The app resolves its asset-catalog colors into one of these
/// for the chosen appearance; the static palettes hold the same values
/// (`PlotColors.xcassets`, DESIGN.md §3) for tests and other platforms.
public struct FigurePalette: Sendable, Hashable {
    public var series: [FigureRGBA]
    public var axis: FigureRGBA
    public var grid: FigureRGBA
    public var text: FigureRGBA
    public var secondaryText: FigureRGBA
    public var background: FigureRGBA
    public var fitComponents: [FigureRGBA]
    public var fitEnvelope: FigureRGBA
    public var fitResidual: FigureRGBA
    public var markerNew: FigureRGBA
    public var markerSame: FigureRGBA
    public var markerClash: FigureRGBA
    /// "C1" text on a fit badge: white in light, near black on the bright dark fills.
    public var fitBadgeText: FigureRGBA

    /// The fit and marker colors default to the light palette's.
    public init(
        series: [FigureRGBA], axis: FigureRGBA, grid: FigureRGBA, text: FigureRGBA, secondaryText: FigureRGBA, background: FigureRGBA,
        fitComponents: [FigureRGBA] = FigurePalette.lightFitComponents, fitEnvelope: FigureRGBA = FigureRGBA(hex: 0x27272A),
        fitResidual: FigureRGBA = FigureRGBA(hex: 0x52525B), markerNew: FigureRGBA = FigureRGBA(hex: 0x16A34A),
        markerSame: FigureRGBA = FigureRGBA(hex: 0x71717A), markerClash: FigureRGBA = FigureRGBA(hex: 0xD97706),
        fitBadgeText: FigureRGBA = FigureRGBA(hex: 0x18181B)
    ) {
        precondition(!series.isEmpty, "A palette needs at least one series color")
        precondition(!fitComponents.isEmpty, "A palette needs at least one fit component color")
        self.series = series
        self.axis = axis
        self.grid = grid
        self.text = text
        self.secondaryText = secondaryText
        self.background = background
        self.fitComponents = fitComponents
        self.fitEnvelope = fitEnvelope
        self.fitResidual = fitResidual
        self.markerNew = markerNew
        self.markerSame = markerSame
        self.markerClash = markerClash
        self.fitBadgeText = fitBadgeText
    }

    public func color(_ role: FigureColor) -> FigureRGBA {
        func cycled(_ colors: [FigureRGBA], _ index: Int) -> FigureRGBA {
            colors[((index % colors.count) + colors.count) % colors.count]
        }
        switch role {
        case .series(let index): return cycled(series, index)
        case .axis: return axis
        case .grid: return grid
        case .text: return text
        case .ink: return FigureRGBA(red: text.red, green: text.green, blue: text.blue, alpha: 1)
        case .secondaryText: return secondaryText
        case .background: return background
        case .fitComponent(let index): return cycled(fitComponents, index)
        case .fitEnvelope: return fitEnvelope
        case .fitResidual: return fitResidual
        case .fitBadgeText: return fitBadgeText
        case .marker(.new): return markerNew
        case .marker(.same): return markerSame
        case .marker(.clash): return markerClash
        case .marker(.custom(let c)), .literal(let c): return FigureRGBA(red: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
        }
    }

    /// `FitColors.xcassets`, FitComponent1 to 6.
    public static let lightFitComponents = [0x009E73, 0xCC79A7, 0xE69F00, 0xD55E00, 0x56B4E9, 0x8F8F2A].map { FigureRGBA(hex: $0) }
    public static let darkFitComponents = [0x2CC7A0, 0xE7A0CC, 0xF2C14E, 0xFF8A3D, 0xA9D8F7, 0xB5B54A].map { FigureRGBA(hex: $0) }

    public static let light = FigurePalette(
        series: [0x0072B2, 0xD55E00, 0x009E73, 0xCC79A7, 0xE69F00, 0x56B4E9, 0x71717A].map { FigureRGBA(hex: $0) },
        axis: FigureRGBA(hex: 0x86868F),
        grid: FigureRGBA(hex: 0xE0E0E5),
        text: FigureRGBA(hex: 0x000000, alpha: 0.85),
        secondaryText: FigureRGBA(hex: 0x000000, alpha: 0.5),
        background: FigureRGBA(hex: 0xFFFFFF)
    )

    public static let dark = FigurePalette(
        series: [0x56B4E9, 0xFF8A3D, 0x2CC7A0, 0xE7A0CC, 0xF2C14E, 0xA9D8F7, 0x8E8E96].map { FigureRGBA(hex: $0) },
        axis: FigureRGBA(hex: 0x7A7A82),
        grid: FigureRGBA(hex: 0x34343A),
        text: FigureRGBA(hex: 0xFFFFFF, alpha: 0.85),
        secondaryText: FigureRGBA(hex: 0xFFFFFF, alpha: 0.55),
        background: FigureRGBA(hex: 0x1E1E1E),
        fitComponents: darkFitComponents,
        fitEnvelope: FigureRGBA(hex: 0xE4E4E7),
        fitResidual: FigureRGBA(hex: 0xA1A1AA),
        markerNew: FigureRGBA(hex: 0x4ADE80),
        markerSame: FigureRGBA(hex: 0xA1A1AA),
        markerClash: FigureRGBA(hex: 0xFBBF24),
        fitBadgeText: FigureRGBA(hex: 0x18181B)
    )
}

/// Writes a `FigureScene` as an SVG 1.1 document. Sizes are in points (`pt`), so the
/// figure keeps its physical size when placed in a manuscript or Illustrator; text
/// stays editable text. SVG names fonts rather than embedding them: system text gets
/// the system font stack, Helvetica text "Helvetica, Arial, sans-serif", and a font
/// the person named (`FigureFontSpec.Family.named`) is listed first in front of the
/// scene's stack, so a viewer without that font falls back to the same face the
/// rest of the figure uses (docs/design/plot.md, Export).
public struct SVGWriter: Sendable {
    public var palette: FigurePalette
    /// Font stacks for each `FigureFont.Family`; the scene picks one.
    public var fontFamily = "-apple-system, 'SF Pro Text', 'Helvetica Neue', Helvetica, Arial, sans-serif"
    public var helveticaFontFamily = "Helvetica, Arial, sans-serif"
    /// The family embedded drawings (structure SVGs) switch to from their generic
    /// `sans-serif`, so their labels match the rest of a publication figure.
    private var embeddedFontFamily: String?

    public init(palette: FigurePalette = .light) {
        self.palette = palette
    }

    public func document(for scene: FigureScene, title: String? = nil) -> String {
        var writer = self
        if scene.fontFamily == .helvetica {
            writer.fontFamily = helveticaFontFamily
            writer.embeddedFontFamily = helveticaFontFamily
        }
        return writer.writeDocument(for: scene, title: title)
    }

    private func writeDocument(for scene: FigureScene, title: String?) -> String {
        var state = State()
        var body = ""
        for element in scene.elements { write(element, into: &body, state: &state, indent: "  ") }

        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        out += "<svg xmlns=\"http://www.w3.org/2000/svg\" version=\"1.1\""
        out += " width=\"\(Self.number(scene.width))pt\" height=\"\(Self.number(scene.height))pt\""
        out += " viewBox=\"0 0 \(Self.number(scene.width)) \(Self.number(scene.height))\">\n"
        if let title { out += "  <title>\(Self.escaped(title))</title>\n" }
        if !state.defs.isEmpty { out += "  <defs>\n" + state.defs + "  </defs>\n" }
        out += body
        out += "</svg>\n"
        return out
    }

    public func data(for scene: FigureScene, title: String? = nil) -> Data {
        Data(document(for: scene, title: title).utf8)
    }

    private struct State {
        var defs = ""
        var clipCount = 0
    }

    private func write(_ element: FigureElement, into out: inout String, state: inout State, indent: String) {
        switch element {
        case .fill(let path, let paint):
            guard !path.subpaths.isEmpty else { return }
            out += indent + "<path d=\"\(Self.pathData(path))\"\(fill(paint))/>\n"

        case .stroke(let path, let paint, let stroke):
            guard !path.isEmpty else { return }
            out += indent + "<path d=\"\(Self.pathData(path))\" fill=\"none\"\(strokeAttributes(paint, stroke))/>\n"

        case .text(let text):
            out += indent + textElement(text) + "\n"

        case .clipped(let rect, let children):
            guard !children.isEmpty else { return }
            state.clipCount += 1
            let id = "clip\(state.clipCount)"
            state.defs += "    <clipPath id=\"\(id)\"><rect x=\"\(Self.number(rect.x))\" y=\"\(Self.number(rect.y))\" width=\"\(Self.number(rect.width))\" height=\"\(Self.number(rect.height))\"/></clipPath>\n"
            out += indent + "<g clip-path=\"url(#\(id))\">\n"
            for child in children { write(child, into: &out, state: &state, indent: indent + "  ") }
            out += indent + "</g>\n"

        case .legend(let legend):
            writeLegend(legend, into: &out, indent: indent)

        case .image(let image):
            var svg = image.embeddableSVG
            if let family = embeddedFontFamily {
                svg = svg.replacingOccurrences(of: "font-family:sans-serif", with: "font-family:\(family)")
            }
            guard !svg.isEmpty, image.canvasWidth > 0, image.canvasHeight > 0 else { return }
            // The drawing's own document, nested as it is: its paths stay vectors.
            let sx = image.rect.width / image.canvasWidth, sy = image.rect.height / image.canvasHeight
            var transform = "translate(\(Self.number(image.rect.x)) \(Self.number(image.rect.y)))"
            if abs(sx - 1) > 1e-9 || abs(sy - 1) > 1e-9 { transform += " scale(\(Self.scale(sx)) \(Self.scale(sy)))" }
            out += indent + "<g transform=\"\(transform)\">\n"
            out += svg + "\n"
            out += indent + "</g>\n"
        }
    }

    private func writeLegend(_ legend: FigureLegend, into out: inout String, indent: String) {
        let font = legend.font
        let layout = legend.layout()
        var markerState = State()
        let box = layout.frame
        out += indent + "<g>\n"
        out += indent + "  <rect x=\"\(Self.number(box.x))\" y=\"\(Self.number(box.y))\" width=\"\(Self.number(box.width))\" height=\"\(Self.number(box.height))\" rx=\"\(Self.number(FigureLegend.cornerRadius))\"\(fill(FigurePaint(.background, opacity: FigureLegend.backgroundOpacity)))/>\n"
        let middle = FigureAnchor(x: 0, y: 0.5)
        for entry in layout.entries {
            let item = legend.items[entry.item]
            let start = entry.swatchStart
            let swatch = FigurePath.line(from: start, to: PlotPoint(x: start.x + FigureLegend.swatchSize.width, y: start.y))
            let stroke = FigureStroke(width: FigureLegend.swatchLineWidth, dash: item.dash, isRound: true)
            out += indent + "  <path d=\"\(Self.pathData(swatch))\" fill=\"none\"\(strokeAttributes(FigurePaint(item.color), stroke))/>\n"
            if let marker = legend.swatchMarker(entry) { write(marker, into: &out, state: &markerState, indent: indent + "  ") }
            let text = FigureText(entry.name, at: PlotPoint(x: entry.textOrigin.x, y: start.y), anchor: middle, font: font, paint: FigurePaint(.text))
            out += indent + "  " + textElement(text) + "\n"
        }
        if let overflow = layout.overflow {
            let at = PlotPoint(x: overflow.textOrigin.x, y: overflow.textOrigin.y + legend.rowHeight / 2)
            out += indent + "  " + textElement(FigureText(overflow.text, at: at, anchor: middle, font: font, paint: FigurePaint(.secondaryText))) + "\n"
        }
        out += indent + "</g>\n"
    }

    private func textElement(_ text: FigureText) -> String {
        let anchor = text.anchor.x < 0.25 ? "start" : text.anchor.x > 0.75 ? "end" : "middle"
        var attributes = ""
        if text.rotation == 0 {
            attributes += " x=\"\(Self.number(text.position.x))\" y=\"\(Self.number(text.position.y + text.baselineOffset))\""
        } else {
            attributes += " transform=\"translate(\(Self.number(text.position.x)) \(Self.number(text.position.y))) rotate(\(Self.number(text.rotation)))\""
            attributes += " x=\"0\" y=\"\(Self.number(text.baselineOffset))\""
        }
        attributes += " font-family=\"\(fontStack(for: text.font))\" font-size=\"\(Self.number(text.font.size))\""
        switch text.font.weight {
        case .regular: break
        case .medium: attributes += " font-weight=\"500\""
        case .semibold: attributes += " font-weight=\"600\""
        case .bold: attributes += " font-weight=\"700\""
        }
        if text.font.monospacedDigits { attributes += " style=\"font-variant-numeric: tabular-nums\"" }
        attributes += " text-anchor=\"\(anchor)\""
        attributes += fill(text.paint)
        return "<text\(attributes)>\(Self.escaped(text.string))</text>"
    }

    /// The font-family list for a text: the scene's stack, or the person's font in
    /// front of it, its name quoted and escaped for the attribute.
    func fontStack(for font: FigureFont) -> String {
        switch font.family {
        case nil, .system?: return fontFamily
        case .helvetica?: return helveticaFontFamily
        case .named(let name)?:
            let cleaned = name.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\\", with: "")
            return Self.escaped("'\(cleaned)', ") + fontFamily
        }
    }

    private func fill(_ paint: FigurePaint) -> String {
        let color = palette.color(paint.color)
        let alpha = color.alpha * paint.opacity
        return " fill=\"\(color.hexString)\"" + (alpha < 1 ? " fill-opacity=\"\(Self.number(alpha))\"" : "")
    }

    private func strokeAttributes(_ paint: FigurePaint, _ stroke: FigureStroke) -> String {
        let color = palette.color(paint.color)
        let alpha = color.alpha * paint.opacity
        var s = " stroke=\"\(color.hexString)\""
        if alpha < 1 { s += " stroke-opacity=\"\(Self.number(alpha))\"" }
        s += " stroke-width=\"\(Self.number(stroke.width))\""
        if stroke.isRound { s += " stroke-linecap=\"round\"" }
        if stroke.bevelsJoins {
            s += " stroke-linejoin=\"bevel\""
        } else if stroke.isRound {
            s += " stroke-linejoin=\"round\""
        }
        if !stroke.dash.isEmpty { s += " stroke-dasharray=\"\(stroke.dash.map(Self.number).joined(separator: " "))\"" }
        return s
    }

    /// Path data with absolute moves and lines, two decimals (1/100 pt).
    static func pathData(_ path: FigurePath) -> String {
        var d = ""
        for subpath in path.subpaths {
            guard let first = subpath.first else { continue }
            if !d.isEmpty { d += " " }
            d += "M\(number(first.x)) \(number(first.y))"
            for point in subpath.dropFirst() { d += "L\(number(point.x)) \(number(point.y))" }
            if path.isClosed { d += "Z" }
        }
        return d
    }

    /// Up to two decimals with trailing zeros trimmed: "12", "12.5", "12.25".
    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }

    /// A scale factor with up to four decimals.
    static func scale(_ value: Double) -> String {
        guard value.isFinite else { return "1" }
        var text = String(format: "%.4f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    static func escaped(_ string: String) -> String {
        var result = ""
        for character in string {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            default: result.append(character)
            }
        }
        return result
    }
}
