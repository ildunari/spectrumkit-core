import Foundation

/// What a spectra list can be sorted by.
public enum EntrySortKey: String, Sendable, Hashable, CaseIterable {
    /// The spectrum's name.
    case name
    /// What the legend shows: legend text, else the name.
    case legendText
    /// When its file was imported. Combined spectra have no import date and sort last.
    case date

    public var title: String {
        switch self {
        case .name: "Name"
        case .legendText: "Legend Text"
        case .date: "Date Imported"
        }
    }
}

/// What a bulk remove did: the entries it removed, and those it kept because other
/// entries read them (``Project/dependents(ofRemoving:)``), with those readers, so
/// the app can say why.
public struct EntryRemovalOutcome: Sendable, Hashable {
    /// Removed entries, in their former project order.
    public var removedIDs: [UUID]
    /// Entries asked to go that stayed because a remaining entry reads them.
    public var blockedIDs: [UUID]
    /// The remaining entries that read a blocked one, in project order.
    public var dependentIDs: [UUID]

    public init(removedIDs: [UUID] = [], blockedIDs: [UUID] = [], dependentIDs: [UUID] = []) {
        self.removedIDs = removedIDs
        self.blockedIDs = blockedIDs
        self.dependentIDs = dependentIDs
    }

    /// Whether anything was removed, so the edit is worth an Undo step.
    public var changed: Bool { !removedIDs.isEmpty }
    public var isBlocked: Bool { !blockedIDs.isEmpty }
}

/// The order of spectra in the project, which is their order in the sidebar, the
/// legend and the plot's series styles, and bulk removes from the Spectra menu.
/// Moving and sorting never change data; removing keeps any entry another entry
/// reads, as the sidebar's Delete does.
extension Project {
    // MARK: Order

    /// Moves the entries with `ids`, keeping their order, to sit just before the
    /// entry `target`, or at the end when `target` is nil. A target that is itself
    /// moving stands for the first entry after it that is not. Folders are left
    /// alone. Returns whether the order changed; false for an unknown target.
    @discardableResult
    public mutating func moveEntries(_ ids: Set<UUID>, before target: UUID?) -> Bool {
        let moving = entries.filter { ids.contains($0.id) }
        guard !moving.isEmpty else { return false }
        var anchor = target
        if let target, ids.contains(target) {
            guard let start = entries.firstIndex(where: { $0.id == target }) else { return false }
            anchor = entries[start...].first { !ids.contains($0.id) }?.id
        }
        var rest = entries.filter { !ids.contains($0.id) }
        let insertAt: Int
        if let anchor {
            guard let index = rest.firstIndex(where: { $0.id == anchor }) else { return false }
            insertAt = index
        } else {
            insertAt = rest.count
        }
        rest.insert(contentsOf: moving, at: insertAt)
        return reorder(to: rest)
    }

    /// Sorts every entry by `key`, keeping entries that compare equal in their
    /// current order. Names compare as Finder and the sidebar do
    /// (`localizedStandardCompare`): case-insensitively, with
    /// numbers by value ("S2" before "S10"). Entries without a date go last either
    /// way. Returns whether the order changed.
    @discardableResult
    public mutating func sortEntries(by key: EntrySortKey, ascending: Bool = true) -> Bool {
        let dates = Dictionary(sourceFiles.map { ($0.id, $0.importDate) }, uniquingKeysWith: { first, _ in first })
        let sorted = entries.enumerated().sorted { a, b in
            let order = Self.compare(a.element, b.element, by: key, dates: dates, ascending: ascending)
            return order == .orderedSame ? a.offset < b.offset : order == .orderedAscending
        }.map(\.element)
        return reorder(to: sorted)
    }

    /// Reverses the order of the entries in the folder `folderID` (nil for the top
    /// level), leaving every other entry in place. Returns whether anything moved.
    @discardableResult
    public mutating func reverseEntries(inFolder folderID: UUID?) -> Bool {
        reverseEntries { $0.folderID == folderID }
    }

