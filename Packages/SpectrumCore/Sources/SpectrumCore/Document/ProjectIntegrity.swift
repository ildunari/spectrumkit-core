import Foundation

/// Checks that a decoded project's identifiers are unique and that everything that
/// points at another record finds it. `ProjectArchive.decodeProject` runs this so
/// the app and the command line both get a readable error for a damaged project
/// instead of each consumer tripping over it differently (a duplicate id would trap
/// a `Dictionary(uniqueKeysWithValues:)`, a dangling one would vanish silently).
///
/// Two kinds of reference are deliberately not checked, because a normal project
/// can hold them: a missing Combine (arithmetic) operand is reported per step when
/// the history is replayed, and a structure group linked to an assignment that is
/// gone shows as an empty group. The second happens after relinking a group to a
/// rule-generated band that the next analysis run replaces
/// (`BandAssignment.merging`). Nothing deletes an entry yet; when something does,
/// it must remove or repoint the records checked here, or the saved project will
/// not open again.
enum ProjectIntegrity {
    static func check(_ project: Project) throws(ProjectArchiveError) {
        var sourceIDs: Set<UUID> = []
        for source in project.sourceFiles where !sourceIDs.insert(source.id).inserted {
            throw .duplicateSourceFileID(source.id)
        }
        var entryIDs: Set<UUID> = []
        for entry in project.entries where !entryIDs.insert(entry.id).inserted {
            throw .duplicateEntryID(entry.id)
        }

        for entry in project.entries {
            if let sourceID = entry.sourceFileID, !sourceIDs.contains(sourceID) {
                throw .missingSourceFile(entryID: entry.id, sourceFileID: sourceID)
            }
        }
        for list in project.peakLists where !entryIDs.contains(list.entryID) {
            throw .missingEntry(list.entryID, referencedBy: .peakList(list.id))
        }
        for fit in project.fitResults where !entryIDs.contains(fit.entryID) {
            throw .missingEntry(fit.entryID, referencedBy: .fitResult(fit.id))
        }
        var draftEntryIDs: Set<UUID> = []
        for draft in project.fitDrafts {
            guard entryIDs.contains(draft.entryID) else {
                throw .missingEntry(draft.entryID, referencedBy: .fitDraft(draft.entryID))
            }
            guard draftEntryIDs.insert(draft.entryID).inserted else {
                throw .duplicateFitDraftEntryID(draft.entryID)
            }
        }
        // An assignment names its spectrum by entry id. Files saved before the app
        // and the command line agreed may name it by the entry's spectrum id instead,
        // which `normalizeAssignmentEntryIDs` rewrites after this check; either is a
        // valid reference as long as it picks out one entry. A key two entries share
        // (a damaged or hand-edited file) would be ambiguous, so it is refused when used.
        var owners: [UUID: Set<UUID>] = [:]
        for entry in project.entries {
            for key in [entry.id, entry.spectrum.id] { owners[key, default: []].insert(entry.id) }
        }
        for assignment in project.assignments {
            guard let entryID = assignment.entryID else { continue }
            guard let candidates = owners[entryID] else {
                throw .missingEntry(entryID, referencedBy: .assignment(assignment.id))
            }
            if candidates.count > 1 { throw .duplicateEntryID(entryID) }
        }
        for record in project.identifications ?? [] where !entryIDs.contains(record.entryID) {
            throw .missingEntry(record.entryID, referencedBy: .identification(record.id))
        }
    }
}

extension Project {
    /// Gives a fresh spectrum id to each entry whose stored spectrum shares its id
    /// with an earlier entry's spectrum or with another entry's id. Only a damaged or
    /// hand-edited file can hold such a pair; the app keys selection, plot and fit
    /// state by spectrum id, so two entries under one id would act as one spectrum.
    /// The first entry keeps the id, matching `entryID(forSpectrumID:)`. Assignments
    /// under a shared key were refused by `ProjectIntegrity.check` before this runs,
    /// so none of them changes owner. Returns whether anything changed.
    @discardableResult
    mutating func repairSharedSpectrumIDs() -> Bool {
        let entryIDs = Set(entries.map(\.id))
        var seen: Set<UUID> = []
        var changed = false
        for index in entries.indices {
            let id = entries[index].spectrum.id
            let clashesWithEntry = id != entries[index].id && entryIDs.contains(id)
            guard seen.contains(id) || clashesWithEntry else {
                // Only ids that stay are recorded: an earlier spectrum re-IDed for
                // clashing with a later entry's id must not make that entry's own
                // spectrum id (equal to its entry id) look like a duplicate.
                seen.insert(id)
                continue
            }
            var fresh = UUID()
            while entryIDs.contains(fresh) || seen.contains(fresh) { fresh = UUID() }
            entries[index].replaceSpectrumID(with: fresh)
            seen.insert(fresh)
            changed = true
        }
        return changed
    }
}

extension ProjectArchiveError {
    /// The record that points at a spectrum the project does not have.
    public enum EntryReference: Hashable, Sendable {
        case peakList(UUID)
        case fitResult(UUID)
        case fitDraft(UUID)
        case assignment(UUID)
        case identification(UUID)

        var phrase: String {
            switch self {
            case let .peakList(id): "Peak list \(id.uuidString) belongs to"
            case let .fitResult(id): "Fit \(id.uuidString) belongs to"
            case let .fitDraft(id): "Fit draft \(id.uuidString) belongs to"
            case let .assignment(id): "Band assignment \(id.uuidString) belongs to"
            case let .identification(id): "Identification \(id.uuidString) belongs to"
            }
        }
    }
}
