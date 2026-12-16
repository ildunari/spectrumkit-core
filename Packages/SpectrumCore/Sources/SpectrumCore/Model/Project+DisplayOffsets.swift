import Foundation

/// Turning display offsets into processing (View > Make Offsets Permanent and
/// `spectrumkit project offsets --make-permanent`).
extension Project {
    /// Appends a Scale/Shift step to each of `ids` that has a display offset, with
    /// the offset's x shift, y scale and y shift, and removes the offset, so the
    /// spectrum is drawn where it was but its data now carry the change. The offset
    /// is in the plot's units, so callers pass only entries the plot draws in their
    /// own processed units. Returns the entries changed.
    @discardableResult
    public mutating func makeDisplayOffsetsPermanent(on ids: Set<UUID>) -> Set<UUID> {
        var changed: Set<UUID> = []
        for index in entries.indices where ids.contains(entries[index].id) {
            guard let offset = entries[index].displayOffset?.storable else { continue }
            let parameters = ScaleShiftParameters(xShift: offset.dx, yScale: offset.yScale, yShift: offset.dy)
            entries[index].appendStep(ProcessingStep(parameters: .scaleShift(parameters)))
            entries[index].displayOffset = nil
            changed.insert(entries[index].id)
        }
        return changed
    }
}
