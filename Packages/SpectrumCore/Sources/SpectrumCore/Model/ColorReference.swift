/// A color stored in a project, without importing SwiftUI or AppKit.
///
/// Most colors name an asset in the app's catalog (`Series1`, `MarkerNew`, ...) so
/// they adapt to light and dark mode. A user-picked color is stored as plain RGBA
/// and stays the same in both modes.
public enum ColorReference: Sendable, Hashable, Codable {
    /// An asset catalog color, by name.
    case asset(String)
    /// A fixed color the user picked.
    case custom(RGBAColor)

    /// Number of `SeriesN` assets in the catalog (docs/design/DESIGN.md).
    /// Seven Okabe-Ito hues, which stay distinct for red-green colorblind viewers.
    public static let seriesPaletteCount = 7

    /// The series color for the spectrum at `index` in import order. Series past
    /// the seventh reuse the palette; the plot tells them apart with dash patterns.
    public static func series(_ index: Int) -> ColorReference {
        let slot = ((index % seriesPaletteCount) + seriesPaletteCount) % seriesPaletteCount
        return .asset("Series\(slot + 1)")
    }
}

/// Red, green, blue and alpha components, each from 0 to 1, in sRGB.
public struct RGBAColor: Sendable, Hashable, Codable {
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
}
