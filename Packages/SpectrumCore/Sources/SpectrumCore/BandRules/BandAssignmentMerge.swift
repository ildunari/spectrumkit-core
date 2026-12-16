import Foundation

extension BandAssignment {
    /// Replaces the rule-generated assignments for one spectrum with a fresh run,
    /// keeping everything the user touched (docs/data-model.md: user edits win).
    ///
    /// Kept from `existing`: assignments for other spectra, labels the user added by
    /// hand (no rule id) and any assignment marked user-edited. Dropped: the old
    /// unedited rule results for `entryID`. Added: each regenerated assignment, unless
    /// the user has already edited one from the same rule on this spectrum.
    public static func merging(
        regenerated: [BandAssignment],
        into existing: [BandAssignment],
        entryID: UUID?
    ) -> [BandAssignment] {
        merging(regenerated: regenerated, into: existing, entryIDs: [entryID])
    }

    /// As above, treating an assignment carrying any of `entryIDs` as this
    /// spectrum's.
    public static func merging(
        regenerated: [BandAssignment],
        into existing: [BandAssignment],
        entryIDs: Set<UUID?>
    ) -> [BandAssignment] {
        let kept = existing.filter { old in
            !entryIDs.contains(old.entryID) || old.ruleID == nil || old.isUserEdited
        }
        let editedRules = Set(kept.filter { entryIDs.contains($0.entryID) && $0.isUserEdited }.compactMap(\.ruleID))
        let added = regenerated.filter { new in
            guard let rule = new.ruleID else { return true }
            return !editedRules.contains(rule)
        }
        return kept + added
    }
}
