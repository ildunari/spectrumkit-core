import Foundation

/// A named set of replicates: spectra of one sample measured several times.
/// Members are ids (batch result ids or project entry ids), in the order given.
public struct ReplicateGroup: Sendable, Hashable, Codable, Identifiable {
    public let id: UUID
    public var name: String
    public var memberIDs: [UUID]

    public init(id: UUID = UUID(), name: String, memberIDs: [UUID]) {
        self.id = id
        self.name = name
        self.memberIDs = memberIDs
    }
}

/// Finds replicate groups from names.
public enum ReplicateGrouping {
    /// Groups items whose names differ only in a trailing replicate number:
    /// "PLGA_1.csv", "PLGA_2.csv" and "PLGA_3" share the stem "PLGA". See
    /// ``parse(_:)`` for what counts as a replicate number.
    ///
    /// A bare trailing number can also be a concentration or a time ("BSA 10",
    /// "BSA 20", "BSA 40"), so names whose numbers carry no marker group only when
    /// the numbers look like a replicate count: all different and spread no wider
    /// than twice the group size (1, 2, 3 or 2, 3, 5; not 10, 20, 40). A marked
    /// number ("rep2", "run 3", "#4", "(2)") always groups. Names that do not
    /// group stay as groups of one, which callers can drop. Groups keep the order
    /// in which their first member appears, and members keep their order.
    public static func byNameStem(_ items: [(id: UUID, name: String)]) -> [ReplicateGroup] {
        var order: [String] = []
        var members: [String: [(id: UUID, name: String, parsed: ParsedName)]] = [:]
        for item in items {
            let parsed = parse(item.name)
            // Case does not split a group ("plga_1", "PLGA_2").
            let key = parsed.stem.lowercased()
            if members[key] == nil { order.append(key) }
            members[key, default: []].append((item.id, item.name, parsed))
        }
        var groups: [ReplicateGroup] = []
        for key in order {
            let list = members[key] ?? []
            let numbers = list.compactMap(\.parsed.number)
            let marked = list.allSatisfy(\.parsed.isMarked)
            let looksLikeReplicates = numbers.count == list.count
                && Set(numbers).count == numbers.count
                && (numbers.max()! - numbers.min()! <= 2 * (numbers.count - 1))
            if list.count > 1, numbers.count == list.count, marked || looksLikeReplicates {
                groups.append(ReplicateGroup(name: list[0].parsed.stem, memberIDs: list.map(\.id)))
            } else {
                groups += list.map { ReplicateGroup(name: $0.parsed.baseName, memberIDs: [$0.id]) }
            }
        }
        return groups
    }

    /// A name split into its stem and trailing replicate number.
    public struct ParsedName: Sendable, Hashable {
        /// The name without its file extension.
        public var baseName: String
        /// ``baseName`` without the replicate number; equal to it when there is none.
        public var stem: String
        public var number: Int?
        /// The number came with "rep", "replicate", "run", "r", "#" or parentheses.
        public var isMarked: Bool
    }

    /// Splits off the file extension and a trailing replicate number: one to three
    /// digits at the end after a space, `_`, `-` or `.`, optionally led by "rep",
    /// "replicate", "run", "r" or "#" ("_1", "-rep2", " run 3", ".r4", " #5"), or in
    /// parentheses ("(2)"). Digits glued to the name ("PEG2000", "sample1") are part
    /// of the name, so a polymer grade or sample code is never cut off.
    public static func parse(_ name: String) -> ParsedName {
        var base = name.trimmingCharacters(in: .whitespaces)
        if let dot = base.lastIndex(of: "."), dot != base.startIndex {
            let ext = base[base.index(after: dot)...]
            // Letters only, like every format SpectrumKit reads; "film.r5" keeps its marker.
            if (1...5).contains(ext.count), ext.allSatisfy(\.isLetter) {
                base = String(base[..<dot])
            }
        }
        let unmarked = #/[\s_\-.]+(\d{1,3})$/#
        let marked = #/(?i)(?:[\s_\-.]*(?:rep(?:licate)?|run)|[\s_\-.]+(?:r|#)|[\s_\-.]*#)[\s_\-.]*(\d{1,3})$|\s*\(\s*(\d{1,3})\s*\)$/#
        let plain = ParsedName(baseName: base, stem: base, number: nil, isMarked: false)
        if let match = base.firstMatch(of: marked), match.range.lowerBound != base.startIndex,
           let digits = match.output.1 ?? match.output.2, let number = Int(digits) {
            let stem = base[..<match.range.lowerBound].trimmingCharacters(in: .whitespaces)
            return stem.isEmpty ? plain : ParsedName(baseName: base, stem: stem, number: number, isMarked: true)
        }
        if let match = base.firstMatch(of: unmarked), match.range.lowerBound != base.startIndex, let number = Int(match.output.1) {
            let stem = base[..<match.range.lowerBound].trimmingCharacters(in: .whitespaces)
            return stem.isEmpty ? plain : ParsedName(baseName: base, stem: stem, number: number, isMarked: false)
        }
        return plain
    }
}
