import Foundation

// Averaging by group (gap list F172): one mean or median spectrum per group of
// entries, where groups come from sidebar folders, replicate numbers in the names,
// a name pattern, or the whole selection. Spectragryph's averaging dialog offers
// manual, all, pattern and numbering grouping (black-box observation in the gap
// list). Entries carry no tags yet, so there is no grouping by tag.

/// How entries are put into groups for averaging.
public enum AverageGrouping: Sendable, Hashable {
    /// All the entries as one group, named after the first.
    case all
    /// One group per sidebar folder. Entries outside any folder form one more group,
    /// "Unfiled".
    case folder
    /// Names that differ only in a trailing replicate number ("PLGA_1", "PLGA_2"),
    /// as the replicate statistics group them (``ReplicateGrouping/byNameStem(_:)``).
    case replicateNumber
    /// Names matching a regular expression, grouped by what its capture groups match:
    /// two names share a group only when every capture group matched the same text in
    /// both (or did not take part in either), so ("alpha beta", "gamma") and ("alpha",
    /// "beta gamma") stay apart. With no capture groups the whole match decides. The
    /// group's name is the captured text joined with spaces, so `(sample-\d+)-scan\d+`
    /// puts "sample-3-scan1" and "sample-3-scan2" in group "sample-3"; groups whose
    /// names would read the same show each capture separated by " | " instead. Names
    /// that do not match are left out.
    case pattern(String)
}

/// Which entries ``Project/averagePlan(_:among:)`` would average together.
public struct AveragePlan: Sendable, Hashable {
    /// Groups of two or more entries, in the order their first member appears.
    public var groups: [ReplicateGroup]
    /// Entries in no group: their name did not match, or their group had one member.
    public var leftOut: [UUID]

    public init(groups: [ReplicateGroup], leftOut: [UUID]) {
        self.groups = groups
        self.leftOut = leftOut
    }
}

