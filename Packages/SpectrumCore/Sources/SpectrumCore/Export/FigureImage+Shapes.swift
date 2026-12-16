import Foundation

// An RDKit drawing turned into the figure's own shapes and text, so the PNG and PDF
// painters draw it like the rest of the figure: as vector paths and real text in a
// PDF, and at the export's full pixel scale in a PNG. Drawing the SVG through
// AppKit instead rasterized it at its 92 × 58 point size.
//
// This reads the SVG RDKit's MinimalLib writes without FreeType (docs/rdkit.md):
// bond lines and highlight polygons as `<path>`, highlighted atoms as `<ellipse>`,
// atom labels as one `<text>` per character, and the group tags
// `StructureSVGLabels` adds (`<circle>` and `<text>`). Colors come from `style` or
// presentation attributes as `#RRGGBB` (with any `*-opacity`) or `none`.

extension FigureImage {
    /// The drawing as figure elements placed in `rect`, back to front. Nil when the
    /// SVG holds something this reader does not draw (a transform, a gradient, an
    /// arc, an embedded image…), so a painter can fall back to drawing the SVG whole.
    public var shapes: [FigureElement]? {
        FigureSVGShapes(image: self)?.elements
    }
}

struct FigureSVGShapes {
    private(set) var elements: [FigureElement] = []
    private let originX: Double, originY: Double
    private let scaleX: Double, scaleY: Double
    private let viewX: Double, viewY: Double

    /// Points per Bézier curve when flattening; finer than a hairline at these sizes.
    static let curveSteps = 12
    /// Points around an ellipse or circle.
    static let ellipseSteps = 48

    init?(image: FigureImage) {
        let svg = image.svg
        guard let root = Self.tags(in: svg).first(where: { $0.name == "svg" }) else { return nil }
        var box = (x: 0.0, y: 0.0, width: image.canvasWidth, height: image.canvasHeight)
        if let viewBox = root.attributes["viewBox"] {
            let numbers = Self.numbers(in: viewBox)
            guard numbers.count == 4, numbers[2] > 0, numbers[3] > 0 else { return nil }
            box = (numbers[0], numbers[1], numbers[2], numbers[3])
        }
        guard box.width > 0, box.height > 0 else { return nil }
        originX = image.rect.x
        originY = image.rect.y
        scaleX = image.rect.width / box.width
        scaleY = image.rect.height / box.height
        viewX = box.x
        viewY = box.y

        for tag in Self.tags(in: svg) {
            guard !tag.isClosing else { continue }
            switch tag.name {
            case "svg", "title", "desc", "metadata":
                continue
            case "g":
                // A plain group changes nothing; one that moves, scales or styles
                // its children is not something this reader follows.
                guard tag.attributes.keys.allSatisfy({ ["class", "id"].contains($0) }) else { return nil }
            case "path":
                guard let data = tag.attributes["d"], let subpaths = Self.subpaths(from: data) else { return nil }
                add(subpaths.points, closed: subpaths.closed, style: Self.style(of: tag, defaultFill: true))
            case "ellipse", "circle":
                let a = tag.attributes
                let rx = Double(a["rx"] ?? a["r"] ?? "") ?? 0, ry = Double(a["ry"] ?? a["r"] ?? "") ?? 0
                guard let cx = Double(a["cx"] ?? "0"), let cy = Double(a["cy"] ?? "0"), rx > 0, ry > 0 else { continue }
                let ring = (0..<Self.ellipseSteps).map { step -> PlotPoint in
                    let angle = 2 * Double.pi * Double(step) / Double(Self.ellipseSteps)
                    return PlotPoint(x: cx + rx * cos(angle), y: cy + ry * sin(angle))
                }
                add([ring], closed: true, style: Self.style(of: tag, defaultFill: true))
            case "rect":
                let a = tag.attributes
                guard let width = Double(Self.trimmedUnit(a["width"] ?? "")), let height = Double(Self.trimmedUnit(a["height"] ?? "")) else { return nil }
                let x = Double(a["x"] ?? "0") ?? 0, y = Double(a["y"] ?? "0") ?? 0
                guard width > 0, height > 0 else { continue }
                let corners = [PlotPoint(x: x, y: y), PlotPoint(x: x + width, y: y), PlotPoint(x: x + width, y: y + height), PlotPoint(x: x, y: y + height)]
                add([corners], closed: true, style: Self.style(of: tag, defaultFill: true))
            case "line":
                let a = tag.attributes
                guard let x1 = Double(a["x1"] ?? "0"), let y1 = Double(a["y1"] ?? "0"),
                      let x2 = Double(a["x2"] ?? "0"), let y2 = Double(a["y2"] ?? "0") else { return nil }
                add([[PlotPoint(x: x1, y: y1), PlotPoint(x: x2, y: y2)]], closed: false, style: Self.style(of: tag, defaultFill: false))
            case "text":
                // Nested markup (`<tspan>`) is not followed.
                guard let text = tag.content, !text.contains("<"), addText(text, tag: tag) else { return nil }
            default:
                return nil
            }
        }
    }

