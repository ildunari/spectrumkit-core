import Foundation

/// Plot views: a window's in-window tabs (`PlotViewSpec`, docs/data-model.md).
///
/// The view on screen is always the top-level fields: each entry's `isVisible` and
/// `displayOffset`, and ``ViewSettings``' `plotMode`, saved range, `plotShape`,
/// `plotCards`, `plotStyle` and `axisLock`. Everything that reads or edits those
/// (the sidebar's eyes, the Arrange tool, Plot Style, figure export) therefore acts
/// on the active view without knowing views exist. Switching views stores the
/// top-level state in the outgoing view's slot of `ViewSettings.views` and loads
/// the incoming one's; the active slot keeps only its id and name, so nothing is
/// held twice. With one view `views` is nil and the file is what it was before
/// views existed (format 3 unless something else needs 4).
extension Project {
    /// Every view, in tab order; the first is synthesized while the project stores
    /// none. Only ids and names are meaningful here for the active view; use
    /// ``plotView(_:)`` for a view's state.
    public var plotViews: [PlotViewSpec] {
        viewSettings.views ?? [PlotViewSpec(id: PlotViewSpec.firstViewID, name: PlotViewSpec.firstViewName)]
    }

    /// The view on screen.
    public var activePlotViewID: UUID {
        viewSettings.activeViewID ?? plotViews[0].id
    }

    /// View `id` with its full state, the active one read from the top-level fields.
    public func plotView(_ id: UUID) -> PlotViewSpec? {
        guard let spec = plotViews.first(where: { $0.id == id }) else { return nil }
        return id == activePlotViewID ? liveViewState(id: spec.id, name: spec.name) : spec
    }

    /// The view `reference` names: its 1-based place in the tabs, its id, or its
    /// name (exactly, then ignoring case).
    public func plotViewID(matching reference: String) -> UUID? {
        let views = plotViews
        let trimmed = reference.trimmingCharacters(in: .whitespaces)
        if let index = Int(trimmed), views.indices.contains(index - 1) { return views[index - 1].id }
        if let id = UUID(uuidString: trimmed), views.contains(where: { $0.id == id }) { return id }
        if let exact = views.first(where: { $0.name == trimmed }) { return exact.id }
        return views.first { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }?.id
    }

    /// A name no view has yet: "View N" with the smallest N from the view count up.
    public func nextPlotViewName() -> String {
        let names = Set(plotViews.map { $0.name.lowercased() })
        var number = plotViews.count + 1
        while names.contains("view \(number)") { number += 1 }
        return "View \(number)"
    }

    // MARK: Edits

    /// Adds a view showing every spectrum, in Overlay, at all data, with the
    /// default shape, cards, style, no lock and no offsets, after the last tab, and
    /// shows it. Returns its id.
    @discardableResult
    public mutating func addPlotView(named name: String? = nil) -> UUID {
        let spec = PlotViewSpec(name: name.flatMap(PlotViewSpec.storableName) ?? nextPlotViewName())
        insertPlotView(spec, after: plotViews.last?.id)
        return spec.id
    }

    /// Adds a copy of view `id` right after it, named "<name> copy", and shows it.
    /// Returns the copy's id, or nil when there is no such view.
    @discardableResult
    public mutating func duplicatePlotView(_ id: UUID, named name: String? = nil) -> UUID? {
        guard let source = plotView(id) else { return nil }
        let copy = PlotViewSpec(id: UUID(), name: name.flatMap(PlotViewSpec.storableName) ?? "\(source.name) copy")
            .withState(of: source)
        insertPlotView(copy, after: id)
        return copy.id
    }

    /// Shows view `id`. Returns whether it changed the view shown.
    @discardableResult
    public mutating func activatePlotView(_ id: UUID) -> Bool {
        guard var views = viewSettings.views, let active = viewSettings.activeViewID, id != active,
              let from = views.firstIndex(where: { $0.id == active }),
              let to = views.firstIndex(where: { $0.id == id }) else { return false }
        views[from] = liveViewState(id: active, name: views[from].name)
        applyLiveViewState(views[to])
        views[to] = views[to].stateless
        viewSettings.views = views
        viewSettings.activeViewID = id
        return true
    }

    /// The view `steps` tabs after the active one, wrapping around; nil with one view.
    public func plotViewID(steppingBy steps: Int) -> UUID? {
        let views = plotViews
        guard views.count > 1, let index = views.firstIndex(where: { $0.id == activePlotViewID }) else { return nil }
        let count = views.count
        return views[((index + steps) % count + count) % count].id
    }

