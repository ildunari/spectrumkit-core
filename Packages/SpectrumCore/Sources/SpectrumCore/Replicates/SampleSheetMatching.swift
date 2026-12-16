import Foundation

/// Which loaded spectrum each sample-sheet row names, and what is left over.
public struct SampleSheetMatch: Sendable, Hashable {
    /// The input spectrum for each row, by row index; absent where no input matches.
    public var spectrumForRow: [Int: UUID]
    /// Rows that name no input spectrum, by index.
    public var unmatchedRows: [Int]
    /// Inputs that no row names, in input order. They are not analyzed.
    public var unlistedSpectra: [UUID]
}

/// Why rows and inputs could not be matched one to one.
public enum SampleSheetMatchError: Error, Equatable, Sendable, LocalizedError {
    /// Several inputs answer to one row's spectrum name.
    case ambiguous(line: Int, name: String, count: Int)
    /// One input answers to two rows.
    case matchedTwice(name: String, lines: [Int])

    public var errorDescription: String? {
        switch self {
        case let .ambiguous(line, name, count):
            "Line \(line) of the sample sheet names \"\(name)\", which matches \(count) input spectra. Use a name that matches one."
        case let .matchedTwice(name, lines):
            "The input spectrum \"\(name)\" matches lines \(lines.map(String.init).joined(separator: " and ")) of the sample sheet."
        }
    }
}

extension SampleSheet {
    /// Matches rows to `inputs` by spectrum name, file name, or file name without
    /// its extension, ignoring case. An exact name match wins over the looser ones.
    public func match(_ inputs: [(id: UUID, name: String, file: String?)]) throws(SampleSheetMatchError) -> SampleSheetMatch {
        func keys(_ input: (id: UUID, name: String, file: String?)) -> [[String]] {
            var loose: [String] = []
            if let file = input.file {
                let url = URL(fileURLWithPath: file)
                // deletingPathExtension also strips numeric extensions such as OPUS
                // `.0`, which the name grouping keeps as part of the name.
                loose += [url.lastPathComponent, url.deletingPathExtension().lastPathComponent,
                          ReplicateGrouping.parse(url.lastPathComponent).baseName]
            }
            loose.append(ReplicateGrouping.parse(input.name).baseName)
            return [[input.name.lowercased()], loose.map { $0.lowercased() }]
        }
        let inputKeys = inputs.map(keys)
        var spectrumForRow: [Int: UUID] = [:]
        var unmatched: [Int] = []
        var claimedBy: [UUID: Int] = [:]
        for (index, row) in rows.enumerated() {
            let wanted = row.spectrum.lowercased()
            var hits: [Int] = []
            for tier in 0..<2 where hits.isEmpty {
                hits = inputs.indices.filter { inputKeys[$0][tier].contains(wanted) }
            }
            guard !hits.isEmpty else { unmatched.append(index); continue }
            guard hits.count == 1 else { throw .ambiguous(line: row.line, name: row.spectrum, count: hits.count) }
            let input = inputs[hits[0]]
            if let other = claimedBy[input.id] {
                throw .matchedTwice(name: input.name, lines: [rows[other].line, row.line])
            }
            claimedBy[input.id] = index
            spectrumForRow[index] = input.id
        }
        return SampleSheetMatch(
            spectrumForRow: spectrumForRow, unmatchedRows: unmatched,
            unlistedSpectra: inputs.map(\.id).filter { claimedBy[$0] == nil }
        )
    }

    /// What the file-name grouping (``ReplicateGrouping/byNameStem(_:)``) would
    /// have inferred from the matched spectra's names, set beside the specimens the
    /// sheet declares, so a wrong naming convention shows before it is relied on.
    public func groupingPreview(_ names: [Int: String]) -> SampleGroupingPreview {
        let indices = rows.indices.filter { names[$0] != nil }
        let ids = Dictionary(uniqueKeysWithValues: indices.map { (UUID(), $0) })
        let order = ids.sorted { $0.value < $1.value }
        let groups = ReplicateGrouping.byNameStem(order.map { ($0.key, names[$0.value]!) })
        var inferred: [SampleGroupingPreview.Group] = []
        var specimenGroups: [String: Set<Int>] = [:]
        for (number, group) in groups.enumerated() {
            let members = group.memberIDs.compactMap { ids[$0] }
            let specimens = members.map { rows[$0].specimen }
            for specimen in specimens { specimenGroups[specimen, default: []].insert(number) }
            inferred.append(.init(
                name: group.name, spectra: members.map { rows[$0].spectrum },
                specimens: specimens.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
            ))
        }
        // The names agree with the sheet when each inferred group is one specimen
        // and each specimen's scans fall in one inferred group.
        let agrees = inferred.allSatisfy { $0.specimens.count == 1 } && specimenGroups.values.allSatisfy { $0.count == 1 }
        return SampleGroupingPreview(groups: inferred, agreesWithSheet: agrees)
    }
}

/// The file-name grouping next to the declared design. Only a preview: the
/// sheet, not the names, decides the analysis.
public struct SampleGroupingPreview: Sendable, Hashable, Codable {
    public struct Group: Sendable, Hashable, Codable {
        /// The inferred group's name (the shared name stem).
        public var name: String
        /// Sheet spectrum names in the group.
        public var spectra: [String]
        /// The sheet's specimens those spectra belong to.
        public var specimens: [String]
    }

    public var groups: [Group]
    /// Every inferred group is exactly one declared specimen and back.
    public var agreesWithSheet: Bool
}
