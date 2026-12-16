import Foundation

/// A free-text note per spectrum ("measured after 2 h at 50 °C"), edited in the
/// inspector's Info and matched by the sidebar's search.
extension Project {
    /// Sets the note of the entry with `id`. Surrounding spaces and blank lines are
    /// trimmed; a blank note removes it. Returns whether the note changed.
    @discardableResult
    public mutating func setNote(_ text: String, on id: UUID) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let note: String? = trimmed.isEmpty ? nil : trimmed
        guard let index = entries.firstIndex(where: { $0.id == id }),
              entries[index].note != note else { return false }
        entries[index].note = note
        return true
    }
}
