import Foundation

/// Free-text tags on spectra ("PLGA", "batch 3", "50 °C"). Tags compare without
/// regard to case or accents, so "plga" and "PLGA" are one tag; the spelling first
/// used is kept.
extension Project {
    /// Every tag in the project, one spelling each, sorted by name, so the list
    /// does not move when spectra are reordered.
    public var allTags: [String] { Self.uniqueTags(entries.flatMap(\.tags)) }

    /// `tags` without repeats (the first spelling of each), sorted by name.
    public static func uniqueTags(_ tags: [String]) -> [String] {
        var seen: [String] = []
        for tag in tags where !seen.contains(where: { sameTag($0, tag) }) {
            seen.append(tag)
        }
        return seen.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Adds `tag` to the entries with `ids` (when `present`), or removes it. A tag
    /// is trimmed and spelled as it already is elsewhere in the project. Returns
    /// whether anything changed.
    @discardableResult
    public mutating func setTag(_ tag: String, on ids: Set<UUID>, present: Bool) -> Bool {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let spelling = allTags.first { Self.sameTag($0, trimmed) } ?? trimmed
        var changed = false
        for index in entries.indices where ids.contains(entries[index].id) {
            let has = entries[index].tags.contains { Self.sameTag($0, spelling) }
            if present, !has {
                entries[index].tags.append(spelling)
                changed = true
            } else if !present, has {
                entries[index].tags.removeAll { Self.sameTag($0, spelling) }
                changed = true
            }
        }
        return changed
    }

    /// Whether two tags are the same tag.
    public static func sameTag(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}
