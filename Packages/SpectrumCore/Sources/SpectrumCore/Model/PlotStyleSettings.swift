import Foundation

/// How the project's plot is labelled and dressed: its title, axis titles, grid,
/// background and fonts. Every field is optional and nil means the app's default,
/// so a project that never changes them stores nothing (`ViewSettings.plotStyle`
/// is nil, and the project stays format 3).
public struct PlotStyleSettings: Sendable, Hashable, Codable {
    /// The plot's title; nil or blank has none.
    public var title: String?
    /// Whether the title is drawn; nil draws it when there is one.
    public var showsTitle: Bool?
    /// Axis titles in place of the unit-derived ones ("Wavenumber (cm⁻¹)"); nil keeps those.
    public var xAxisTitle: String?
    public var yAxisTitle: String?
    /// Whether axis titles are drawn; nil draws them.
    public var showsAxisTitles: Bool?
    /// Whether text notes on the plot (`TextAnnotation`) are drawn; nil draws them.
    public var showsNotes: Bool?
    public var gridStyle: GridStyle?
    /// nil uses the asset catalog's grid color, which adapts to dark mode.
    public var gridColor: RGBAColor?
    /// Major grid steps; nil (or a nil axis) lets the plot pick nice steps.
    public var gridSpacing: GridSpacing?
    /// The plot area's fill; nil is the window's background. Drawn on screen only
    /// unless ``exportsBackground`` is true.
    public var backgroundColor: RGBAColor?
    /// Whether exported figures carry ``backgroundColor``; nil does not.
    public var exportsBackground: Bool?
    public var axisTitleFont: FigureFontSpec?
    public var tickLabelFont: FigureFontSpec?
    public var legendFont: FigureFontSpec?
    public var noteFont: FigureFontSpec?

    public init(
        title: String? = nil, showsTitle: Bool? = nil,
        xAxisTitle: String? = nil, yAxisTitle: String? = nil, showsAxisTitles: Bool? = nil,
        showsNotes: Bool? = nil,
        gridStyle: GridStyle? = nil, gridColor: RGBAColor? = nil, gridSpacing: GridSpacing? = nil,
        backgroundColor: RGBAColor? = nil, exportsBackground: Bool? = nil,
        axisTitleFont: FigureFontSpec? = nil, tickLabelFont: FigureFontSpec? = nil,
        legendFont: FigureFontSpec? = nil, noteFont: FigureFontSpec? = nil
    ) {
        self.title = title
        self.showsTitle = showsTitle
        self.xAxisTitle = xAxisTitle
        self.yAxisTitle = yAxisTitle
        self.showsAxisTitles = showsAxisTitles
        self.showsNotes = showsNotes
        self.gridStyle = gridStyle
        self.gridColor = gridColor
        self.gridSpacing = gridSpacing
        self.backgroundColor = backgroundColor
        self.exportsBackground = exportsBackground
        self.axisTitleFont = axisTitleFont
        self.tickLabelFont = tickLabelFont
        self.legendFont = legendFont
        self.noteFont = noteFont
    }

    /// Every field at its default.
    public var isEmpty: Bool { self == PlotStyleSettings() }

    /// Titles trimmed (blank ones nil), grid steps that are not finite and positive
    /// dropped, font sizes clamped; nil when nothing is left. Applied on every edit
    /// and when a project is read.
    public var storable: PlotStyleSettings? {
        var style = self
        style.title = Self.trimmed(title)
        style.xAxisTitle = Self.trimmed(xAxisTitle)
        style.yAxisTitle = Self.trimmed(yAxisTitle)
        style.gridSpacing = gridSpacing?.storable
        style.axisTitleFont = axisTitleFont?.storable
        style.tickLabelFont = tickLabelFont?.storable
        style.legendFont = legendFont?.storable
        style.noteFont = noteFont?.storable
        return style.isEmpty ? nil : style
    }

    /// The title to draw, or nil when there is none or it is hidden.
    public var visibleTitle: String? {
        guard showsTitle != false, let title = Self.trimmed(title) else { return nil }
        return title
    }

