import Foundation

// A plot drawing as plain values: paths, text and clipping in view points. The
// plot's drawing code builds one of these (PlotFigureBuilder) and each backend
// paints it: SwiftUI's GraphicsContext on screen and for PNG and PDF export, and
// SVGWriter for SVG. The screen draws its grid, axes and traces from the same
// description; its fit, band and annotation layers are separate views, which an
// export redraws from the same layout helpers (docs/design/plot.md, Export).
//
// Colors are roles rather than values, so the screen keeps its dynamic light and
// dark colors and an export resolves them once for the chosen appearance.

/// A color by its role in the plot.
public enum FigureColor: Sendable, Hashable {
    /// The trace color for a series position (five hues, repeated with dashes).
    case series(Int)
    case axis
    case grid
    case text
    /// Fully opaque text color: pure black on a light figure, white on a dark one.
    /// Publication axes and labels use it, where the slightly translucent `.text`
    /// would print as dark gray.
    case ink
    case secondaryText
    case background
    /// A fit component's color by its index (six hues, repeated).
    case fitComponent(Int)
    /// The total fit and its baseline.
    case fitEnvelope
    case fitResidual
    /// Text on a filled fit badge: white in both appearances.
    case fitBadgeText
    /// A band marker set's color (shading, group badges, peak numbers).
    case marker(FigureMarker)
    /// A fixed sRGB color, the same in both appearances: the colors inside an RDKit
    /// structure drawing, already themed for the export's appearance.
    case literal(RGBAColor)
}

/// The default band marker sets (DESIGN.md §3, `BandColors.xcassets`), or a
/// project marker set the user recolored.
public enum FigureMarker: Sendable, Hashable {
    /// A group that appears or shifted, or is simply found.
    case new
    case same
    /// A group whose peak a rival group explains as well.
    case clash
    /// A marker set with a color the user picked, drawn the same in both appearances.
    case custom(RGBAColor)

    /// How a marker set's color is drawn: its asset as the matching default marker,
    /// a picked color as itself. An asset outside the marker palette draws as `.new`.
    public init(_ color: ColorReference) {
        switch color {
        case .asset("MarkerSame"): self = .same
        case .asset("MarkerClash"): self = .clash
        case .asset: self = .new
        case .custom(let rgba): self = .custom(rgba)
        }
    }
}

extension BandChange {
    /// The marker color the plot draws this change in.
    public var figureMarker: FigureMarker {
        switch self {
        case .appears, .shifted, .found: .new
        case .unchanged: .same
        case .overlaps: .clash
        }
    }
}

/// A color role with an opacity applied on top of the color's own alpha.
public struct FigurePaint: Sendable, Hashable {
    public var color: FigureColor
    public var opacity: Double

    public init(_ color: FigureColor, opacity: Double = 1) {
        self.color = color
        self.opacity = opacity
    }
}

public struct FigureStroke: Sendable, Hashable {
    public var width: Double
    public var dash: [Double]
    /// Round caps and joins (traces) rather than butt and miter (grid, ticks).
    public var isRound: Bool
    /// Bevel joins whatever ``isRound`` says: a trace stroked while the view moves.
    public var bevelsJoins: Bool

    public init(width: Double, dash: [Double] = [], isRound: Bool = false, bevelsJoins: Bool = false) {
        self.width = width
        self.dash = dash
        self.isRound = isRound
        self.bevelsJoins = bevelsJoins
    }
}

/// Straight-line subpaths; each starts at its first point.
public struct FigurePath: Sendable, Hashable {
    public var subpaths: [[PlotPoint]]
    public var isClosed: Bool

    public init(subpaths: [[PlotPoint]] = [], isClosed: Bool = false) {
        self.subpaths = subpaths
        self.isClosed = isClosed
    }

    public static func line(from a: PlotPoint, to b: PlotPoint) -> FigurePath {
        FigurePath(subpaths: [[a, b]])
    }

    public static func rect(_ r: PlotRect) -> FigurePath {
        FigurePath(subpaths: [[
            PlotPoint(x: r.minX, y: r.minY), PlotPoint(x: r.maxX, y: r.minY),
            PlotPoint(x: r.maxX, y: r.maxY), PlotPoint(x: r.minX, y: r.maxY),
        ]], isClosed: true)
    }