    // MARK: Elements

    private func point(_ p: PlotPoint) -> PlotPoint {
        PlotPoint(x: originX + (p.x - viewX) * scaleX, y: originY + (p.y - viewY) * scaleY)
    }

    private mutating func add(_ subpaths: [[PlotPoint]], closed: Bool, style: Style) {
        let placed = subpaths.map { $0.map(point) }.filter { $0.count >= 2 }
        guard !placed.isEmpty else { return }
        if let fill = style.fill {
            elements.append(.fill(FigurePath(subpaths: placed, isClosed: true), fill))
        }
        if let stroke = style.stroke, style.strokeWidth > 0 {
            let width = style.strokeWidth * (scaleX + scaleY) / 2
            elements.append(.stroke(FigurePath(subpaths: placed, isClosed: closed), stroke, FigureStroke(width: width, isRound: style.roundCaps)))
        }
    }

    /// SVG places text by its baseline; a figure text by its line box, so the
    /// baseline is moved up by the font's baseline-from-top.
    private mutating func addText(_ raw: String, tag: Tag) -> Bool {
        let a = tag.attributes
        let properties = Self.properties(of: tag)
        guard let x = Double(a["x"] ?? "0"), let y = Double(a["y"] ?? "0") else { return false }
        let string = Self.unescaped(raw)
        guard !string.isEmpty else { return true }
        let size = Double(Self.trimmedUnit(properties["font-size"] ?? "")) ?? 12
        let weight = properties["font-weight"].map { ["bold", "bolder", "600", "700", "800", "900"].contains($0) } == true
        let font = FigureFont(size: size * scaleY, weight: weight ? .bold : .regular)
        let anchorX: Double = switch properties["text-anchor"] {
        case "middle": 0.5
        case "end": 1
        default: 0
        }
        guard let paint = Self.paint(properties["fill"] ?? "#000000", opacity: properties["fill-opacity"], overall: properties["opacity"]) else { return true }
        let baseline = point(PlotPoint(x: x, y: y))
        elements.append(.text(FigureText(
            string,
            at: PlotPoint(x: baseline.x, y: baseline.y - font.baselineFromTop),
            anchor: FigureAnchor(x: anchorX, y: 0),
            font: font,
            paint: paint
        )))
        return true
    }

    // MARK: Style

    struct Style {
        var fill: FigurePaint?
        var stroke: FigurePaint?
        var strokeWidth: Double
        var roundCaps: Bool
    }

