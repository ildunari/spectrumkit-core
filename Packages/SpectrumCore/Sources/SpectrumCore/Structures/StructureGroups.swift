import Foundation

/// One functional group highlighted on a structure, with the band assignments it
/// stands for (docs/design/plot.md#structures).
///
/// The SMARTS comes from the band rule behind the linked assignments, so the atoms
/// that light up are exactly the ones the rule names.
public struct StructureGroup: Sendable, Hashable, Identifiable {
    public var groupName: String
    /// SMARTS from the linked rule; nil when no linked assignment names a rule in
    /// the catalog (a hand-made label), so nothing can be highlighted.
    public var smarts: String?
    public var ruleID: String?
    /// The linked assignments, strongest first.
    public var assignmentIDs: [UUID]
    /// Marker set of the strongest linked assignment, which colors the highlight.
    public var markerSetID: UUID?
    /// Highest confidence among the linked assignments, 0 to 1.
    public var confidence: Double?

    public var id: String { groupName }

    public init(
        groupName: String,
        smarts: String?,
        ruleID: String?,
        assignmentIDs: [UUID],
        markerSetID: UUID?,
        confidence: Double?
    ) {
        self.groupName = groupName
        self.smarts = smarts
        self.ruleID = ruleID
        self.assignmentIDs = assignmentIDs
        self.markerSetID = markerSetID
        self.confidence = confidence
    }
}

extension StructureEntry {
    /// The groups to highlight on this structure.
    ///
    /// Saved `groupLinks` decide which assignments belong to which group once
    /// edited (`usesExplicitGroupLinks == true`), including an explicitly empty
    /// list after the user unlinks every group. While automatic
    /// (`!usesExplicitGroupLinks && groupLinks.isEmpty`), every assignment made
    /// by a catalog rule is linked to its rule's group, so a freshly pasted
    /// structure lights up whatever the band rules found. Groups whose linked
    /// assignments have all gone keep their place with no assignments. Sorted by
    /// confidence, highest first, then by name.
    public func groups(assignments: [BandAssignment], catalog: BandRuleCatalog) -> [StructureGroup] {
        let byID = Dictionary(assignments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let groups: [StructureGroup]
        if !usesExplicitGroupLinks && groupLinks.isEmpty {
            let ruled = assignments.filter { $0.ruleID.flatMap(catalog.rule(id:)) != nil }
            let byGroup = Dictionary(grouping: ruled, by: \.groupName)
            groups = byGroup.map { name, linked in Self.group(named: name, linked: linked, catalog: catalog) }
        } else {
            groups = groupLinks.map { link in
                let linked = link.assignmentIDs.compactMap { byID[$0] }
                var group = Self.group(named: link.groupName, linked: linked, catalog: catalog)
                // With nothing linked any more, the group name can still find its rule.
                if group.smarts == nil, let rule = catalog.rules.first(where: { $0.group == link.groupName }) {
                    group.smarts = rule.smarts
                    group.ruleID = rule.id
                }
                return group
            }
        }
        return groups.sorted {
            let left = $0.confidence ?? -1, right = $1.confidence ?? -1
            return left != right ? left > right : $0.groupName < $1.groupName
        }
    }

    private static func group(named name: String, linked: [BandAssignment], catalog: BandRuleCatalog) -> StructureGroup {
        let ordered = linked.sorted { ($0.confidence ?? -1) > ($1.confidence ?? -1) }
        let rule = ordered.lazy.compactMap { $0.ruleID.flatMap(catalog.rule(id:)) }.first
        return StructureGroup(
            groupName: name,
            smarts: rule?.smarts,
            ruleID: rule?.id,
            assignmentIDs: ordered.map(\.id),
            markerSetID: ordered.first?.markerSetID,
            confidence: ordered.compactMap(\.confidence).max()
        )
    }

    /// Links `groupName` to a different band (docs/design/plot.md: users can relink a
    /// highlighted group). The automatic links are written out first, so relinking
    /// one group leaves the others as they were shown.
    public mutating func relink(groupName: String, to assignmentID: UUID, assignments: [BandAssignment], catalog: BandRuleCatalog) {
        if !usesExplicitGroupLinks && groupLinks.isEmpty {
            groupLinks = groups(assignments: assignments, catalog: catalog)
                .map { GroupLink(groupName: $0.groupName, assignmentIDs: $0.assignmentIDs) }
        }
        usesExplicitGroupLinks = true
        if let index = groupLinks.firstIndex(where: { $0.groupName == groupName }) {
            groupLinks[index].assignmentIDs = [assignmentID]
        } else {
            groupLinks.append(GroupLink(groupName: groupName, assignmentIDs: [assignmentID]))
        }
    }

    /// Stops highlighting `groupName` on this structure.
    public mutating func unlink(groupName: String, assignments: [BandAssignment], catalog: BandRuleCatalog) {
        if !usesExplicitGroupLinks && groupLinks.isEmpty {
            groupLinks = groups(assignments: assignments, catalog: catalog)
                .map { GroupLink(groupName: $0.groupName, assignmentIDs: $0.assignmentIDs) }
        }
        usesExplicitGroupLinks = true
        groupLinks.removeAll { $0.groupName == groupName }
    }
}

extension StructureDrawing {
    /// Indices of the request highlights whose SMARTS found nothing in the molecule,
    /// so the card can say "not in this structure" next to those groups.
    public var unmatchedHighlightIndices: [Int] {
        matches.indices.filter { matches[$0].isEmpty }
    }
}