    /// A rectangle with rounded corners, the arcs drawn as short straight segments
    /// (eight per corner, finer than a hairline at badge sizes). A radius of half the
    /// shorter side makes a capsule, and of a square a circle.
    public static func roundedRect(_ r: PlotRect, cornerRadius: Double) -> FigurePath {
        let radius = min(max(cornerRadius, 0), r.width / 2, r.height / 2)
        guard radius > 0 else { return rect(r) }
        let steps = 8
        // Corner centers and the angle each arc starts at, clockwise from top-right.
        let corners: [(cx: Double, cy: Double, start: Double)] = [
            (r.maxX - radius, r.minY + radius, -Double.pi / 2),
            (r.maxX - radius, r.maxY - radius, 0),
            (r.minX + radius, r.maxY - radius, Double.pi / 2),
            (r.minX + radius, r.minY + radius, Double.pi),
        ]
        var points: [PlotPoint] = []
        for corner in corners {
            for step in 0...steps {
                let angle = corner.start + Double.pi / 2 * Double(step) / Double(steps)
                points.append(PlotPoint(x: corner.cx + radius * cos(angle), y: corner.cy + radius * sin(angle)))
            }
        }
        return FigurePath(subpaths: [points], isClosed: true)
    }

    public static func circle(center: PlotPoint, radius: Double) -> FigurePath {
        roundedRect(PlotRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius), cornerRadius: radius)
    }

    public mutating func addLine(from a: PlotPoint, to b: PlotPoint) {
        subpaths.append([a, b])
    }

    public var isEmpty: Bool { subpaths.allSatisfy { $0.count < 2 } }
}

public struct FigureFont: Sendable, Hashable {
    public enum Weight: String, Sendable, Hashable {
        case regular, medium, semibold, bold
    }

    /// The typeface a whole figure's text is set in. Helvetica is what most journals
    /// ask for; the system font matches the screen.
    public enum Family: String, Sendable, Hashable {
        case system, helvetica
    }

    public var size: Double
    public var weight: Weight
    /// Same-width digits, so tick labels line up.
    public var monospacedDigits: Bool
    /// A typeface the person picked for this kind of text (`FigureFontSpec`); nil
    /// sets it in the scene's ``FigureScene/fontFamily``. `.system` also means the
    /// scene's family, so a publication figure keeps Helvetica.
    public var family: FigureFontSpec.Family?

    public init(size: Double, weight: Weight = .regular, monospacedDigits: Bool = false, family: FigureFontSpec.Family? = nil) {
        self.size = size
        self.weight = weight
        self.monospacedDigits = monospacedDigits
        self.family = family == .system ? nil : family
    }

    /// A font the plot style names, at its size and weight.
    public init(_ spec: FigureFontSpec, monospacedDigits: Bool = false) {
        let weight: Weight = switch spec.weight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
        self.init(size: spec.storable.size, weight: weight, monospacedDigits: monospacedDigits, family: spec.family)
    }

    /// The family this text is drawn in, in a scene set in `sceneFamily`: the
    /// person's pick when there is one, else the scene's.
    public func resolvedFamily(in sceneFamily: Family) -> FigureFontSpec.Family {
        if let family { return family }
        return sceneFamily == .helvetica ? .helvetica : .system
    }

    /// macOS `.caption` and `.caption2` are both the 10 pt system font.
    public static let caption = FigureFont(size: 10)
    public static let tickLabel = FigureFont(size: 10, monospacedDigits: true)
    /// Axis titles: a step above the tick labels so they don't read as one more label.
    public static let axisTitle = FigureFont(size: 11, weight: .medium)
    /// macOS `.caption2`: the fit badges and the residual label.
    public static let caption2 = FigureFont(size: 10)

