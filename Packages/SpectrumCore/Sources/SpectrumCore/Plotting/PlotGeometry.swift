import Foundation

// Plain value types for plot geometry. They use Double rather than CGFloat/CGRect so
// this file has no CoreGraphics dependency and the plotting maths builds and tests
// on Linux as well as macOS.

// Data-space points use `PlotPoint` (Model/Results.swift).

/// A rectangle in view space. `y` grows downward, as in SwiftUI and AppKit flipped views.
public struct PlotRect: Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// Builds the rectangle spanned by two corners given in any order, such as the start
    /// and current point of a drag.
    public init(corner a: PlotPoint, corner b: PlotPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }

    public func contains(_ point: PlotPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }
}

/// How several spectra share the plot area.
public enum PlotArrangement: String, Sendable, Hashable, CaseIterable, Codable {
    /// All traces on one set of axes.
    case overlay
    /// One panel per trace, sharing the x axis.
    case stacked
    /// One set of axes, each trace shifted up by a constant step.
    case offset
    /// One set of axes, the traces spread evenly along x and y and drawn back to
    /// front, the first at the back (`WaterfallLayout`), optionally filled so a
    /// front trace hides those behind it. Saved as format 4.
    case waterfall
}

/// Order of a spectrum's x values. FTIR exports are usually descending. Unlike the
/// CSV importer's `XOrder`, this also covers unsorted data, which drawing must handle.
///
/// Detecting it walks the whole array, so callers that draw or sample the same
/// spectrum repeatedly should detect it once and pass it in.
public enum SampleOrder: Sendable, Equatable {
    case ascending
    case descending
    case unordered

    public static func detect(_ x: [Double], count: Int? = nil) -> SampleOrder {
        let count = min(count ?? x.count, x.count)
        guard count > 1 else { return .ascending }
        var ascending = true
        var descending = true
        for i in 1..<count {
            if x[i] < x[i - 1] { ascending = false }
            if x[i] > x[i - 1] { descending = false }
            if !ascending && !descending { return .unordered }
        }
        return ascending ? .ascending : .descending
    }
}

/// Where one trace is drawn relative to its data: the person's display offset
/// (`DisplayOffset`: x shift, y scale, y shift) plus the arrangement's own vertical
/// step (Offset). Drawn x is `x + dx`; drawn y is `y × yScale + dy`. Every layer
/// that marks a point on a trace (peaks, notes, band numbers, fits, cursor dots,
/// markers) places it through the same transform, so it stays on its curve.
public struct TraceTransform: Sendable, Hashable {
    public var dx: Double
    public var dy: Double
    public var yScale: Double

    public init(dx: Double = 0, dy: Double = 0, yScale: Double = 1) {
        self.dx = dx
        self.dy = dy
        self.yScale = yScale
    }

    /// A display offset with the arrangement's step added on top: vertical for
    /// Offset, both ways for Waterfall (`xShift`).
    public init(offset: DisplayOffset?, shift: Double = 0, xShift: Double = 0) {
        let offset = offset ?? .identity
        self.init(dx: offset.dx + xShift, dy: offset.dy + shift, yScale: offset.yScale)
    }

    public static let identity = TraceTransform()

    public var isIdentity: Bool { dx == 0 && dy == 0 && yScale == 1 }

    /// The drawn position of the data point (`x`, `y`), in plot (data-space) units.
    public func point(x: Double, y: Double) -> PlotPoint {
        PlotPoint(x: x + dx, y: y * yScale + dy)
    }

    /// The drawn x of data x.
    public func x(_ x: Double) -> Double { x + dx }

    /// The drawn y of data y.
    public func y(_ y: Double) -> Double { y * yScale + dy }

    /// The data point drawn at `drawn` (plot units): the inverse of `point(x:y:)`.
    public func dataPoint(_ drawn: PlotPoint) -> PlotPoint {
        PlotPoint(x: drawn.x - dx, y: yScale == 0 ? drawn.y - dy : (drawn.y - dy) / yScale)
    }

    /// The data x drawn at axis x `axisX`.
    public func dataX(atAxis axisX: Double) -> Double { axisX - dx }

    /// The data x range drawn inside the axis window `window`.
    public func dataXRange(in window: ClosedRange<Double>) -> ClosedRange<Double> {
        (window.lowerBound - dx)...(window.upperBound - dx)
    }

    /// A data y range as drawn; a negative scale swaps the ends.
    public func yRange(_ range: ClosedRange<Double>) -> ClosedRange<Double> {
        let a = y(range.lowerBound), b = y(range.upperBound)
        return min(a, b)...max(a, b)
    }

    /// A data x range as drawn.
    public func xRange(_ range: ClosedRange<Double>) -> ClosedRange<Double> {
        (range.lowerBound + dx)...(range.upperBound + dx)
    }

    /// The transform at `index`, identity past the end.
    public static func at(_ index: Int, in transforms: [TraceTransform]) -> TraceTransform {
        transforms.indices.contains(index) ? transforms[index] : .identity
    }
}
