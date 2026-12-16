import Foundation

/// A line pattern a person picks for a spectrum. Without one, a spectrum past the
/// fifth gets the series dash pattern of its place (`PlotFigureBuilder.dash(forStyle:)`).
public enum LineDash: String, Sendable, Hashable, Codable, CaseIterable {
    case solid, dashed, dotted

    /// Dash and gap lengths in points, drawn with round caps.
    public var pattern: [Double] {
        switch self {
        case .solid: []
        case .dashed: [6, 3]
        case .dotted: [1, 3]
        }
    }

    public var title: String {
        switch self {
        case .solid: "Solid"
        case .dashed: "Dashed"
        case .dotted: "Dotted"
        }
    }
}

/// A symbol drawn at each sample of a spectrum. nil on an entry and ``none`` both
/// draw no markers; ``none`` records that a person turned them off.
public enum TraceMarker: String, Sendable, Hashable, Codable, CaseIterable {
    case none, circle, square, triangle, diamond, cross

    public var title: String {
        switch self {
        case .none: "None"
        case .circle: "Circle"
        case .square: "Square"
        case .triangle: "Triangle"
        case .diamond: "Diamond"
        case .cross: "Cross"
        }
    }

    /// Whether this marker draws anything.
    public var isVisible: Bool { self != .none }
}

/// How one spectrum is drawn on the plot and in exported figures: its series slot
/// (the palette color and, past seven, a dash), and the color, dash, width and
/// marker the person set, which take over from the slot's.
public struct TraceStyle: Sendable, Hashable {
    /// Palette slot plus five times the band of five the spectrum's place falls in.
    public var styleIndex: Int
    /// A color the person picked or a Colorize run set; nil uses the series color.
    public var color: RGBAColor?
    public var dash: LineDash?
    /// Line width in points; nil uses ``PlotFigureBuilder/traceLineWidth``.
    public var width: Double?
    /// A symbol at each sample; nil draws none.
    public var marker: TraceMarker?
    /// Marker size in points; nil uses ``defaultMarkerSize``.
    public var markerSize: Double?

    public init(
        styleIndex: Int, color: RGBAColor? = nil, dash: LineDash? = nil, width: Double? = nil,
        marker: TraceMarker? = nil, markerSize: Double? = nil
    ) {
        self.styleIndex = styleIndex
        self.color = color
        self.dash = dash
        self.width = width
        self.marker = marker
        self.markerSize = markerSize
    }

    /// The marker sizes offered in the Style menu, in points.
    public static let markerSizeChoices: [Double] = [3, 5, 7, 10]

    /// The size of a marker set without one, in points.
    public static let defaultMarkerSize: Double = 5

    /// Marker sizes a project may store; anything else is clamped into this range.
    public static let markerSizeRange: ClosedRange<Double> = 1...24

    /// `size` kept inside `markerSizeRange`, or nil when it is not finite (unset).
    public static func storableMarkerSize(_ size: Double?) -> Double? {
        size.flatMap { $0.isFinite ? min(max($0, markerSizeRange.lowerBound), markerSizeRange.upperBound) : nil }
    }

    /// The marker size in points, with nil read as ``defaultMarkerSize``.
    public var resolvedMarkerSize: Double { markerSize ?? Self.defaultMarkerSize }

    /// The marker to draw, or nil when there is none (unset or ``TraceMarker/none``).
    public var visibleMarker: TraceMarker? { marker.flatMap { $0.isVisible ? $0 : nil } }

    /// The widths offered in the Style menu, in points.
    public static let widthChoices: [Double] = [0.75, 1.25, 2, 3]

    /// Widths a project may store; anything else is clamped into this range.
    public static let widthRange: ClosedRange<Double> = 0.25...8

    /// `width` kept inside `widthRange`, or nil when it is not finite (unset).
    public static func storableWidth(_ width: Double?) -> Double? {
        width.flatMap { $0.isFinite ? min(max($0, widthRange.lowerBound), widthRange.upperBound) : nil }
    }

    public var figureColor: FigureColor {
        color.map { .literal($0) } ?? .series(styleIndex)
    }

    /// The dash pattern for this line's width. Round caps reach half the width into
    /// each gap, so a line wider than the default stretches its pattern by the same
    /// factor; otherwise a 3 pt dashed line closes its gaps and reads as solid.
    public var dashPattern: [Double] { dashPattern(forWidth: lineWidth) }

    /// The pattern scaled for a stroke `width` wide, which can differ from
    /// ``lineWidth`` when the plot's thickness or a selection widens the line.
    public func dashPattern(forWidth width: Double) -> [Double] {
        let base = dash?.pattern ?? PlotFigureBuilder.dash(forStyle: styleIndex)
        let scale = max(1, width / PlotFigureBuilder.traceLineWidth)
        return scale == 1 ? base : base.map { $0 * scale }
    }

    public var lineWidth: Double {
        width ?? PlotFigureBuilder.traceLineWidth
    }

    /// The width while the spectrum is selected: as much wider as the default
    /// emphasis, so a thick line still stands out.
    public var emphasizedLineWidth: Double {
        lineWidth + (PlotFigureBuilder.emphasizedLineWidth - PlotFigureBuilder.traceLineWidth)
    }

    /// The style of each entry, by entry id: the palette slot of its stored `SeriesN`
    /// color (or of its place, for other colors), in the band of five its place
    /// among all entries falls in, so hiding a spectrum restyles nothing; plus the
    /// custom color, dash, width and marker it carries.
    public static func styles(for entries: [SpectrumEntry]) -> [UUID: TraceStyle] {
        styles(forRows: entries.map {
            (id: $0.id, color: $0.color, dash: $0.lineDash, width: $0.lineWidth, marker: $0.marker, markerSize: $0.markerSize)
        })
    }

    /// ``styles(for:)`` for rows that are not `SpectrumEntry` values (the app's sidebar rows).
    public static func styles<ID: Hashable>(
        forRows rows: [(id: ID, color: ColorReference, dash: LineDash?, width: Double?)]
    ) -> [ID: TraceStyle] {
        styles(forRows: rows.map { (id: $0.id, color: $0.color, dash: $0.dash, width: $0.width, marker: nil, markerSize: nil) })
    }

    /// ``styles(forRows:)`` for rows that also carry a marker.
    public static func styles<ID: Hashable>(
        forRows rows: [(id: ID, color: ColorReference, dash: LineDash?, width: Double?, marker: TraceMarker?, markerSize: Double?)]
    ) -> [ID: TraceStyle] {
        let count = ColorReference.seriesPaletteCount
        var result: [ID: TraceStyle] = [:]
        for (position, row) in rows.enumerated() where result[row.id] == nil {
            let slot = row.color.seriesSlot ?? position % count
            var custom: RGBAColor?
            if case let .custom(rgba) = row.color { custom = rgba }
            result[row.id] = TraceStyle(
                styleIndex: slot + count * (position / count), color: custom, dash: row.dash, width: row.width,
                marker: row.marker, markerSize: row.markerSize
            )
        }
        return result
    }
}

extension ColorReference {
    /// The zero-based palette slot of a `SeriesN` asset color, or nil for other colors.
    public var seriesSlot: Int? {
        guard case let .asset(name) = self, name.hasPrefix("Series"),
              let number = Int(name.dropFirst("Series".count)),
              (1...Self.seriesPaletteCount).contains(number) else { return nil }
        return number - 1
    }
}
