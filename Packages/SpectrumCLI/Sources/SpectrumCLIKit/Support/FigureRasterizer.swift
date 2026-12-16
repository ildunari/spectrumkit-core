import Foundation
import SpectrumCore
#if canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreText)
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
#endif

/// Draws a `FigureScene` into a bitmap and encodes it as PNG, TIFF, JPEG or BMP.
/// The app paints the same scene through SwiftUI; the command line has no SwiftUI,
/// so this paints it with CoreGraphics and CoreText. It is compiled only where
/// ImageIO exists (macOS); elsewhere every call fails with a clear message.
enum FigureRasterizer {
    static let unavailableMessage = "PNG, TIFF, JPEG and BMP figures need Apple's ImageIO, which this platform does not have. Use -f svg or -f pdf, or run spectrumkit on a Mac."

    static var isAvailable: Bool {
        #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreText)
        true
        #else
        false
        #endif
    }

    /// Default JPEG quality, as the app's export.
    static let defaultQuality = 0.9

    /// The encoded bitmap of `scene` at `size`'s pixel dimensions and resolution.
    /// `transparent` keeps alpha for PNG and TIFF; JPEG and BMP have none, so they are
    /// composited onto white then (the figure's own background fill is in the scene
    /// otherwise).
    static func data(
        for scene: FigureScene, format: FigureOutputFormat, palette: FigurePalette,
        size: FigureSize, transparent: Bool, quality: Double = defaultQuality
    ) throws -> Data {
        #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreText)
        precondition(format.isRaster, "Vector formats are written by SVGWriter and PDFWriter")
        let pixels = size.pixels
        let keepsAlpha = transparent && format.hasAlpha
        let image = try render(scene, palette: palette, width: pixels.width, height: pixels.height, keepsAlpha: keepsAlpha)
        return try encode(image, format: format, dpi: size.effectiveDPI, quality: quality)
        #else
        throw CLIError(unavailableMessage)
        #endif
    }
}

#if canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreText)
extension FigureRasterizer {
    static func render(_ scene: FigureScene, palette: FigurePalette, width: Int, height: Int, keepsAlpha: Bool) throws -> CGImage {
        guard width > 0, height > 0, width <= FigureSize.maxPixelCount / height,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: (keepsAlpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue
              ) else { throw CLIError("The figure could not be drawn at \(width) × \(height) px.") }
        if !keepsAlpha {
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        // Scene points, y down.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / scene.width, y: -CGFloat(height) / scene.height)
        context.setAllowsAntialiasing(true)
        context.setShouldSmoothFonts(false)
        let painter = Painter(context: context, palette: palette, sceneFamily: scene.fontFamily)
        for element in scene.elements { painter.paint(element) }
        guard let image = context.makeImage() else { throw CLIError("The figure could not be drawn.") }
        return image
    }

    static func encode(_ image: CGImage, format: FigureOutputFormat, dpi: Double, quality: Double) throws -> Data {
        let type: UTType = switch format {
        case .png: .png
        case .tiff: .tiff
        case .jpeg: .jpeg
        case .bmp: .bmp
        case .svg, .pdf: .png
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw CLIError("This Mac cannot write \(format.rawValue.uppercased()) images.")
        }
        var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        switch format {
        case .jpeg:
            properties[kCGImageDestinationLossyCompressionQuality] = min(max(quality, 0), 1)
        case .tiff:
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5] // LZW
        default: break
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw CLIError("The \(format.rawValue.uppercased()) image could not be written.")
        }
        return data as Data
    }

    /// Paints scene elements into a y-down `CGContext`.
    struct Painter {
        let context: CGContext
        let palette: FigurePalette
        let sceneFamily: FigureFont.Family

        func paint(_ element: FigureElement) {
            switch element {
            case .fill(let path, let paint):
                guard !path.subpaths.isEmpty else { return }
                context.saveGState()
                context.setFillColor(color(paint))
                context.addPath(Self.path(path))
                context.fillPath()
                context.restoreGState()

            case .stroke(let path, let paint, let stroke):
                guard !path.isEmpty else { return }
                context.saveGState()
                context.setStrokeColor(color(paint))
                context.setLineWidth(stroke.width)
                context.setLineCap(stroke.isRound ? .round : .butt)
                context.setLineJoin(stroke.bevelsJoins ? .bevel : (stroke.isRound ? .round : .miter))
                if stroke.dash.contains(where: { $0 > 0 }) { context.setLineDash(phase: 0, lengths: stroke.dash.map { CGFloat($0) }) }
                context.addPath(Self.path(path))
                context.strokePath()
                context.restoreGState()

            case .text(let text):
                paintText(text)

            case .clipped(let rect, let children):
                context.saveGState()
                context.clip(to: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
                for child in children { paint(child) }
                context.restoreGState()

            case .legend(let legend):
                for part in legend.elements() { paint(part) }

            case .image(let image):
                // Structure drawings made of the figure's own shapes; an SVG-only
                // picture needs a renderer the command line does not have.
                for shape in image.shapes ?? [] { paint(shape) }
            }
        }

        private func color(_ paint: FigurePaint) -> CGColor {
            let rgba = palette.color(paint.color)
            return CGColor(srgbRed: rgba.red, green: rgba.green, blue: rgba.blue, alpha: min(max(rgba.alpha * paint.opacity, 0), 1))
        }

        static func path(_ figurePath: FigurePath) -> CGPath {
            let path = CGMutablePath()
            for subpath in figurePath.subpaths {
                guard let first = subpath.first else { continue }
                path.move(to: CGPoint(x: first.x, y: first.y))
                if subpath.count > 1 { path.addLines(between: subpath.map { CGPoint(x: $0.x, y: $0.y) }) }
                if figurePath.isClosed { path.closeSubpath() }
            }
            return path
        }

        // MARK: Text

        private func paintText(_ text: FigureText) {
            guard !text.string.isEmpty else { return }
            let font = Self.font(for: text.font, sceneFamily: sceneFamily)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(text.paint),
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text.string, attributes: attributes))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.saveGState()
            context.translateBy(x: text.position.x, y: text.position.y)
            // Degrees, clockwise on the y-down page.
            if text.rotation != 0 { context.rotate(by: text.rotation * .pi / 180) }
            // The page is y down; flip the glyphs back upright.
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: -text.anchor.x * width, y: text.baselineOffset)
            CTLineDraw(line, context)
            context.restoreGState()
        }

        /// The scene text's font: Helvetica, a named family, or the system font (the
        /// emphasized one for semibold and bold).
        static func font(for font: FigureFont, sceneFamily: FigureFont.Family = .system) -> CTFont {
            let size = CGFloat(font.size)
            let bold = font.weight == .semibold || font.weight == .bold
            switch font.resolvedFamily(in: sceneFamily) {
            case .helvetica:
                return CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
            case .named(let name):
                let base = CTFontCreateWithName(name as CFString, size, nil)
                return bold ? (CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitBold, .traitBold) ?? base) : base
            case .system:
                return CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)
                    ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
            }
        }
    }
}
#endif
