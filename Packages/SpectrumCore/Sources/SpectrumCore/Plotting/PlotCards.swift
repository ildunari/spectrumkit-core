import Foundation

// Cards floating over the plot (the spectrum legend, the band groups card, structure
// and fragment thumbnails, the unit notice and the Colorize note) can be moved,
// resized and minimized (Kosta, 2026-10-13). This file holds what is saved and the
// geometry, so both are tested without a view.

/// Where a card the user moved sits, as a fraction of the room the plot frame
/// leaves around it: 0 is flush with the left or top edge, 1 flush with the right
/// or bottom. A card stays inside the plot however the window is resized.
public struct PlotCardPosition: Sendable, Hashable, Codable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// A card's size in points, once the user has resized it.
public struct PlotCardSize: Sendable, Hashable, Codable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// What the user changed about one card. Every field left at its default means the
/// card is laid out automatically.
public struct PlotCardState: Sendable, Hashable, Codable {
    /// For cards that float over the plot frame (legend, groups card, notices).
    public var position: PlotCardPosition?
    /// For cards that follow the data (group fragments): the card's top-center in
    /// data coordinates, as `StructureEntry.pinnedPosition` is for a structure.
    public var anchor: PlotPoint?
    public var size: PlotCardSize?
    public var isMinimized: Bool

    public init(position: PlotCardPosition? = nil, anchor: PlotPoint? = nil, size: PlotCardSize? = nil, isMinimized: Bool = false) {
        self.position = position
        self.anchor = anchor
        self.size = size
        self.isMinimized = isMinimized
    }

    /// Nothing changed: the card is where and how big the app would put it.
    public var isAutomatic: Bool { position == nil && anchor == nil && size == nil && !isMinimized }

    private enum CodingKeys: String, CodingKey { case position, anchor, size, isMinimized }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        position = try c.decodeIfPresent(PlotCardPosition.self, forKey: .position)
        anchor = try c.decodeIfPresent(PlotPoint.self, forKey: .anchor)
        size = try c.decodeIfPresent(PlotCardSize.self, forKey: .size)
        isMinimized = try c.decodeIfPresent(Bool.self, forKey: .isMinimized) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(position, forKey: .position)
        try c.encodeIfPresent(anchor, forKey: .anchor)
        try c.encodeIfPresent(size, forKey: .size)
        if isMinimized { try c.encode(true, forKey: .isMinimized) }
    }
}

/// The keys cards are saved under in `ViewSettings.plotCards`. Structures keep
/// theirs on the `StructureEntry` itself, since they are saved with the project.
public enum PlotCardID {
    public static let legend = "legend"
    public static let bandGroups = "bandGroups"
    public static let unitNotice = "unitNotice"
    public static let colorizeNote = "colorizeNote"

    /// A band-rule fragment, which is derived from the analysis and not saved anywhere else.
    public static func fragment(_ id: UUID) -> String { "fragment.\(id.uuidString)" }
}

extension ViewSettings {
    /// A card's saved state; automatic when nothing was saved.
    public func card(_ id: String) -> PlotCardState {
        plotCards?[id] ?? PlotCardState()
    }

    /// Saves a card's state. An automatic card is removed, and an empty map is
    /// left out of the file, so projects whose cards were never touched keep
    /// the same bytes.
    public mutating func setCard(_ id: String, _ state: PlotCardState) {
        var cards = plotCards ?? [:]
        cards[id] = state.isAutomatic ? nil : state
        plotCards = cards.isEmpty ? nil : cards
    }
}

extension StructureEntry {
    /// The card's size and minimized state; nil while automatic.
    public var cardState: PlotCardState {
        get { card ?? PlotCardState() }
        set { card = newValue.isAutomatic ? nil : newValue }
    }
}

/// The smallest and largest a card may be resized to.
public struct PlotCardLimits: Sendable, Hashable {
    public var minimum: PlotCardSize
    public var maximum: PlotCardSize

    public init(minimum: PlotCardSize, maximum: PlotCardSize) {
        self.minimum = minimum
        self.maximum = maximum
    }

