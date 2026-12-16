import Foundation

/// The names Edit > Undo and the toolbar's Undo button show for project edits that
/// are written from a before-and-after comparison rather than from a named command
/// ("Undo Pick Peaks", "Undo Move Structure"). Each takes the project, or the part
/// of it, before and after the edit.
public enum UndoActionName {
    /// Peak lists after Pick Peaks, the plot's Pick Peak tool or Clear.
    public static func peaks(from old: [PeakList], to new: [PeakList]) -> String {
        // A new pick may replace the list's own id; the spectrum entry is the
        // stable identity. Other spectra can retain peaks when one is cleared.
        let before = Dictionary(old.map { ($0.entryID, $0.peaks) }, uniquingKeysWith: { _, last in last })
        let after = Dictionary(new.map { ($0.entryID, $0.peaks) }, uniquingKeysWith: { _, last in last })
        let cleared = before.contains { id, peaks in !peaks.isEmpty && (after[id]?.isEmpty ?? true) }
        let picked = after.contains { id, peaks in !peaks.isEmpty && before[id] != peaks }
        return cleared && !picked ? "Clear Peaks" : "Pick Peaks"
    }

    /// Fit results after a fit finishes or is removed.
    public static func fits(from old: [FitResult], to new: [FitResult]) -> String {
        new.count < old.count ? "Remove Fit" : "Fit Peaks"
    }

    /// Visibility and flag edits from the sidebar, the legend and the plot.
    public static func display(from old: [SpectrumEntry], to new: [SpectrumEntry]) -> String {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var shown = 0, hidden = 0, flagged = 0, unflagged = 0
        for entry in new {
            guard let previous = before[entry.id] else { continue }
            if previous.isVisible != entry.isVisible {
                if entry.isVisible { shown += 1 } else { hidden += 1 }
            }
            if previous.isFlagged != entry.isFlagged {
                if entry.isFlagged { flagged += 1 } else { unflagged += 1 }
            }
        }
        if shown + hidden > 0, flagged + unflagged == 0 {
            if hidden == 0 { return shown == 1 ? "Show Spectrum" : "Show Spectra" }
            if shown == 0 { return hidden == 1 ? "Hide Spectrum" : "Hide Spectra" }
            return "Change Visibility"
        }
        if flagged + unflagged > 0, shown + hidden == 0 {
            if unflagged == 0 { return "Flag" }
            if flagged == 0 { return "Unflag" }
        }
        return "Change Display"
    }

    /// Structures added, removed, moved on the plot or edited.
    public static func structures(from old: [StructureEntry], to new: [StructureEntry]) -> String {
        if new.count > old.count { return new.count - old.count == 1 ? "Add Structure" : "Add Structures" }
        if new.count < old.count { return old.count - new.count == 1 ? "Remove Structure" : "Remove Structures" }
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changed = new.filter { before[$0.id] != $0 }
        // A thumbnail minimized, restored or resized on the plot.
        let onlyCard = !changed.isEmpty && changed.allSatisfy { entry in
            guard var previous = before[entry.id] else { return false }
            previous.pinnedPosition = entry.pinnedPosition
            previous.card = entry.card
            return previous == entry
        }
        if onlyCard, let first = changed.first, let previous = before[first.id], previous.card != first.card {
            return plotCard(from: previous.cardState, to: first.cardState, title: "Structure")
        }
        let onlyMoved = !changed.isEmpty && changed.allSatisfy { entry in
            guard var previous = before[entry.id] else { return false }
            previous.pinnedPosition = entry.pinnedPosition
            return previous == entry
        }
        if onlyMoved {
            return changed.allSatisfy { $0.pinnedPosition == nil } ? "Place Structure Automatically" : "Move Structure"
        }
        return "Edit Structure"
    }

    /// A card over the plot moved, resized, minimized or restored; `title` names
    /// the card ("Structure", "Legend", "Functional Groups").
    public static func plotCard(from old: PlotCardState, to new: PlotCardState, title: String) -> String {
        if old.isMinimized != new.isMinimized { return new.isMinimized ? "Minimize \(title)" : "Restore \(title)" }
        if new.isAutomatic { return "Reset \(title)" }
        if old.size != new.size { return "Resize \(title)" }
        return "Move \(title)"
    }

    /// Spectra added to the project by an import, a paste or a batch.
    public static func added(from old: [SpectrumEntry], to new: [SpectrumEntry], batch: Bool = false) -> String {
        let count = max(new.count - old.count, 0)
        if batch { return count == 1 ? "Add Batch Spectrum" : "Add Batch Spectra" }
        return count == 1 ? "Import Spectrum" : "Import Spectra"
    }

    public static let saveQuantMethod = "Save Quantification Method"

    // MARK: Labelling and view control

    public static let editLegendText = "Edit Legend Text"
    public static let setPlotTitle = "Set Plot Title"
    public static let editAxisTitles = "Edit Axis Titles"
    public static let changePlotStyle = "Change Plot Style"
    public static let lockAxisRanges = "Lock Axis Ranges"
    public static let unlockAxisRanges = "Unlock Axis Ranges"
    public static let offsetSpectrum = "Offset Spectrum"
    public static let resetOffsets = "Reset Offsets"
    public static let spreadSpectra = "Spread Spectra Evenly"
    public static let makeOffsetsPermanent = "Make Offsets Permanent"
    public static let setMarker = "Set Marker"
    public static let sortSpectra = "Sort Spectra"
    public static let reorderSpectra = "Reorder Spectra"
    public static let reverseOrder = "Reverse Order"
    public static let removeHiddenSpectra = "Remove Hidden Spectra"
    public static let removeAllSpectra = "Remove All Spectra"
    public static let removeLastSpectrum = "Remove Last Spectrum"

    // MARK: Library

    public static let saveIdentification = "Save Identification"
    public static let deleteIdentification = "Delete Identification"
}