    /// Presentation attributes overridden by the `style` attribute, as SVG ranks them.
    static func properties(of tag: Tag) -> [String: String] {
        var properties: [String: String] = [:]
        for name in ["fill", "fill-opacity", "stroke", "stroke-width", "stroke-opacity", "stroke-linecap", "opacity", "font-size", "font-weight", "text-anchor"] {
            if let value = tag.attributes[name] { properties[name] = value }
        }
        for declaration in (tag.attributes["style"] ?? "").split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            properties[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return properties
    }

    static func style(of tag: Tag, defaultFill: Bool) -> Style {
        let properties = properties(of: tag)
        let fill = properties["fill"] ?? (defaultFill ? "#000000" : "none")
        let stroke = properties["stroke"] ?? "none"
        return Style(
            fill: paint(fill, opacity: properties["fill-opacity"], overall: properties["opacity"]),
            stroke: paint(stroke, opacity: properties["stroke-opacity"], overall: properties["opacity"]),
            strokeWidth: Double(trimmedUnit(properties["stroke-width"] ?? "1")) ?? 1,
            roundCaps: properties["stroke-linecap"] == "round"
        )
    }

    /// `#RGB`, `#RRGGBB` or `#RRGGBBAA` with its opacities; nil for `none` or a color
    /// this reader does not know, which then draws nothing, as an invalid paint does.
    static func paint(_ value: String, opacity: String?, overall: String?) -> FigurePaint? {
        guard let color = color(value) else { return nil }
        let alpha = (opacity.flatMap(Double.init) ?? 1) * (overall.flatMap(Double.init) ?? 1)
        guard alpha > 0 else { return nil }
        return FigurePaint(.literal(color), opacity: min(alpha, 1))
    }

    static func color(_ value: String) -> RGBAColor? {
        let value = value.trimmingCharacters(in: .whitespaces)
        if value.lowercased() == "black" { return RGBAColor(red: 0, green: 0, blue: 0) }
        if value.lowercased() == "white" { return RGBAColor(red: 1, green: 1, blue: 1) }
        guard value.hasPrefix("#") else { return nil }
        var hex = String(value.dropFirst())
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6 || hex.count == 8, let number = UInt64(hex, radix: 16) else { return nil }
        let bytes = hex.count == 8 ? number : number << 8 | 0xFF
        func component(_ shift: UInt64) -> Double { Double((bytes >> shift) & 0xFF) / 255 }
        return RGBAColor(red: component(24), green: component(16), blue: component(8), alpha: component(0))
    }

    static func trimmedUnit(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "px", with: "")
    }

    static func unescaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: Path data

    /// The points of every subpath in `d`, curves flattened into short lines, and
    /// whether any subpath was closed with `Z`. Nil for an arc or a command this
    /// reader does not know.
    static func subpaths(from data: String) -> (points: [[PlotPoint]], closed: Bool)? {
        var tokens = PathTokens(data)
        var subpaths: [[PlotPoint]] = []
        var current: [PlotPoint] = []
        var position = PlotPoint(x: 0, y: 0)
        var start = position
        var closed = false
        var command: Character?

        func finish() {
            if current.count >= 2 { subpaths.append(current) }
            current = []
        }
        func flatten(_ control: [PlotPoint], to end: PlotPoint) {
            let p0 = position
            for step in 1...curveSteps {
                let t = Double(step) / Double(curveSteps), u = 1 - t
                let point: PlotPoint
                if control.count == 1 {
                    let c = control[0]
                    point = PlotPoint(x: u * u * p0.x + 2 * u * t * c.x + t * t * end.x, y: u * u * p0.y + 2 * u * t * c.y + t * t * end.y)
                } else {
                    let c1 = control[0], c2 = control[1]
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                    point = PlotPoint(x: a * p0.x + b * c1.x + c * c2.x + d * end.x, y: a * p0.y + b * c1.y + c * c2.y + d * end.y)
                }
                current.append(point)
            }
            position = end
        }

        while let token = tokens.next() {
            if case .command(let letter) = token {
                command = letter
                if letter == "Z" || letter == "z" {
                    if !current.isEmpty { current.append(start) }
                    closed = true
                    finish()
                    position = start
                    command = nil
                }
                continue
            }
            guard let letter = command, case .number(let first) = token else { return nil }
            let relative = letter.isLowercase
            func absolute(_ x: Double, _ y: Double) -> PlotPoint {
                relative ? PlotPoint(x: position.x + x, y: position.y + y) : PlotPoint(x: x, y: y)
            }
            switch letter {
            case "M", "m":
                guard let y = tokens.number() else { return nil }
                finish()
                position = absolute(first, y)
                start = position
                current = [position]
                // Further pairs after a move are lines.
                command = relative ? "l" : "L"
            case "L", "l":
                guard let y = tokens.number() else { return nil }
                position = absolute(first, y)
                if current.isEmpty { current = [start] }
                current.append(position)
            case "H", "h":
                position = PlotPoint(x: relative ? position.x + first : first, y: position.y)
                if current.isEmpty { current = [start] }
                current.append(position)
            case "V", "v":
                position = PlotPoint(x: position.x, y: relative ? position.y + first : first)
                if current.isEmpty { current = [start] }
                current.append(position)
            case "Q", "q":
                guard let cy = tokens.number(), let x = tokens.number(), let y = tokens.number() else { return nil }
                let control = absolute(first, cy), end = absolute(x, y)
                if current.isEmpty { current = [position] }
                flatten([control], to: end)
            case "C", "c":
                guard let c1y = tokens.number(), let c2x = tokens.number(), let c2y = tokens.number(),
                      let x = tokens.number(), let y = tokens.number() else { return nil }
                let c1 = absolute(first, c1y), c2 = absolute(c2x, c2y), end = absolute(x, y)
                if current.isEmpty { current = [position] }
                flatten([c1, c2], to: end)
            default:
                return nil
            }
        }
        finish()
        return (subpaths, closed)
    }

