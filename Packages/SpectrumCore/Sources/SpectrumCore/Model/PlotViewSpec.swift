import Foundation

/// One of a window's plot views: an in-window tab with its own spectra shown,
/// arrangement, saved zoom, plot shape, cards, plot style, axis lock and display
/// offsets (docs/data-model.md, Plot views). Everything else in a project (the
/// spectra, their histories and styles, results) is shared by every view.
///
/// A project with one view stores none of these: its view is the top-level fields
/// (`SpectrumEntry.isVisible` and `displayOffset`, and ``ViewSettings``' range,
/// shape, cards, style and lock). With two or more, `ViewSettings.views` lists them
/// (format 4) and the top-level fields still hold the first view, so a reader that
/// knows nothing of views opens the project on that one.
public struct PlotViewSpec: Sendable, Hashable, Codable, Identifiable {
    public let id: UUID
    /// The tab's title. Never blank.
    public var name: String
    /// Entries the view leaves off the plot (`SpectrumEntry.id`), in project order.
    /// A spectrum added later is shown in every view.
    public var hiddenEntryIDs: [UUID]
    /// Overlay, Stacked, Offset or Waterfall; nil is Overlay.
    public var plotMode: ViewSettings.PlotMode?
    /// The Waterfall steps and fill (`ViewSettings.waterfall`); nil is the defaults.
    public var waterfall: WaterfallOptions?
    /// The saved zoom, as ``ViewSettings/visibleXRange`` and its companions hold it.
    public var visibleXRange: ClosedRange<Double>?
    public var visibleYRange: ClosedRange<Double>?
    public var visibleRangeXUnit: XUnit?
    public var visibleRangeYUnit: YUnit?
    public var visibleRangeArrangement: PlotArrangement?
    public var plotShape: PlotShape?
    public var plotCards: [String: PlotCardState]?
    public var plotStyle: PlotStyleSettings?
    public var axisLock: AxisLock?
    /// Display offsets by entry id (`UUID.uuidString`); nil while none is set.
    public var displayOffsets: [String: DisplayOffset]?

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = Self.storableName(name) ?? "View"
        hiddenEntryIDs = []
    }

    /// The same view with only its id and name: what the active view and a project's
    /// first view keep in `ViewSettings.views`, since their state is the top-level
    /// fields.
    public var stateless: PlotViewSpec { PlotViewSpec(id: id, name: name) }

    /// Whether the view holds nothing but its id and name.
    public var isStateless: Bool { self == stateless }

    /// `name` trimmed; nil when that leaves nothing.
    public static func storableName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, hiddenEntryIDs, plotMode, waterfall
        case visibleXRange, visibleYRange, visibleRangeXUnit, visibleRangeYUnit, visibleRangeArrangement
        case plotShape, plotCards, plotStyle, axisLock, displayOffsets
    }

    /// Any field may be missing: a view without a readable id gets a new one (so a
    /// damaged view never stops the project opening), a blank name reads as "View",
    /// and the style, lock and offsets are kept to the forms an edit stores.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = Self.storableName(try c.decodeIfPresent(String.self, forKey: .name) ?? "") ?? "View"
        hiddenEntryIDs = try c.decodeIfPresent([UUID].self, forKey: .hiddenEntryIDs) ?? []
        // A layout this version does not know reads as Overlay.
        plotMode = try? c.decodeIfPresent(ViewSettings.PlotMode.self, forKey: .plotMode)
        if plotMode == .overlay { plotMode = nil }
        waterfall = (try? c.decodeIfPresent(WaterfallOptions.self, forKey: .waterfall))?.storable
        visibleXRange = try c.decodeIfPresent(ClosedRange<Double>.self, forKey: .visibleXRange)
        visibleYRange = try c.decodeIfPresent(ClosedRange<Double>.self, forKey: .visibleYRange)
        visibleRangeXUnit = try? c.decodeIfPresent(XUnit.self, forKey: .visibleRangeXUnit)
        visibleRangeYUnit = try? c.decodeIfPresent(YUnit.self, forKey: .visibleRangeYUnit)
        visibleRangeArrangement = try? c.decodeIfPresent(PlotArrangement.self, forKey: .visibleRangeArrangement)
        plotShape = try c.decodeIfPresent(PlotShape.self, forKey: .plotShape)
        let cards = try c.decodeIfPresent([String: PlotCardState].self, forKey: .plotCards)
        plotCards = cards?.isEmpty == true ? nil : cards
        plotStyle = try c.decodeIfPresent(PlotStyleSettings.self, forKey: .plotStyle)?.storable
        axisLock = try c.decodeIfPresent(AxisLock.self, forKey: .axisLock)?.storable
        let offsets = (try c.decodeIfPresent([String: DisplayOffset].self, forKey: .displayOffsets) ?? [:])
            .compactMapValues(\.storable)
        displayOffsets = offsets.isEmpty ? nil : offsets
    }

    /// Unset fields are left out, so a view holds only what differs from a new one.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        if !hiddenEntryIDs.isEmpty { try c.encode(hiddenEntryIDs, forKey: .hiddenEntryIDs) }
        try c.encodeIfPresent(plotMode, forKey: .plotMode)
        try c.encodeIfPresent(waterfall, forKey: .waterfall)
        try c.encodeIfPresent(visibleXRange, forKey: .visibleXRange)
        try c.encodeIfPresent(visibleYRange, forKey: .visibleYRange)
        try c.encodeIfPresent(visibleRangeXUnit, forKey: .visibleRangeXUnit)
        try c.encodeIfPresent(visibleRangeYUnit, forKey: .visibleRangeYUnit)
        try c.encodeIfPresent(visibleRangeArrangement, forKey: .visibleRangeArrangement)
        try c.encodeIfPresent(plotShape, forKey: .plotShape)
        try c.encodeIfPresent(plotCards, forKey: .plotCards)
        try c.encodeIfPresent(plotStyle, forKey: .plotStyle)
        try c.encodeIfPresent(axisLock, forKey: .axisLock)
        try c.encodeIfPresent(displayOffsets, forKey: .displayOffsets)
    }
}

extension PlotViewSpec {
    /// The id a project's only view answers to while it stores no views. When a
    /// second view is made, the first keeps it.
    public static let firstViewID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    /// The first view's name while a project stores no views.
    public static let firstViewName = "View 1"

    /// The arrangement the view draws in.
    public var arrangement: PlotArrangement {
        (plotMode ?? .overlay).arrangement
    }
}

extension ViewSettings.PlotMode {
    /// The plot arrangement with the same name; Overlay for one the plot does not draw.
    public var arrangement: PlotArrangement {
        PlotArrangement(rawValue: rawValue) ?? .overlay
    }

    /// The saved layout for `arrangement`; Overlay for one the file cannot name.
    public init(_ arrangement: PlotArrangement) {
        self = Self(rawValue: arrangement.rawValue) ?? .overlay
    }
}

extension UndoActionName {
    public static let newView = "New View"
    public static let duplicateView = "Duplicate View"
    public static let closeView = "Close View"
    public static let renameView = "Rename View"
    public static let switchView = "Switch View"
    public static let showInView = "Show in View"
}