    /// Removes view `id`. Closing the view on screen shows the one after it (the one
    /// before, for the last tab). The last view cannot be closed; when one is left,
    /// it becomes the project's only view and `views` goes back to nil. Returns
    /// whether a view was removed.
    @discardableResult
    public mutating func removePlotView(_ id: UUID) -> Bool {
        guard let views = viewSettings.views, let index = views.firstIndex(where: { $0.id == id }) else { return false }
        if id == activePlotViewID {
            let neighbour = views[index + 1 < views.count ? index + 1 : index - 1]
            activatePlotView(neighbour.id)
        }
        var remaining = viewSettings.views ?? []
        remaining.removeAll { $0.id == id }
        if remaining.count < 2 {
            // The one left is on screen, so its state is already the top-level fields.
            viewSettings.views = nil
            viewSettings.activeViewID = nil
        } else {
            viewSettings.views = remaining
        }
        return true
    }

    /// Renames view `id`; a blank name is refused. Returns whether it changed.
    @discardableResult
    public mutating func renamePlotView(_ id: UUID, to name: String) -> Bool {
        guard let name = PlotViewSpec.storableName(name) else { return false }
        if viewSettings.views == nil, id == PlotViewSpec.firstViewID {
            // A sole view is not stored, so its name would not be kept.
            return false
        }
        guard var views = viewSettings.views, let index = views.firstIndex(where: { $0.id == id }),
              views[index].name != name else { return false }
        views[index].name = name
        viewSettings.views = views
        return true
    }

    /// Shows `entryIDs` in view `id` (a sidebar drag onto its tab). Returns whether
    /// anything changed.
    @discardableResult
    public mutating func showEntries(_ entryIDs: Set<UUID>, inPlotView id: UUID) -> Bool {
        if id == activePlotViewID {
            var changed = false
            for index in entries.indices where entryIDs.contains(entries[index].id) && !entries[index].isVisible {
                entries[index].isVisible = true
                changed = true
            }
            return changed
        }
        guard var views = viewSettings.views, let index = views.firstIndex(where: { $0.id == id }) else { return false }
        let before = views[index].hiddenEntryIDs
        views[index].hiddenEntryIDs.removeAll(where: entryIDs.contains)
        guard views[index].hiddenEntryIDs != before else { return false }
        viewSettings.views = views
        return true
    }

    /// This project with view `id` on screen, for a figure of that view.
    public func showingPlotView(_ id: UUID) -> Project {
        var copy = self
        copy.activatePlotView(id)
        return copy
    }

    // MARK: Storage

    /// The project as `project.json` stores it: the first view's state at the top
    /// level, the other views' in `views`, and `activeViewID` naming the view on
    /// screen. Hidden ids and offsets of entries no longer in the project are dropped.
    var storedViewForm: Project {
        guard let views = viewSettings.views, let first = views.first else { return self }
        var stored = self
        stored.activatePlotView(first.id)
        stored.viewSettings.activeViewID = viewSettings.activeViewID
        let ids = Set(entries.map(\.id))
        stored.viewSettings.views = stored.viewSettings.views?.map { $0.keeping(entryIDs: ids) }
        return stored
    }

    /// After reading: drops a view list that cannot stand (fewer than two distinct
    /// views), keeps the first view's slot empty (the top level is its state), and
    /// loads the active view onto the top level.
    mutating func normalizePlotViewsAfterReading() {
        guard let read = viewSettings.views else {
            viewSettings.activeViewID = nil
            return
        }
        var seen: Set<UUID> = []
        var views = read.filter { seen.insert($0.id).inserted }
        guard views.count > 1 else {
            viewSettings.views = nil
            viewSettings.activeViewID = nil
            return
        }
        views[0] = views[0].stateless
        let active = viewSettings.activeViewID.flatMap { id in views.contains { $0.id == id } ? id : nil } ?? views[0].id
        viewSettings.views = views
        viewSettings.activeViewID = views[0].id
        activatePlotView(active)
    }

    /// Adds `spec` after view `after` (at the end when nil) and shows it, storing
    /// the first view when this makes the project's second.
    private mutating func insertPlotView(_ spec: PlotViewSpec, after: UUID?) {
        if viewSettings.views == nil {
            let first = PlotViewSpec(id: PlotViewSpec.firstViewID, name: PlotViewSpec.firstViewName)
            viewSettings.views = [first]
            viewSettings.activeViewID = first.id
        }
        var views = viewSettings.views ?? []
        let index = after.flatMap { id in views.firstIndex { $0.id == id } }.map { $0 + 1 } ?? views.count
        views.insert(spec, at: index)
        viewSettings.views = views
        activatePlotView(spec.id)
    }