    enum PathToken {
        case command(Character)
        case number(Double)
    }

    /// Splits path data into command letters and numbers, which may run together
    /// ("L10-5", "1.5.5", "1e-3").
    struct PathTokens {
        private let characters: [Character]
        private var index = 0
        private var peeked: PathToken?

        init(_ data: String) { characters = Array(data) }

        mutating func next() -> PathToken? {
            if let token = peeked { peeked = nil; return token }
            while index < characters.count, characters[index].isWhitespace || characters[index] == "," { index += 1 }
            guard index < characters.count else { return nil }
            let character = characters[index]
            if character.isLetter, character != "e", character != "E" {
                index += 1
                return .command(character)
            }
            var text = ""
            var seenDot = false, seenExponent = false
            while index < characters.count {
                let c = characters[index]
                if c.isNumber {
                    text.append(c)
                } else if (c == "-" || c == "+") && (text.isEmpty || text.last == "e" || text.last == "E") {
                    text.append(c)
                } else if c == ".", !seenDot, !seenExponent {
                    seenDot = true
                    text.append(c)
                } else if (c == "e" || c == "E"), !seenExponent, !text.isEmpty {
                    seenExponent = true
                    text.append(c)
                } else {
                    break
                }
                index += 1
            }
            guard let value = Double(text) else {
                // Not a number and not a command: stop reading.
                index = characters.count
                return .command("?")
            }
            return .number(value)
        }

        /// The next token when it is a number.
        mutating func number() -> Double? {
            guard let token = next() else { return nil }
            if case .number(let value) = token { return value }
            peeked = token
            return nil
        }
    }

    // MARK: Tags

    struct Tag {
        var name: String
        var attributes: [String: String]
        var isClosing: Bool
        /// The text up to the matching close tag, for `<text>`.
        var content: String?
    }

    /// Element tags in document order, skipping the XML declaration, doctype and
    /// comments. Attribute values may use either quote.
    static func tags(in svg: String) -> [Tag] {
        var result: [Tag] = []
        var rest = svg[...]
        while let open = rest.firstIndex(of: "<") {
            rest = rest[open...]
            if rest.hasPrefix("<!--") {
                guard let end = rest.range(of: "-->") else { break }
                rest = rest[end.upperBound...]
                continue
            }
            guard let close = rest.firstIndex(of: ">") else { break }
            let body = rest[rest.index(after: rest.startIndex)..<close]
            rest = rest[rest.index(after: close)...]
            if body.hasPrefix("?") || body.hasPrefix("!") { continue }
            if body.hasPrefix("/") {
                result.append(Tag(name: String(body.dropFirst()).trimmingCharacters(in: .whitespaces), attributes: [:], isClosing: true))
                continue
            }
            let nameEnd = body.firstIndex { $0.isWhitespace || $0 == "/" } ?? body.endIndex
            let name = String(body[..<nameEnd])
            var tag = Tag(name: name, attributes: attributes(in: body[nameEnd...]), isClosing: false)
            if name == "text", !body.hasSuffix("/") {
                guard let end = rest.range(of: "</text>") else { break }
                tag.content = String(rest[..<end.lowerBound])
                rest = rest[end.upperBound...]
            }
            result.append(tag)
        }
        return result
    }

    static func attributes(in text: Substring) -> [String: String] {
        var attributes: [String: String] = [:]
        var rest = text
        while let equals = rest.firstIndex(of: "=") {
            let name = rest[..<equals].trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "/")))
            var after = rest[rest.index(after: equals)...].drop { $0.isWhitespace }
            guard let quote = after.first, quote == "'" || quote == "\"" else { break }
            after = after.dropFirst()
            guard let end = after.firstIndex(of: quote) else { break }
            if let last = name.split(whereSeparator: \.isWhitespace).last { attributes[String(last)] = String(after[..<end]) }
            rest = after[after.index(after: end)...]
        }
        return attributes
    }

    static func numbers(in text: String) -> [Double] {
        text.split { $0.isWhitespace || $0 == "," }.compactMap { Double($0) }
    }
}
