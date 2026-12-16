import Foundation

/// How thick the plot draws its traces, on screen and in exports.
public enum PlotLineThickness: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case thin, normal, thick, presentation

    public var id: Self { self }

    /// Stroke width in points.
    public var lineWidth: Double {
        switch self {
        case .thin: 1
        case .normal: PlotFigureBuilder.traceLineWidth
        case .thick: 2.5
        case .presentation: 3.5
        }
    }

    public var title: String {
        switch self {
        case .thin: "Thin"
        case .normal: "Normal"
        case .thick: "Thick"
        case .presentation: "Presentation"
        }
    }
}

/// Dots on each measured sample, drawn only when the plot is zoomed in far enough
/// that they stand apart; zoomed out they would merge into a thick line.
public enum PlotSamplePoints {
    /// Dots show when the samples inside the window are at least this far apart on
    /// average, in points.
    public static let minimumSpacing = 4.0

    /// Whether `count` samples across a plot `plotWidth` points wide are far enough
    /// apart to draw as dots.
    public static func areShown(count: Int, plotWidth: Double) -> Bool {
        guard count > 0, plotWidth > 0 else { return false }
        return plotWidth / Double(count) >= minimumSpacing
    }

    /// The most samples a window `plotWidth` points wide can hold with dots shown.
    public static func maximumCount(plotWidth: Double) -> Int {
        max(0, Int((plotWidth / minimumSpacing).rounded(.down)))
    }

    /// Whether samples drawn at these screen x positions (in sample order) stand
    /// far enough apart for dots: the median gap between neighbours is at least
    /// ``minimumSpacing``. The median follows the samples themselves, so a window
    /// where data is sparse in one part and dense in another, or that only part of
    /// the trace crosses, is judged by its typical spacing rather than by the
    /// panel's width over the count. A single sample counts as apart.
    public static func areShown(screenX: [Double]) -> Bool {
        guard !screenX.isEmpty else { return false }
        guard screenX.count > 1 else { return true }
        // Sorted first, so a trace stored out of x order is measured between
        // samples that sit next to each other on screen.
        let ordered = screenX.sorted()
        var gaps = zip(ordered, ordered.dropFirst()).map { $1 - $0 }
        gaps.sort()
        let middle = gaps.count / 2
        let median = gaps.count % 2 == 1 ? gaps[middle] : (gaps[middle - 1] + gaps[middle]) / 2
        return median >= minimumSpacing
    }

    /// The most samples worth gathering before ``areShown(screenX:)`` must fail:
    /// a median gap of ``minimumSpacing`` needs half the gaps at least that wide.
    public static func gatherLimit(plotWidth: Double) -> Int {
        2 * maximumCount(plotWidth: plotWidth) + 1
    }

    /// A dot's radius for a line `lineWidth` wide: a little wider than the line, so
    /// it reads as a dot on it at every thickness.
    public static func radius(lineWidth: Double) -> Double {
        lineWidth / 2 + 1.25
    }

    /// A dot as a 12-sided polygon, round enough at these sizes and a third of the
    /// points of `FigurePath.circle`.
    public static func dot(center: PlotPoint, radius: Double) -> [PlotPoint] {
        (0..<12).map { step in
            let angle = Double(step) * .pi / 6
            return PlotPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
    }
}
