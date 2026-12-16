import ArgumentParser
import Foundation
import SpectrumCore

/// The file formats `spectrumkit figure` writes, the same set as the app's export
/// sheet. SVG and PDF are written by SpectrumCore on every platform; the bitmap
/// formats go through Apple's ImageIO and exist only on macOS.
enum FigureOutputFormat: String, CaseIterable, ExpressibleByArgument {
    case svg, pdf, png, tiff, jpeg, bmp

    init?(argument: String) {
        switch argument.lowercased() {
        case "jpg": self = .jpeg
        case "tif": self = .tiff
        case let name: self.init(rawValue: name)
        }
    }

    static var allValueStrings: [String] { allCases.map(\.rawValue) }

    var isRaster: Bool { self != .svg && self != .pdf }

    /// JPEG and BMP cannot hold transparency.
    var hasAlpha: Bool { self == .png || self == .tiff }

    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }

    /// The format a file name's extension asks for.
    init?(fileName: String) {
        self.init(argument: (fileName as NSString).pathExtension)
    }

    /// Formats this build can write: the raster ones need ImageIO.
    static var available: [FigureOutputFormat] {
        allCases.filter { !$0.isRaster || FigureRasterizer.isAvailable }
    }
}
