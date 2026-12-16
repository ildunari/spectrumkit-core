import Foundation

/// Recolors an RDKit drawing for the window's appearance.
///
/// RDKit draws bonds and carbon labels in black and heteroatoms in its own palette
/// (O red, N blue, S yellow), which suits a white page. On a dark window black bonds
/// vanish and pure blue nitrogen is hard to read, so the app swaps those colors for
/// the label color and lighter heteroatom colors. Highlight fills are left alone:
/// they already carry the band's marker color.
public struct StructureSVGTheme: Sendable, Hashable {
    /// Replaces RDKit's black for bonds and carbon or hydrogen labels.
    public var foreground: String
    /// RDKit color (uppercase `#RRGGBB`) to the color to use instead.
    public var replacements: [String: String]

    public init(foreground: String, replacements: [String: String] = [:]) {
        self.foreground = foreground
        self.replacements = replacements
    }

    /// RDKit's default palette for the heteroatoms common in FTIR samples, made
    /// light enough to read on a dark background (contrast ≥ 4.5:1 on #1E1E1E).
    public static let darkHeteroatoms: [String: String] = [
        "#FF0000": "#FF6B6B", // O
        "#0000FF": "#8A9BFF", // N
        "#33CCCC": "#5FE0E0", // F
        "#00CC00": "#5BD75B", // Cl
        "#CCCC00": "#E6D84A", // S
        "#FF7F00": "#FFA040", // P
        "#7F4C19": "#C98B4E", // Br
        "#A01EEF": "#C77DFF", // I
    ]

    /// Bonds in `foreground`, RDKit's own heteroatom colors.
    public static func light(foreground: String = "#000000") -> StructureSVGTheme {
        StructureSVGTheme(foreground: foreground)
    }

    /// Bonds in `foreground`, heteroatoms lightened for a dark background.
    public static func dark(foreground: String = "#E8E8E8") -> StructureSVGTheme {
        StructureSVGTheme(foreground: foreground, replacements: darkHeteroatoms)
    }

    /// The SVG with the theme's colors swapped in. RDKit writes colors as uppercase
    /// `#RRGGBB` inside `style` attributes, which is all this touches. Highlight
    /// colors with alpha come as `#RRGGBBAA` too, which macOS's SVG renderer draws
    /// black, so those are split into a color and an opacity first.
    public func apply(to svg: String) -> String {
        var map = replacements
        map["#000000"] = foreground
        var result = Self.splittingAlphaColors(in: svg)
        for (original, replacement) in map where original.uppercased() != replacement.uppercased() {
            result = result.replacingOccurrences(of: ":\(original)", with: ":\(replacement)")
        }
        return result
    }

    /// Rewrites `fill:#RRGGBBAA` and `stroke:#RRGGBBAA` in every `style` attribute
    /// as `#RRGGBB` plus `fill-opacity` or `stroke-opacity`, replacing any opacity
    /// the style already gave that property.
    static func splittingAlphaColors(in svg: String) -> String {
        let style = /style='([^']*)'/
        return svg.replacing(style) { match in
            let declarations = match.output.1.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            var properties: [(name: String, value: String)] = declarations.map { declaration in
                let parts = declaration.split(separator: ":", maxSplits: 1).map(String.init)
                return (parts[0], parts.count > 1 ? parts[1] : "")
            }
            var opacities: [String: String] = [:]
            for index in properties.indices where ["fill", "stroke"].contains(properties[index].name) {
                let value = properties[index].value
                guard value.count == 9, value.hasPrefix("#"), let alpha = Int(value.suffix(2), radix: 16) else { continue }
                properties[index].value = String(value.prefix(7))
                opacities["\(properties[index].name)-opacity"] = String(format: "%.3g", Double(alpha) / 255)
            }
            guard !opacities.isEmpty else { return String(match.output.0) }
            properties.removeAll { opacities[$0.name] != nil }
            properties += opacities.sorted { $0.key < $1.key }.map { (name: $0.key, value: $0.value) }
            return "style='" + properties.map { "\($0.name):\($0.value)" }.joined(separator: ";") + ";'"
        }
    }

    /// `#RRGGBB` for an sRGB color, ignoring alpha.
    public static func hex(_ color: RGBAColor) -> String {
        func byte(_ value: Double) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(color.red), byte(color.green), byte(color.blue))
    }
}