    /// The top-level fields as view `id`'s state.
    func liveViewState(id: UUID, name: String) -> PlotViewSpec {
        PlotViewSpec(id: id, name: name).withState(
            hidden: entries.filter { !$0.isVisible }.map(\.id),
            offsets: entries.reduce(into: [:]) { offsets, entry in
                if let offset = entry.displayOffset { offsets[entry.id.uuidString] = offset }
            },
            settings: viewSettings
        )
    }

    /// Puts `spec`'s state in the top-level fields.
    mutating func applyLiveViewState(_ spec: PlotViewSpec) {
        let hidden = Set(spec.hiddenEntryIDs)
        let offsets = spec.displayOffsets ?? [:]
        for index in entries.indices {
            let id = entries[index].id
            entries[index].isVisible = !hidden.contains(id)
            entries[index].displayOffset = offsets[id.uuidString]
        }
        viewSettings.plotMode = spec.plotMode ?? .overlay
        viewSettings.waterfall = spec.waterfall
        viewSettings.visibleXRange = spec.visibleXRange
        viewSettings.visibleYRange = spec.visibleYRange
        viewSettings.visibleRangeXUnit = spec.visibleRangeXUnit
        viewSettings.visibleRangeYUnit = spec.visibleRangeYUnit
        viewSettings.visibleRangeArrangement = spec.visibleRangeArrangement
        viewSettings.plotShape = spec.plotShape
        viewSettings.plotCards = spec.plotCards
        viewSettings.plotStyle = spec.plotStyle
        viewSettings.axisLock = spec.axisLock
    }
}

extension PlotViewSpec {
    /// This view's id and name with `source`'s state.
    func withState(of source: PlotViewSpec) -> PlotViewSpec {
        var view = PlotViewSpec(id: id, name: name)
        view.hiddenEntryIDs = source.hiddenEntryIDs
        view.plotMode = source.plotMode
        view.waterfall = source.waterfall
        view.visibleXRange = source.visibleXRange
        view.visibleYRange = source.visibleYRange
        view.visibleRangeXUnit = source.visibleRangeXUnit
        view.visibleRangeYUnit = source.visibleRangeYUnit
        view.visibleRangeArrangement = source.visibleRangeArrangement
        view.plotShape = source.plotShape
        view.plotCards = source.plotCards
        view.plotStyle = source.plotStyle
        view.axisLock = source.axisLock
        view.displayOffsets = source.displayOffsets
        return view
    }

    /// This view's id and name with the top-level state: `hidden` entries,
    /// `offsets` by entry id, and the rest from `settings`.
    func withState(hidden: [UUID], offsets: [String: DisplayOffset], settings: ViewSettings) -> PlotViewSpec {
        var view = PlotViewSpec(id: id, name: name)
        view.hiddenEntryIDs = hidden
        let kept = offsets.compactMapValues(\.storable)
        view.displayOffsets = kept.isEmpty ? nil : kept
        view.plotMode = settings.plotMode == .overlay ? nil : settings.plotMode
        view.waterfall = settings.waterfall
        view.visibleXRange = settings.visibleXRange
        view.visibleYRange = settings.visibleYRange
        view.visibleRangeXUnit = settings.visibleRangeXUnit
        view.visibleRangeYUnit = settings.visibleRangeYUnit
        view.visibleRangeArrangement = settings.visibleRangeArrangement
        view.plotShape = settings.plotShape
        view.plotCards = settings.plotCards?.isEmpty == true ? nil : settings.plotCards
        view.plotStyle = settings.plotStyle
        view.axisLock = settings.axisLock
        return view
    }

    /// The view without hidden ids or offsets of entries outside `entryIDs`.
    func keeping(entryIDs: Set<UUID>) -> PlotViewSpec {
        var view = self
        view.hiddenEntryIDs = hiddenEntryIDs.filter(entryIDs.contains)
        let offsets = (displayOffsets ?? [:]).filter { UUID(uuidString: $0.key).map(entryIDs.contains) ?? false }
        view.displayOffsets = offsets.isEmpty ? nil : offsets
        return view
    }
}
