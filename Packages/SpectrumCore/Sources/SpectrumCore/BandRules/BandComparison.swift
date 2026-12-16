import Foundation

// Before/after comparison of two band reports, such as "PLGA–DOX loaded vs PLGA
// blank" (docs/design/plot.md, Band report). Each group found in the "after"
// spectrum is sorted into one of the default marker sets: it appears, it is
// unchanged, or its peak is shared with a rival group so the reading is ambiguous.

/// How a group in the "after" spectrum relates to the "before" spectrum.
public enum BandChange: String, Sendable, Hashable, Codable, CaseIterable {
    /// Found in the after spectrum but not in the before spectrum.
    case appears
    /// Found in both, with the primary peak within the shift tolerance.
    case unchanged
    /// Found in both, but the primary peak moved by more than the shift tolerance.
    case shifted
    /// A conflicting rule explains the same peak better, so this reading is ambiguous.
    case overlaps
    /// No comparison spectrum: the group is simply found.
    case found

    /// The default marker set the change is drawn with (``MarkerSet/defaults``).
    /// A shift is drawn as "appears": the band moved, which is the change to look at.
    public var markerSetID: UUID? {
        switch self {
        case .appears, .shifted: MarkerSet.defaults[0].id
        case .unchanged: MarkerSet.defaults[1].id
        case .overlaps: MarkerSet.defaults[2].id
        case .found: nil
        }
    }

    /// Short name for the report and the CSV.
    public var title: String {
        switch self {
        case .appears: "Appears"
        case .unchanged: "Unchanged"
        case .shifted: "Shifted"
        case .overlaps: "Overlaps"
        case .found: "Found"
        }
    }
}

/// The result of comparing an after report with an optional before report.
public struct BandComparison: Sendable, Hashable {
    /// Change per rule id, for every match in the after report.
    public var changes: [String: BandChange]
    /// Primary-peak shift in cm⁻¹ (after minus before) for groups found in both.
    public var shifts: [String: Double]
    /// Groups found in the before spectrum (at or above the threshold) that the after
    /// spectrum no longer shows at all.
    public var disappeared: [BandRuleMatch]

    /// A peak that moves more than this many cm⁻¹ counts as shifted. Matches the
    /// scorer's default position tolerance, so a shift this large would change
    /// which range the band falls in.
    public static let defaultShiftTolerance = 8.0

    /// Compares `after` with `before`. With no `before`, every group is ``BandChange/found``
    /// or ``BandChange/overlaps``.
    ///
    /// - Parameter threshold: Only before-groups at or above this confidence count as
    ///   present, so a weak 20% match in the blank does not make a real new band look
    ///   unchanged.
    public init(
        after: BandRuleReport,
        before: BandRuleReport?,
        threshold: Double = 0.6,
        shiftTolerance: Double = BandComparison.defaultShiftTolerance
    ) {
        let present = Dictionary(
            (before?.matches ?? []).filter { $0.confidence >= threshold }.map { ($0.rule.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var changes: [String: BandChange] = [:]
        var shifts: [String: Double] = [:]
        for match in after.matches {
            if match.isPenalized {
                changes[match.rule.id] = .overlaps
                continue
            }
            guard before != nil else {
                changes[match.rule.id] = .found
                continue
            }
            guard let old = present[match.rule.id] else {
                changes[match.rule.id] = .appears
                continue
            }
            if let new = match.primaryPeak?.position, let previous = old.primaryPeak?.position {
                let shift = new - previous
                shifts[match.rule.id] = shift
                changes[match.rule.id] = abs(shift) > shiftTolerance ? .shifted : .unchanged
            } else {
                changes[match.rule.id] = .unchanged
            }
        }
        let afterIDs = Set(after.matches.map(\.rule.id))
        self.changes = changes
        self.shifts = shifts
        self.disappeared = present.values
            .filter { !afterIDs.contains($0.rule.id) }
            .sorted { ($0.confidence, $1.rule.id) > ($1.confidence, $0.rule.id) }
    }

    public func change(for ruleID: String) -> BandChange {
        changes[ruleID] ?? .found
    }
}
