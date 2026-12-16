/// Width-to-height shapes offered for an exported figure. Spectra are drawn wider
/// than tall, since peaks are narrow along x; 3:2 is the usual journal default, and
/// square is there for small panels or a figure made square on purpose.
public enum FigureAspect: String, Sendable, Hashable, CaseIterable, Codable {
    case fourThree = "4:3"
    case threeTwo = "3:2"
    case sixteenNine = "16:9"
    case square

    /// The shape a new figure starts with.
    public static let `default` = FigureAspect.threeTwo

    /// Width divided by height.
    public var ratio: Double {
        switch self {
        case .fourThree: 4.0 / 3
        case .threeTwo: 3.0 / 2
        case .sixteenNine: 16.0 / 9
        case .square: 1
        }
    }

    public var title: String {
        self == .square ? "Square" : rawValue
    }

    /// `size` with its width kept and its height set to this shape. When a side
    /// would fall outside `FigureSize.pointRange`, both sides scale together so
    /// the figure keeps this shape.
    public func keepingWidth(of size: FigureSize) -> FigureSize {
        var shaped = size
        shaped.height = size.width / ratio
        return Self.inRange(shaped)
    }

    /// `size` with its height kept and its width set to this shape, scaled into
    /// `FigureSize.pointRange` like `keepingWidth(of:)`.
    public func keepingHeight(of size: FigureSize) -> FigureSize {
        var shaped = size
        shaped.width = size.height * ratio
        return Self.inRange(shaped)
    }

    /// Scales both sides by one factor so neither leaves `FigureSize.pointRange`.
    /// Every shape here is far narrower than the range's 72 : 4000, so one factor
    /// always fits.
    static func inRange(_ size: FigureSize) -> FigureSize {
        let points = size.requestedPoints
        let short = min(points.width, points.height), long = max(points.width, points.height)
        guard short > 0, short.isFinite, long.isFinite else { return size }
        let range = FigureSize.pointRange
        var factor = 1.0
        if short < range.lowerBound { factor = range.lowerBound / short }
        if long * factor > range.upperBound { factor = range.upperBound / long }
        guard factor != 1 else { return size }
        var scaled = size
        scaled.width *= factor
        scaled.height *= factor
        return scaled
    }
}

/// The plot's shape on screen, saved with each project (Kosta, 2026-10-11). Locked,
/// the axes box keeps `aspect` exactly: it fills the width it is given and stops
/// growing taller at width / ratio, and when the height runs short it narrows
/// instead of flattening. Unlocked, the plot fills all the room it is given.
public struct PlotShape: Sendable, Hashable, Codable {
    public var aspect: FigureAspect
    public var isLocked: Bool

    /// Locked at 3:2, the export default (#167).
    public static let `default` = PlotShape(aspect: .default, isLocked: true)

    public init(aspect: FigureAspect = .default, isLocked: Bool = true) {
        self.aspect = aspect
        self.isLocked = isLocked
    }

    /// A short description such as "3:2, locked" or "Unlocked".
    public var summary: String {
        isLocked ? "\(aspect.title), locked" : "Unlocked"
    }
}

/// Sizes the plot on screen for its ``PlotShape``. The plot is the axes box plus
/// fixed margins; the shape applies to the axes box.
public enum PlotAspectLimit {
    /// The width and height to give a plot in `available` room. Locked, the axes
    /// box (the plot less `horizontalMargins` across and `verticalMargins` down)
    /// has the shape's ratio and is as large as fits; unlocked, the plot takes all
    /// of `available`. Never larger than `available`, never negative. A locked shape
    /// never goes below `minimum` on either side (capped at `available`): the plot
    /// view will not draw smaller, so in that little room the ratio gives way rather
    /// than the view overflowing the size given here.
    public static func plotSize(
        available: (width: Double, height: Double), shape: PlotShape,
        horizontalMargins: Double, verticalMargins: Double,
        minimum: (width: Double, height: Double) = (0, 0)
    ) -> (width: Double, height: Double) {
        let width = max(available.width, 0), height = max(available.height, 0)
        guard shape.isLocked else { return (width, height) }
        let shaped = lockedSize(width: width, height: height, ratio: shape.aspect.ratio, horizontalMargins: horizontalMargins, verticalMargins: verticalMargins)
        return (
            min(width, max(shaped.width, minimum.width)),
            min(height, max(shaped.height, minimum.height))
        )
    }

    private static func lockedSize(
        width: Double, height: Double, ratio: Double, horizontalMargins: Double, verticalMargins: Double
    ) -> (width: Double, height: Double) {
        let axesWidth = max(width - horizontalMargins, 0)
        let axesHeight = max(height - verticalMargins, 0)
        if axesWidth / ratio <= axesHeight {
            return (width, min(height, axesWidth / ratio + verticalMargins))
        }
        // Too short for the full width: keep the shape and narrow the plot.
        return (min(width, axesHeight * ratio + horizontalMargins), height)
    }
}
