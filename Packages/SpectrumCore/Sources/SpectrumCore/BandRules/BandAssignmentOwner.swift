import Foundation

// `BandAssignment.entryID` names its spectrum by the entry's own `id`, like peak
// lists and fits. The app's band views key everything by the plotted spectrum's
// `spectrum.id` instead, so `BandDocumentBridge` translates both ways with the
// helpers below. Projects saved before the two agreed hold some assignments under
// the spectrum id; `ProjectArchive.decodeProject` rewrites those to the entry id
// (`normalizeAssignmentEntryIDs`), so nothing after opening sees the old key.

extension SpectrumEntry {
    /// Whether `assignment` belongs to this entry.
    public func owns(_ assignment: BandAssignment) -> Bool {
        assignment.entryID == id
    }
}

extension Project {
    /// Entry names by entry id, for `BandReportExport.table(_:spectrumNames:format:)`.
    public var assignmentSpectrumNames: [UUID: String] {
        var names: [UUID: String] = [:]
        for entry in entries where names[entry.id] == nil { names[entry.id] = entry.name }
        return names
    }

    /// The entry whose plotted spectrum has `spectrumID`; the first one if a damaged
    /// file gives two entries the same spectrum id.
    public func entryID(forSpectrumID spectrumID: UUID) -> UUID? {
        entries.first { $0.spectrum.id == spectrumID }?.id
    }

    /// `assignments` with each entry id replaced by that entry's spectrum id, the key
    /// the app's band views use. Labels on the plot as a whole stay nil.
    public var assignmentsBySpectrumID: [BandAssignment] {
        let spectrumIDs = Dictionary(entries.map { ($0.id, $0.spectrum.id) }, uniquingKeysWith: { first, _ in first })
        return assignments.map { assignment in
            var copy = assignment
            if let entryID = assignment.entryID, let spectrumID = spectrumIDs[entryID] { copy.entryID = spectrumID }
            return copy
        }
    }

    /// Rewrites assignments saved under an entry's spectrum id (the app's key before
    /// the app and the command line agreed on the entry id) to the entry id. An id
    /// that is already an entry's id is left alone. Returns whether anything changed.
    @discardableResult
    public mutating func normalizeAssignmentEntryIDs() -> Bool {
        let entryIDs = Set(entries.map(\.id))
        var bySpectrum: [UUID: UUID] = [:]
        for entry in entries where bySpectrum[entry.spectrum.id] == nil { bySpectrum[entry.spectrum.id] = entry.id }
        var changed = false
        for index in assignments.indices {
            guard let key = assignments[index].entryID, !entryIDs.contains(key), let owner = bySpectrum[key] else { continue }
            assignments[index].entryID = owner
            changed = true
        }
        return changed
    }
}