    /// `size` kept between the limits, and no bigger than `bounds`.
    public func clamp(_ size: PlotCardSize, within bounds: PlotRect? = nil) -> PlotCardSize {
        var maxWidth = maximum.width, maxHeight = maximum.height
        if let bounds {
            maxWidth = min(maxWidth, bounds.width)
            maxHeight = min(maxHeight, bounds.height)
        }
        return PlotCardSize(
            width: min(max(size.width, minimum.width), max(maxWidth, minimum.width)),
            height: min(max(size.height, minimum.height), max(maxHeight, minimum.height))
        )
    }
}

/// The edge or corner a resize drags. Physical sides, like the plot's margins.
public enum PlotCardHandle: String, Sendable, CaseIterable {
    case top, bottom, left, right, topLeft, topRight, bottomLeft, bottomRight

    public var movesLeft: Bool { self == .left || self == .topLeft || self == .bottomLeft }
    public var movesRight: Bool { self == .right || self == .topRight || self == .bottomRight }
    public var movesTop: Bool { self == .top || self == .topLeft || self == .topRight }
    public var movesBottom: Bool { self == .bottom || self == .bottomLeft || self == .bottomRight }
}

/// Moving, resizing and saving a card's frame, in plot view points.
public enum PlotCardGeometry {
    /// `rect` moved the least distance that puts it wholly inside `bounds`. A card
    /// bigger than the bounds keeps its top-left corner at theirs.
    public static func clamped(_ rect: PlotRect, in bounds: PlotRect) -> PlotRect {
        var r = rect
        r.x = max(bounds.minX, min(r.x, bounds.maxX - r.width))
        r.y = max(bounds.minY, min(r.y, bounds.maxY - r.height))
        return r
    }

    /// `rect` dragged by `dx`, `dy`, kept inside `bounds`.
    public static func moved(_ rect: PlotRect, dx: Double, dy: Double, in bounds: PlotRect) -> PlotRect {
        clamped(PlotRect(x: rect.x + dx, y: rect.y + dy, width: rect.width, height: rect.height), in: bounds)
    }

    /// `rect` with `handle` dragged by `dx`, `dy`. The opposite edges stay put; the
    /// size stays within `limits` and the dragged edges inside `bounds`.
    public static func resized(_ rect: PlotRect, handle: PlotCardHandle, dx: Double, dy: Double, limits: PlotCardLimits, in bounds: PlotRect) -> PlotRect {
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        let minWidth = limits.minimum.width, minHeight = limits.minimum.height
        let maxWidth = limits.maximum.width, maxHeight = limits.maximum.height
        if handle.movesLeft {
            minX = min(max(rect.minX + dx, maxX - maxWidth, bounds.minX), maxX - minWidth)
        }
        if handle.movesRight {
            maxX = max(min(rect.maxX + dx, minX + maxWidth, bounds.maxX), minX + minWidth)
        }
        if handle.movesTop {
            minY = min(max(rect.minY + dy, maxY - maxHeight, bounds.minY), maxY - minHeight)
        }
        if handle.movesBottom {
            maxY = max(min(rect.maxY + dy, minY + maxHeight, bounds.maxY), minY + minHeight)
        }
        // A minimum bigger than the room left pushes the card back inside.
        return clamped(PlotRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY), in: bounds)
    }

    /// The saved position of a card at `rect`: its share of the free room.
    public static func position(of rect: PlotRect, in bounds: PlotRect) -> PlotCardPosition {
        func fraction(_ value: Double, _ low: Double, _ room: Double) -> Double {
            room > 0 ? min(max((value - low) / room, 0), 1) : 0
        }
        return PlotCardPosition(
            x: fraction(rect.minX, bounds.minX, bounds.width - rect.width),
            y: fraction(rect.minY, bounds.minY, bounds.height - rect.height)
        )
    }

    /// Where a card of `size` at the saved `position` goes inside `bounds`.
    public static func rect(at position: PlotCardPosition, size: PlotCardSize, in bounds: PlotRect) -> PlotRect {
        let x = bounds.minX + max(bounds.width - size.width, 0) * min(max(position.x, 0), 1)
        let y = bounds.minY + max(bounds.height - size.height, 0) * min(max(position.y, 0), 1)
        return PlotRect(x: x, y: y, width: size.width, height: size.height)
    }
}