extension Project {
    /// The groups `grouping` makes of the entries with `ids`, in project order (every
    /// entry when nil, except entries that are themselves an average or median of
    /// others, so averaging again does not fold earlier results in, and hidden
    /// references a recipe filed, such as a blank). Pure: the project
    /// is not changed.
    /// - Throws: ``ProcessingError/invalidParameter(_:)`` for a pattern that is not a
    ///   valid regular expression.
    public func averagePlan(_ grouping: AverageGrouping, among ids: [UUID]? = nil) throws(ProcessingError) -> AveragePlan {
        let chosen: [SpectrumEntry]
        if let ids {
            let wanted = Set(ids)
            chosen = entries.filter { wanted.contains($0.id) }
        } else {
            chosen = entries.filter { !$0.isAverage && !isFiledRecipeReference($0) }
        }

        var order: [String] = []
        var members: [String: [UUID]] = [:]
        var unmatched: [UUID] = []
        func add(_ id: UUID, to key: String) {
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(id)
        }

        switch grouping {
        case .all:
            if let first = chosen.first { order = [first.name]; members[first.name] = chosen.map(\.id) }
        case .folder:
            let names = Dictionary(folders.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            // Keyed by folder id, so two folders with one name stay apart.
            var keyNames: [String: String] = [:]
            for entry in chosen {
                let key = entry.folderID?.uuidString ?? ""
                keyNames[key] = entry.folderID.flatMap { names[$0] } ?? "Unfiled"
                add(entry.id, to: key)
            }
            let groups = order.map { ReplicateGroup(name: keyNames[$0] ?? $0, memberIDs: members[$0] ?? []) }
            return Self.plan(groups, unmatched: [])
        case .replicateNumber:
            let groups = ReplicateGrouping.byNameStem(chosen.map { ($0.id, $0.name) })
            return Self.plan(groups, unmatched: [])
        case let .pattern(pattern):
            let regex: Regex<AnyRegexOutput>
            do {
                regex = try Regex(pattern)
            } catch {
                throw .invalidParameter("\"\(pattern)\" is not a valid regular expression")
            }
            // Keyed by the whole capture tuple, with nil for a group that did not take
            // part, so the display names (which can coincide) never merge two groups.
            var tuples: [[String?]] = []
            var tupleMembers: [[String?]: [UUID]] = [:]
            for entry in chosen {
                guard let match = entry.name.firstMatch(of: regex) else {
                    unmatched.append(entry.id)
                    continue
                }
                let captures = match.output.dropFirst().map { $0.substring.map(String.init) }
                let key = captures.isEmpty ? [String(entry.name[match.range])] : captures
                if tupleMembers[key] == nil { tuples.append(key) }
                tupleMembers[key, default: []].append(entry.id)
            }
            let names = Self.groupNames(tuples)
            let groups = tuples.indices.map { ReplicateGroup(name: names[$0], memberIDs: tupleMembers[tuples[$0]] ?? []) }
            return Self.plan(groups, unmatched: unmatched)
        }
        let groups = order.map { ReplicateGroup(name: $0, memberIDs: members[$0] ?? []) }
        return Self.plan(groups, unmatched: unmatched)
    }

    /// Readable names for distinct capture tuples: the captured text joined with
    /// spaces, or, where two tuples would read the same, each capture separated by
    /// " | " (an empty slot for one that did not take part), numbered if even that
    /// repeats.
    static func groupNames(_ tuples: [[String?]]) -> [String] {
        let plain = tuples.map { $0.compactMap { $0 }.joined(separator: " ") }
        var counts: [String: Int] = [:]
        for name in plain { counts[name, default: 0] += 1 }
        let spelled = tuples.indices.map { i in
            counts[plain[i]]! > 1 ? tuples[i].map { $0 ?? "" }.joined(separator: " | ") : plain[i]
        }
        var used: Set<String> = []
        return spelled.map { name in
            var unique = name
            var number = 2
            while used.contains(unique) {
                unique = "\(name) (\(number))"
                number += 1
            }
            used.insert(unique)
            return unique
        }
    }

    private static func plan(_ groups: [ReplicateGroup], unmatched: [UUID]) -> AveragePlan {
        AveragePlan(
            groups: groups.filter { $0.memberIDs.count > 1 },
            leftOut: unmatched + groups.filter { $0.memberIDs.count < 2 }.flatMap(\.memberIDs)
        )
    }

    /// Adds one entry per group holding the `method` average of its members' processed
    /// spectra (`processed`, by entry id), on the first member's grid over the range
    /// all members cover (``Spectrum/average(of:method:)``). Each new entry records
    /// what it was made from as its origin, `.combined` with an Average or Median
    /// operation and the members as operands, so deleting a member is refused while
    /// it exists (``dependents(ofRemoving:)``). The stored spectrum is the result
    /// when it was made and has no history; it does not follow later edits of the
    /// members. Named "<group> mean" or "<group> median" (with a number when that
    /// name is taken), it goes into the members' folder when they share one. Groups
    /// of fewer than two entries are skipped. Nothing is added when any group fails.
    /// - Returns: the new entries, in group order.
    /// - Throws: ``ProcessingError/missingOperand(_:)`` for a member without a
    ///   processed spectrum, and the average's own errors (units, no common range).
    @discardableResult
    public mutating func addAveragedEntries(
        _ groups: [ReplicateGroup], method: AveragingMethod, processed: [UUID: Spectrum]
    ) throws(ProcessingError) -> [SpectrumEntry] {
        var added: [SpectrumEntry] = []
        var names = Set(entries.map(\.name))
        for group in groups where group.memberIDs.count > 1 {
            var spectra: [Spectrum] = []
            for id in group.memberIDs {
                guard let spectrum = processed[id] else { throw .missingOperand(id) }
                spectra.append(spectrum)
            }
            let result = try Spectrum.average(of: spectra, method: method)
            let folders = Set(group.memberIDs.map { id in entries.first { $0.id == id }?.folderID })
            var entry = SpectrumEntry(
                spectrum: result,
                origin: .combined(ArithmeticParameters(operation: method.operation, operandEntryIDs: group.memberIDs)),
                folderID: folders.count == 1 ? folders.first ?? nil : nil,
                color: .series(entries.count + added.count)
            )
            let base = "\(group.name) \(method.rawValue)"
            var name = base
            var number = 2
            while names.contains(name) {
                name = "\(base) \(number)"
                number += 1
            }
            names.insert(name)
            entry.rename(to: name)
            added.append(entry)
        }
        entries += added
        return added
    }
}

extension SpectrumEntry {
    /// Whether the entry is the average or median of other entries: made as one, or
    /// with an enabled Average or Median step in its history.
    public var isAverage: Bool {
        func averages(_ p: ArithmeticParameters) -> Bool { p.operation == .average || p.operation == .median }
        if case let .combined(parameters) = origin, averages(parameters) { return true }
        return history.contains { step in
            guard step.isEnabled, case let .arithmetic(p) = step.parameters else { return false }
            return averages(p)
        }
    }
}