    /// `text` trimmed, or nil when nothing is left.
    static func trimmed(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// The grid's line pattern.
public enum GridStyle: String, Sendable, Hashable, Codable, CaseIterable {
    case solid, dotted, dashed

    public var title: String {
        switch self {
        case .solid: "Solid"
        case .dotted: "Dotted"
        case .dashed: "Dashed"
        }
    }
}

/// Fixed major grid steps, in the plot's display units; a nil axis is automatic.
public struct GridSpacing: Sendable, Hashable, Codable {
    public var x: Double?
    public var y: Double?

    public init(x: Double? = nil, y: Double? = nil) {
        self.x = x
        self.y = y
    }

    /// Only finite, positive steps are kept; nil when neither axis has one.
    public var storable: GridSpacing? {
        let cleaned = GridSpacing(x: x.flatMap(Self.usable), y: y.flatMap(Self.usable))
        return cleaned.x == nil && cleaned.y == nil ? nil : cleaned
    }

    private static func usable(_ step: Double) -> Double? { step.isFinite && step > 0 ? step : nil }
}

/// A font for one kind of figure text, stored without importing AppKit.
public struct FigureFontSpec: Sendable, Hashable, Codable {
    public enum Family: Sendable, Hashable, Codable {
        /// The system font, as on screen.
        case system
        /// Helvetica, which most journals ask for.
        case helvetica
        /// Any installed font family, by name. A missing family falls back to system.
        case named(String)
    }

    public enum Weight: String, Sendable, Hashable, Codable, CaseIterable {
        case regular, medium, semibold, bold
    }

    public var family: Family
    /// Size in points.
    public var size: Double
    public var weight: Weight

    public init(family: Family = .system, size: Double, weight: Weight = .regular) {
        self.family = family
        self.size = size
        self.weight = weight
    }

    /// Sizes a project may store, in points; anything else is clamped into this range.
    public static let sizeRange: ClosedRange<Double> = 4...72

    /// The size kept inside ``sizeRange`` (10 pt when not finite).
    public var storable: FigureFontSpec {
        var copy = self
        copy.size = size.isFinite ? min(max(size, Self.sizeRange.lowerBound), Self.sizeRange.upperBound) : 10
        return copy
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        family = try c.decode(Family.self, forKey: .family)
        size = try c.decode(Double.self, forKey: .size)
        // A weight this version does not know reads as regular.
        weight = try c.decodeIfPresent(String.self, forKey: .weight).flatMap(Weight.init(rawValue:)) ?? .regular
        self = storable
    }

    private enum CodingKeys: String, CodingKey { case family, size, weight }
}

/// Axis ranges the person locked, so zooming, Show All Data and new spectra leave
/// them alone. Each range is in the units and arrangement it was set in, with the
/// same rules as the saved zoom (`PlotSavedView`): x converts between x units, y
/// applies only in the y unit and arrangement it was set in, and never in Stacked.
public struct AxisLock: Sendable, Hashable, Codable {
    public var xRange: ClosedRange<Double>?
    public var yRange: ClosedRange<Double>?
    /// The x unit ``xRange`` is in; nil counts as the plot's unit.
    public var xUnit: XUnit?
    /// The y unit ``yRange`` is in; a y range without one is not applied.
    public var yUnit: YUnit?
    /// The arrangement ``yRange`` was set in.
    public var arrangement: PlotArrangement?

    public init(
        xRange: ClosedRange<Double>? = nil, yRange: ClosedRange<Double>? = nil,
        xUnit: XUnit? = nil, yUnit: YUnit? = nil, arrangement: PlotArrangement? = nil
    ) {
        self.xRange = xRange
        self.yRange = yRange
        self.xUnit = xUnit
        self.yUnit = yUnit
        self.arrangement = arrangement
    }

    /// Locks nothing: no usable x range, and no y range ``ranges(xUnit:yUnit:arrangement:)``
    /// could ever apply (one needs a y unit and an arrangement other than Stacked).
    public var isEmpty: Bool {
        let hasX = xRange.map(PlotSavedView.isUsable) ?? false
        let hasY = (yRange.map(PlotSavedView.isUsable) ?? false) && yUnit != nil
            && arrangement != nil && arrangement != .stacked
        return !hasX && !hasY
    }

    /// Each axis kept only when it can apply (an x range finite and increasing; a y
    /// range the same, with a y unit and a non-Stacked arrangement), dropped with its
    /// unit otherwise, so a non-finite bound never reaches the file. nil when
    /// neither is left.
    public var storable: AxisLock? {
        var lock = self
        if !(xRange.map(PlotSavedView.isUsable) ?? false) {
            lock.xRange = nil
            lock.xUnit = nil
        }
        let yUsable = (yRange.map(PlotSavedView.isUsable) ?? false) && yUnit != nil
            && arrangement != nil && arrangement != .stacked
        if !yUsable {
            lock.yRange = nil
            lock.yUnit = nil
            lock.arrangement = nil
        }
        return lock.isEmpty ? nil : lock
    }

    /// The locked ranges for a plot drawn in `xUnit`, `yUnit` and `arrangement`:
    /// x converted from the unit it was set in (nil when it has no value there), y
    /// only when set in this y unit and arrangement and the plot is not Stacked.
    public func ranges(
        xUnit plotX: XUnit, yUnit plotY: YUnit, arrangement plotArrangement: PlotArrangement
    ) -> (x: ClosedRange<Double>?, y: ClosedRange<Double>?) {
        var x: ClosedRange<Double>?
        if let range = xRange, PlotSavedView.isUsable(range) {
            let unit = xUnit ?? plotX
            x = unit == plotX ? range : XAxisConversion.convert(range, from: unit, to: plotX)
            if let converted = x, !PlotSavedView.isUsable(converted) { x = nil }
        }
        var y: ClosedRange<Double>?
        if let range = yRange, PlotSavedView.isUsable(range), plotArrangement != .stacked,
           yUnit == plotY, arrangement == plotArrangement {
            y = range
        }
        return (x, y)
    }
}

/// Editing the plot's labels and dress, and locking its axes. Each returns whether
/// anything changed, so an unchanged project is not marked edited.
extension Project {
    /// Applies `edit` to the plot style (starting from defaults when there is none).
    /// Blank titles become nil, grid steps that are not positive are dropped, font
    /// sizes are clamped, and a style left at every default is removed.
    @discardableResult
    public mutating func editPlotStyle(_ edit: (inout PlotStyleSettings) -> Void) -> Bool {
        var style = viewSettings.plotStyle ?? PlotStyleSettings()
        edit(&style)
        let updated = style.storable
        guard updated != viewSettings.plotStyle else { return false }
        viewSettings.plotStyle = updated
        return true
    }

    /// Locks the axes to `lock`, or unlocks them with nil (or a lock with no usable range).
    @discardableResult
    public mutating func setAxisLock(_ lock: AxisLock?) -> Bool {
        let updated = lock?.storable
        guard updated != viewSettings.axisLock else { return false }
        viewSettings.axisLock = updated
        return true
    }
}
