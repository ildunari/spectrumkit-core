import Foundation

/// What the plot's legend and exported figures call each spectrum. Without legend
/// text of its own a spectrum is called by its name, so renaming it renames its
/// legend line too.
extension Project {
    /// Sets the legend text of the entry with `id`. Surrounding spaces are trimmed;
    /// blank text, or text equal to the entry's name, removes it so the legend
    /// follows the name again. Returns whether it changed.
    @discardableResult
    public mutating func setLegendText(_ text: String?, for id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        var legend = Self.storableLegendText(text)
        if legend == entries[index].name { legend = nil }
        guard entries[index].legendText != legend else { return false }
        entries[index].legendText = legend
        return true
    }

    /// The legend line of the entry with `id`: its legend text, else its name; nil
    /// when there is no such entry.
    public func legendTitle(for id: UUID) -> String? {
        entry(id: id)?.legendTitle
    }

    /// `text` trimmed, or nil when nothing is left.
    static func storableLegendText(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

extension SpectrumEntry {
    /// The text the legend shows: ``legendText`` when set, else the name.
    public var legendTitle: String { legendText ?? name }
}
