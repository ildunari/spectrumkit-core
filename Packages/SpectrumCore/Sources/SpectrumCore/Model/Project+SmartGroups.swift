import Foundation

/// Saved filters the sidebar lists under Smart Groups. Each is a rule over what
/// the project already records about a spectrum, so membership follows edits,
/// processing and fits without being stored.
public enum SmartGroup: String, Sendable, Hashable, CaseIterable, Identifiable {
    /// No enabled baseline step in the spectrum's processing history.
    case needsBaseline
    /// At least one saved fit result.
    case hasFit
    /// At least one tag.
    case tagged
    /// A color label.
    case labeled
    /// A note.
    case hasNotes

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .needsBaseline: "Needs Baseline"
        case .hasFit: "Has Fit"
        case .tagged: "Tagged"
        case .labeled: "Labeled"
        case .hasNotes: "Has Notes"
        }
    }
}

extension ProcessingKind {
    /// The steps that remove a baseline: linear, adaptive, scattering, AsLS and arPLS.
    public var isBaselineCorrection: Bool {
        switch self {
        case .baselineLinear, .baselineAdaptive, .baselineScattering, .baselineAsLS, .baselineArPLS: true
        default: false
        }
    }
}

extension Project {
    /// Whether `entry` belongs to `group`.
    public func contains(_ entry: SpectrumEntry, in group: SmartGroup) -> Bool {
        switch group {
        case .needsBaseline: !entry.history.contains { $0.isEnabled && $0.kind.isBaselineCorrection }
        case .hasFit: fitResults.contains { $0.entryID == entry.id }
        case .tagged: !entry.tags.isEmpty
        case .labeled: entry.colorLabel != nil
        case .hasNotes: entry.note != nil
        }
    }

    /// The ids of entries with at least one saved fit, for passing to
    /// ``smartGroups(of:fittedEntryIDs:)`` when checking many entries.
    public var fittedEntryIDs: Set<UUID> { Set(fitResults.map(\.entryID)) }

    /// Every smart group `entry` belongs to. Pass `fittedEntryIDs`
    /// (``fittedEntryIDs``) when checking many entries, so the fit results are
    /// scanned once rather than once per entry.
    public func smartGroups(of entry: SpectrumEntry, fittedEntryIDs: Set<UUID>? = nil) -> Set<SmartGroup> {
        let fitted = fittedEntryIDs.map { $0.contains(entry.id) } ?? fitResults.contains { $0.entryID == entry.id }
        return Set(SmartGroup.allCases.filter { group in
            group == .hasFit ? fitted : contains(entry, in: group)
        })
    }

    /// The entries in `group`, in project order.
    public func entries(in group: SmartGroup) -> [SpectrumEntry] {
        entries.filter { contains($0, in: group) }
    }

    /// When `entry` came into the project, for the sidebar's Recent row and date
    /// sort: its file's import date, or for a combined entry the latest of its
    /// operands' dates. nil when nothing records it.
    public func addedDate(of entry: SpectrumEntry) -> Date? {
        var resolver = AddedDateResolver(project: self)
        return resolver.date(of: entry)
    }

    /// ``addedDate(of:)`` for every entry, by entry id, in one pass: each entry is
    /// resolved once, however many combined entries use it. Entries with no known
    /// date are left out.
    public func addedDates() -> [UUID: Date] {
        var resolver = AddedDateResolver(project: self)
        var dates: [UUID: Date] = [:]
        for entry in entries {
            if let date = resolver.date(of: entry) { dates[entry.id] = date }
        }
        return dates
    }
}

/// Resolves added dates with memoization, so chained Combine entries (each using
/// the previous two, say) take linear rather than exponential time, and stops at
/// an operand that loops back to an entry still being resolved, as a malformed
/// file might.
private struct AddedDateResolver {
    let entriesByID: [UUID: SpectrumEntry]
    let importDates: [UUID: Date]
    var resolved: [UUID: Date?] = [:]
    var inProgress: Set<UUID> = []

    init(project: Project) {
        entriesByID = Dictionary(project.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        importDates = Dictionary(project.sourceFiles.map { ($0.id, $0.importDate) }, uniquingKeysWith: { first, _ in first })
    }

    mutating func date(of entry: SpectrumEntry) -> Date? {
        if let known = resolved[entry.id] { return known }
        let date: Date?
        switch entry.origin {
        case let .imported(sourceFileID):
            date = importDates[sourceFileID]
        case let .combined(parameters):
            inProgress.insert(entry.id)
            var latest: Date?
            for id in parameters.operandEntryIDs where !inProgress.contains(id) {
                guard let operand = entriesByID[id], let operandDate = self.date(of: operand) else { continue }
                latest = max(latest ?? operandDate, operandDate)
            }
            inProgress.remove(entry.id)
            date = latest
        }
        resolved[entry.id] = .some(date)
        return date
    }
}
