import Foundation

/// Rename, duplicate and delete for the sidebar's Edit commands. Each keeps the
/// project internally consistent, so `ProjectIntegrity.check` still passes.
extension Project {
    /// Entries outside `ids` that read one of `ids`: as an operand of the Combine
    /// that made them (their origin), or in a step (enabled or not), a Combine
    /// step's operand or a cross-correlation alignment's reference, in project
    /// order. Removing `ids` would leave those records pointing at nothing, so the
    /// app refuses such a delete and names them.
    public func dependents(ofRemoving ids: Set<UUID>) -> [SpectrumEntry] {
        entries.filter { entry in
            guard !ids.contains(entry.id) else { return false }
            if case let .combined(parameters) = entry.origin,
               parameters.operandEntryIDs.contains(where: ids.contains) { return true }
            return entry.history.contains { step in
                step.parameters.operandEntryIDs.contains(where: ids.contains)
            }
        }
    }

    /// Removes the entries with `ids` and everything that belongs only to them:
    /// their peak lists, fit results and band labels, and any source file (with its
    /// original bytes) no remaining entry was imported from. Returns the number of
    /// entries removed. Callers check ``dependents(ofRemoving:)`` first.
    @discardableResult
    public mutating func removeEntries(_ ids: Set<UUID>) -> Int {
        let before = entries.count
        entries.removeAll { ids.contains($0.id) }
        guard entries.count != before else { return 0 }
        peakLists.removeAll { ids.contains($0.entryID) }
        fitResults.removeAll { ids.contains($0.entryID) }
        fitDrafts.removeAll { ids.contains($0.entryID) }
        assignments.removeAll { $0.entryID.map(ids.contains) ?? false }
        if let existing = identifications {
            let kept = existing.filter { !ids.contains($0.entryID) }
            identifications = kept.isEmpty ? nil : kept
        }
        let usedFiles = Set(entries.compactMap(\.sourceFileID))
        let unused = Set(sourceFiles.map(\.id)).subtracting(usedFiles)
        sourceFiles.removeAll { unused.contains($0.id) }
        for id in unused { originals[id] = nil }
        if !viewSettings.selectedEntryIDs.isEmpty {
            viewSettings.selectedEntryIDs.removeAll { ids.contains($0) }
        }
        return before - entries.count
    }

    /// Adds a copy of the entry with `id` right after it: the same data, processing
    /// history, folder, color, tags, color label, note, marker and display offset
    /// (not its legend text, so the legend shows the copy's name), named "<name> copy" (then
    /// "copy 2", ...), with new entry and spectrum ids. Peak lists, fits, fit drafts and band
    /// labels are not copied, since they belong to the original's results. Returns the copy, or nil when there is
    /// no such entry.
    @discardableResult
    public mutating func duplicateEntry(_ id: UUID) -> SpectrumEntry? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let original = entries[index]
        let newID = UUID()
        var copy = SpectrumEntry(
            id: newID,
            spectrum: original.spectrum.withID(newID),
            origin: original.origin,
            folderID: original.folderID,
            isFlagged: original.isFlagged,
            color: original.color,
            isVisible: original.isVisible,
            history: original.history,
            tags: original.tags,
            lineDash: original.lineDash,
            lineWidth: original.lineWidth
        )
        copy.rename(to: copyName(for: original.name))
        copy.tags = original.tags
        copy.colorLabel = original.colorLabel
        copy.note = original.note
        // Drawn the same way; the legend follows the copy's own name.
        copy.displayOffset = original.displayOffset
        copy.marker = original.marker
        copy.markerSize = original.markerSize
        entries.insert(copy, at: index + 1)
        return copy
    }

    /// "Film copy", or "Film copy 2" and up when that name is taken.
    func copyName(for name: String) -> String {
        let names = Set(entries.map(\.name))
        let base = "\(name) copy"
        guard names.contains(base) else { return base }
        var number = 2
        while names.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    /// Renames the entry with `id`. Blank names are ignored, and surrounding spaces
    /// are trimmed. Returns whether the name changed.
    @discardableResult
    public mutating func renameEntry(_ id: UUID, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = entries.firstIndex(where: { $0.id == id }),
              entries[index].name != trimmed else { return false }
        entries[index].rename(to: trimmed)
        return true
    }
}
