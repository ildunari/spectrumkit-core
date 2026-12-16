import Foundation

/// How spectra are drawn: color, line pattern and width, set per entry from the
/// sidebar's Style menu or by Colorize. Each returns whether anything changed, so an
/// unchanged project is not marked edited.
extension Project {
    @discardableResult
    public mutating func setColor(_ color: ColorReference, on ids: Set<UUID>) -> Bool {
        var changed = false
        for index in entries.indices where ids.contains(entries[index].id) && entries[index].color != color {
            entries[index].color = color
            changed = true
        }
        return changed
    }

    /// Gives each entry in `colors` its own color, as Colorize does.
    @discardableResult
    public mutating func setColors(_ colors: [UUID: ColorReference]) -> Bool {
        var changed = false
        for index in entries.indices {
            guard let color = colors[entries[index].id], entries[index].color != color else { continue }
            entries[index].color = color
            changed = true
        }
        return changed
    }

    /// Puts each entry back on the series color of its place in the project, as
    /// imported spectra get (`ColorReference.series`).
    @discardableResult
    public mutating func resetColors(on ids: Set<UUID>) -> Bool {
        var colors: [UUID: ColorReference] = [:]
        for (position, entry) in entries.enumerated() where ids.contains(entry.id) {
            colors[entry.id] = .series(position)
        }
        return setColors(colors)
    }

    /// Sets the line pattern, or with nil returns to the series pattern.
    @discardableResult
    public mutating func setLineDash(_ dash: LineDash?, on ids: Set<UUID>) -> Bool {
        var changed = false
        for index in entries.indices where ids.contains(entries[index].id) && entries[index].lineDash != dash {
            entries[index].lineDash = dash
            changed = true
        }
        return changed
    }

    /// Sets the line width in points (kept inside `TraceStyle.widthRange`), or with
    /// nil returns to the default width.
    @discardableResult
    public mutating func setLineWidth(_ width: Double?, on ids: Set<UUID>) -> Bool {
        let width = TraceStyle.storableWidth(width)
        var changed = false
        for index in entries.indices where ids.contains(entries[index].id) && entries[index].lineWidth != width {
            entries[index].lineWidth = width
            changed = true
        }
        return changed
    }

    /// Sets the marker, or with nil removes it. `size` (kept inside
    /// `TraceStyle.markerSizeRange`) is stored with it; nil uses the default size.
    @discardableResult
    public mutating func setMarker(_ marker: TraceMarker?, size: Double? = nil, on ids: Set<UUID>) -> Bool {
        let size = marker == nil ? nil : TraceStyle.storableMarkerSize(size)
        var changed = false
        for index in entries.indices where ids.contains(entries[index].id)
            && (entries[index].marker != marker || entries[index].markerSize != size) {
            entries[index].marker = marker
            entries[index].markerSize = size
            changed = true
        }
        return changed
    }

    /// Sets the legend text of every entry in `ids` (`setLegendText(_:for:)` for each),
    /// so a multi-selection edit is one change. Returns whether any entry changed.
    @discardableResult
    public mutating func setLegendText(_ text: String?, on ids: Set<UUID>) -> Bool {
        var changed = false
        for id in ids where setLegendText(text, for: id) { changed = true }
        return changed
    }

    /// Sets the display-only offset; nil or an identity offset removes it.
    @discardableResult
    public mutating func setDisplayOffset(_ offset: DisplayOffset?, on ids: Set<UUID>) -> Bool {
        let offset = offset?.storable
        var changed = false
        for index in entries.indices where ids.contains(entries[index].id) && entries[index].displayOffset != offset {
            entries[index].displayOffset = offset
            changed = true
        }
        return changed
    }

    /// Removes the display offsets of `ids`, or of every entry when nil (Reset Offsets).
    @discardableResult
    public mutating func resetDisplayOffsets(on ids: Set<UUID>? = nil) -> Bool {
        setDisplayOffset(nil, on: ids ?? Set(entries.map(\.id)))
    }
}