    /// System font metrics as fractions of the size (SF Pro: ascender 0.967,
    /// descender 0.211; a one-line `Text` is 1.3 em tall on macOS). Used to place
    /// text without measuring it.
    public var ascent: Double { size * 0.967 }
    public var descent: Double { size * 0.211 }
    public var lineHeight: Double { size * 1.3 }
    /// Distance from the top of the line box to the baseline; the leading is split
    /// evenly above and below the glyphs.
    public var baselineFromTop: Double { ascent + (lineHeight - ascent - descent) / 2 }

    /// An estimate of the width of `string`, close to SF Pro's average advances. Used
    /// where nothing can measure text (SVG, Linux tests); painters that can measure
    /// draw the same text at the same anchor, so only collision checks use it.
    public func estimatedWidth(of string: String) -> Double {
        var ems = 0.0
        for character in string {
            switch character {
            case "0"..."9": ems += monospacedDigits ? 0.6 : 0.58
            case " ": ems += 0.27
            case "i", "l", "j", "I", ".", ",", ":", ";", "|", "!", "'", "(", ")", "[", "]", "f", "t", "r":
                ems += 0.3
            case "m", "w", "M", "W": ems += 0.85
            case "A"..."Z": ems += 0.66
            default: ems += 0.55
            }
        }
        // Heavier weights set wider; without this a semibold note overran its plate.
        let weightFactor = switch weight {
        case .regular: 1.0
        case .medium: 1.02
        case .semibold: 1.05
        case .bold: 1.08
        }
        return ems * size * weightFactor
    }
}

/// Which point of the text's line box sits at the text's position, as fractions:
/// (0, 0) is top-leading, (0.5, 0.5) the center, (1, 1) bottom-trailing.
public struct FigureAnchor: Sendable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let topLeading = FigureAnchor(x: 0, y: 0)
    public static let top = FigureAnchor(x: 0.5, y: 0)
    public static let center = FigureAnchor(x: 0.5, y: 0.5)
    public static let trailing = FigureAnchor(x: 1, y: 0.5)
    public static let bottom = FigureAnchor(x: 0.5, y: 1)
}

public struct FigureText: Sendable, Hashable {
    public var string: String
    public var position: PlotPoint
    public var anchor: FigureAnchor
    public var font: FigureFont
    public var paint: FigurePaint
    /// Degrees, about `position`; −90 reads bottom to top.
    public var rotation: Double

    public init(_ string: String, at position: PlotPoint, anchor: FigureAnchor, font: FigureFont, paint: FigurePaint, rotation: Double = 0) {
        self.string = string
        self.position = position
        self.anchor = anchor
        self.font = font
        self.paint = paint
        self.rotation = rotation
    }

    /// Vertical distance from `position` to the baseline, before rotation, for a
    /// painter that draws text from its baseline (SVG).
    public var baselineOffset: Double {
        -anchor.y * font.lineHeight + font.baselineFromTop
    }
}

public indirect enum FigureElement: Sendable, Hashable {
    case fill(FigurePath, FigurePaint)
    case stroke(FigurePath, FigurePaint, FigureStroke)
    case text(FigureText)
    /// Children drawn clipped to a rectangle.
    case clipped(PlotRect, [FigureElement])
    case legend(FigureLegend)
    /// An SVG picture drawn into a rectangle (`PlotFigureBuilder+Structures.swift`).
    case image(FigureImage)
}

/// A whole figure: its size in points and what to draw, back to front.
public struct FigureScene: Sendable, Hashable {
    public var width: Double
    public var height: Double
    public var elements: [FigureElement]
    /// The typeface every text element is set in.
    public var fontFamily: FigureFont.Family

    public init(width: Double, height: Double, elements: [FigureElement] = [], fontFamily: FigureFont.Family = .system) {
        self.width = width
        self.height = height
        self.elements = elements
        self.fontFamily = fontFamily
    }
}

// MARK: - Size

/// A figure's physical size and, for PNG, its resolution.
public struct FigureSize: Sendable, Hashable, Codable {
    public enum Unit: String, Sendable, Hashable, CaseIterable, Codable {
        case centimeters, inches, points

        public var pointsPerUnit: Double {
            switch self {
            case .centimeters: 72 / 2.54
            case .inches: 72
            case .points: 1
            }
        }

        public var symbol: String {
            switch self {
            case .centimeters: "cm"
            case .inches: "in"
            case .points: "pt"
            }
        }
    }

