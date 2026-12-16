import Foundation

/// Which project structure illustrates a band rule in the band report's Structure
/// column (docs/design/plot.md, Band report).
///
/// Two questions are kept apart: whether a structure is *linked* to the rule (its
/// groups carry the rule, automatically or by a saved link) and whether its molecule
/// *contains* the rule's atoms (the SMARTS matches). Automatic links attach every
/// ruled assignment to every structure, so a linked molecule can lack the group; the
/// example is the first linked structure, in project order, that contains it.
public enum StructureExample: Sendable, Hashable {
    /// The first linked structure whose molecule contains the group.
    case present(entry: StructureEntry, group: StructureGroup)
    /// A linked structure earlier in the order has not been checked yet.
    case checking
    /// Structures are linked to the rule, but none of their molecules contains it
    /// (or none could be read).
    case absent(linked: [StructureEntry])
    /// No structure is linked to the rule.
    case unlinked

    /// The structures linked to `ruleID` whose group has a SMARTS to look for, in
    /// project order, each with that group.
    public static func candidates(
        for ruleID: String,
        in structures: [StructureEntry],
        assignments: [BandAssignment],
        catalog: BandRuleCatalog
    ) -> [(entry: StructureEntry, group: StructureGroup)] {
        structures.compactMap { entry in
            entry.groups(assignments: assignments, catalog: catalog)
                .first { $0.ruleID == ruleID && $0.smarts != nil }
                .map { (entry, $0) }
        }
    }

    /// Picks the example from the linked candidates.
    ///
    /// - Parameter contains: Whether the SMILES contains the SMARTS: true or false
    ///   once known (false for a SMILES or SMARTS that cannot be read), nil while
    ///   still being checked.
    public static func select(
        from candidates: [(entry: StructureEntry, group: StructureGroup)],
        contains: (_ smiles: String, _ smarts: String) -> Bool?
    ) -> StructureExample {
        guard !candidates.isEmpty else { return .unlinked }
        for (entry, group) in candidates {
            guard let smarts = group.smarts else { continue }
            switch contains(entry.smiles, smarts) {
            case true?: return .present(entry: entry, group: group)
            case false?: continue
            case nil: return .checking
            }
        }
        return .absent(linked: candidates.map(\.entry))
    }
}