    /// Reverses the order of every entry. Returns whether anything moved.
    @discardableResult
    public mutating func reverseEntries() -> Bool {
        reverseEntries { _ in true }
    }

    private mutating func reverseEntries(where include: (SpectrumEntry) -> Bool) -> Bool {
        let slots = entries.indices.filter { include(entries[$0]) }
        var reordered = entries
        for (slot, source) in zip(slots, slots.reversed()) { reordered[slot] = entries[source] }
        return reorder(to: reordered)
    }

    private mutating func reorder(to reordered: [SpectrumEntry]) -> Bool {
        guard reordered.map(\.id) != entries.map(\.id) else { return false }
        entries = reordered
        return true
    }

    /// `a` against `b` for an ascending (or, with `ascending` false, descending)
    /// sort; missing dates sort last in both.
    private static func compare(
        _ a: SpectrumEntry, _ b: SpectrumEntry, by key: EntrySortKey, dates: [UUID: Date], ascending: Bool
    ) -> ComparisonResult {
        let order: ComparisonResult
        switch key {
        case .name:
            order = a.name.localizedStandardCompare(b.name)
        case .legendText:
            order = a.legendTitle.localizedStandardCompare(b.legendTitle)
        case .date:
            switch (a.sourceFileID.flatMap { dates[$0] }, b.sourceFileID.flatMap { dates[$0] }) {
            case let (x?, y?): order = x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
            case (nil, nil): return .orderedSame
            case (nil, _?): return .orderedDescending
            case (_?, nil): return .orderedAscending
            }
        }
        guard !ascending else { return order }
        switch order {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }

    // MARK: Bulk remove

    /// Removes every hidden entry another remaining entry does not read.
    @discardableResult
    public mutating func removeHiddenEntries() -> EntryRemovalOutcome {
        removeEntriesKeepingReadOnes(Set(entries.filter { !$0.isVisible }.map(\.id)))
    }

    /// Removes every entry. Nothing is left to read them, so none is kept.
    @discardableResult
    public mutating func removeAllEntries() -> EntryRemovalOutcome {
        removeEntriesKeepingReadOnes(Set(entries.map(\.id)))
    }

    /// Removes the last entry in project order, unless another entry reads it.
    @discardableResult
    public mutating func removeLastEntry() -> EntryRemovalOutcome {
        guard let last = entries.last else { return EntryRemovalOutcome() }
        return removeEntriesKeepingReadOnes([last.id])
    }

    /// Removes the entries in `ids` except those an entry that stays reads, directly
    /// or through another kept entry, and reports both (``removeEntries(_:)``
    /// removes their results and unused source files).
    @discardableResult
    public mutating func removeEntriesKeepingReadOnes(_ ids: Set<UUID>) -> EntryRemovalOutcome {
        var removable = ids.intersection(entries.map(\.id))
        // Each pass keeps at least one more entry, so this ends.
        while true {
            let readers = dependents(ofRemoving: removable)
            let needed = Set(readers.flatMap(\.readEntryIDs)).intersection(removable)
            guard !needed.isEmpty else { break }
            removable.subtract(needed)
        }
        let blocked = ids.intersection(entries.map(\.id)).subtracting(removable)
        let outcome = EntryRemovalOutcome(
            removedIDs: entries.map(\.id).filter(removable.contains),
            blockedIDs: entries.map(\.id).filter(blocked.contains),
            dependentIDs: blocked.isEmpty ? [] : dependents(ofRemoving: blocked).map(\.id).filter { !removable.contains($0) }
        )
        removeEntries(removable)
        return outcome
    }
}

extension SpectrumEntry {
    /// Entries this one reads: the operands of the Combine that made it and of any
    /// step in its history (the same links ``Project/dependents(ofRemoving:)`` checks).
    var readEntryIDs: [UUID] {
        var ids: [UUID] = []
        if case let .combined(parameters) = origin { ids += parameters.operandEntryIDs }
        for step in history { ids += step.parameters.operandEntryIDs }
        return ids
    }
}