    public var width: Double
    public var height: Double
    public var unit: Unit
    /// Pixels per inch for raster output.
    public var dpi: Double

    public static let dpiRange = 72.0...1200.0
    public static let pointRange = 72.0...4000.0
    /// Most pixels a PNG may have: 100 megapixels, about 400 MB as one RGBA bitmap
    /// before the renderer's and encoder's copies. Without it the largest size at the
    /// highest resolution (4000 pt at 1200 dpi, 66,667 px a side) would need about
    /// 16.6 GiB. A larger request keeps its physical size at a lower resolution.
    public static let maxPixelCount = 100_000_000

    public init(width: Double, height: Double, unit: Unit, dpi: Double = 300) {
        self.width = width
        self.height = height
        self.unit = unit
        self.dpi = dpi
    }

    /// The size as asked for, in points, before `pointRange` applies.
    public var requestedPoints: (width: Double, height: Double) {
        (width * unit.pointsPerUnit, height * unit.pointsPerUnit)
    }

    /// Size in PDF/SVG points (1/72 in), kept to a range a plot can lay out in.
    public var points: (width: Double, height: Double) {
        let requested = requestedPoints
        return (Self.clamp(requested.width, to: Self.pointRange), Self.clamp(requested.height, to: Self.pointRange))
    }

    /// Raster scale: pixels per point at `dpi`, kept to `dpiRange` and lowered further
    /// when the PNG would pass `maxPixelCount`.
    public var pixelScale: Double {
        let p = points
        let budget = (Double(Self.maxPixelCount) / (p.width * p.height)).squareRoot()
        return min(Self.clamp(dpi, to: Self.dpiRange) / 72, budget)
    }

    /// The resolution a PNG is written at: `dpi`, unless `dpiRange` or the pixel
    /// budget lowered it.
    public var effectiveDPI: Double { pixelScale * 72 }

    /// PNG size in pixels, never more than `maxPixelCount` in all.
    public var pixels: (width: Int, height: Int) {
        let p = points, scale = pixelScale
        let rounded = ((p.width * scale).rounded(), (p.height * scale).rounded())
        // Rounding both sides up can pass the budget by a few pixels; round down then.
        if rounded.0 * rounded.1 <= Double(Self.maxPixelCount) { return (Int(rounded.0), Int(rounded.1)) }
        return (Int((p.width * scale).rounded(.down)), Int((p.height * scale).rounded(.down)))
    }

    /// True when `pointRange` changed the width or height that was asked for.
    public var isSizeAdjusted: Bool {
        let requested = requestedPoints, actual = points
        return !(abs(requested.width - actual.width) <= 1e-9 && abs(requested.height - actual.height) <= 1e-9)
    }

    /// True when a PNG is written below the asked-for `dpi` (above 1200 dpi, or past the
    /// pixel budget) or above it (below 72 dpi).
    public var isResolutionAdjusted: Bool {
        abs(effectiveDPI - dpi) > 1e-6 * max(dpi, 1) || !dpi.isFinite
    }

    /// The size as it is actually drawn, in the same unit: dimensions inside
    /// `pointRange` and, for PNG, the effective resolution. What the export sheet shows.
    public var normalized: FigureSize {
        let p = points
        return FigureSize(width: p.width / unit.pointsPerUnit, height: p.height / unit.pointsPerUnit, unit: unit, dpi: effectiveDPI)
    }

    /// Clamps into `range`; infinity goes to the nearer end and NaN to the lower one.
    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard !value.isNaN else { return range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// The same physical size expressed in another unit.
    public func converted(to unit: Unit) -> FigureSize {
        let factor = self.unit.pointsPerUnit / unit.pointsPerUnit
        return FigureSize(width: width * factor, height: height * factor, unit: unit, dpi: dpi)
    }

    /// Common journal figure widths (single and double column) at a 4:3-ish height.
    public static let singleColumn = FigureSize(width: 8.5, height: 6.5, unit: .centimeters, dpi: 600)
    public static let doubleColumn = FigureSize(width: 17.5, height: 10, unit: .centimeters, dpi: 600)
}
