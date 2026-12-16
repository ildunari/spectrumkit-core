import Foundation

// Group steps (recipe schema 8): work a batch does across spectra before the
// recipe's own steps run on each one. A recipe can average the replicates of a
// sample into one spectrum and subtract the batch's own blank, finding both from
// the names of the spectra it is run on, so one recipe works on every folder.

/// How a recipe combines the spectra of a batch before its steps run.
public struct RecipeGrouping: Sendable, Hashable, Codable {
    /// Averages replicates of one sample into one spectrum; nil runs every spectrum on its own.
    public var replicates: ReplicateRule?
    /// Subtracts the batch's own blank from every other spectrum; nil subtracts nothing.
    public var blank: BlankRule?

    public init(replicates: ReplicateRule? = nil, blank: BlankRule? = nil) {
        self.replicates = replicates
        self.blank = blank
    }

    /// True when neither rule is set, so the batch runs as if there were no grouping.
    public var isEmpty: Bool { replicates == nil && blank == nil }

    /// Which spectra are replicates of one sample.
    public struct ReplicateRule: Sendable, Hashable, Codable {
        /// A regular expression that puts names in one group when its capture groups
        /// (or the whole match, without captures) match the same text, ignoring case:
        /// `(.+)-scan\d+` groups "PLGA-scan1" and "PLGA-scan2" as "PLGA". Nil finds
        /// replicates automatically from a trailing replicate number
        /// (``ReplicateGrouping/byNameStem(_:)``: "PLGA_1", "PLGA_2", "PLGA rep3").
        public var pattern: String?
        public var method: AveragingMethod

        public init(pattern: String? = nil, method: AveragingMethod = .mean) {
            self.pattern = pattern
            self.method = method
        }
    }

    /// Which spectra are blanks, and what they are subtracted from.
    public struct BlankRule: Sendable, Hashable, Codable {
        /// A regular expression a blank's name matches somewhere, ignoring case. Nil
        /// finds blanks automatically: names holding "blank", "background", "bkg" or
        /// "bg" as a word of their own ("Blank_1", "KBr blank", "bkg-2"; not "bgcolor").
        public var pattern: String?
        /// The blank is multiplied by this before it is subtracted.
        public var factor: Double

        public init(pattern: String? = nil, factor: Double = 1) {
            self.pattern = pattern
            self.factor = factor
        }

        /// The pattern automatic mode uses.
        public static let automaticPattern = #"(?:^|[^A-Za-z])(?:blank|background|bkg|bg)(?:[^A-Za-z]|$)"#

        func regex() throws(ProcessingError) -> Regex<AnyRegexOutput> {
            try RecipeGrouping.regex(pattern ?? Self.automaticPattern, what: "blank")
        }
    }

    static func regex(_ pattern: String, what: String) throws(ProcessingError) -> Regex<AnyRegexOutput> {
        do {
            return try Regex(pattern).ignoresCase()
        } catch {
            throw .invalidParameter("the \(what) pattern \"\(pattern)\" is not a valid regular expression")
        }
    }

    /// One line per rule, for recipe listings: "Average replicates (found by name)".
    public var descriptions: [String] {
        var lines: [String] = []
        if let replicates {
            let how = replicates.pattern.map { "names matching \($0)" } ?? "found by name"
            lines.append("\(replicates.method == .median ? "Median of" : "Average") replicates (\(how))")
        }
        if let blank {
            let how = blank.pattern.map { "names matching \($0)" } ?? "found by name"
            let factor = blank.factor == 1 ? "" : String(format: " × %g", blank.factor)
            lines.append("Subtract the batch's blank\(factor) (\(how))")
        }
        return lines
    }
}

/// One spectrum a batch is run on, as the group steps see it.
public struct BatchGroupMember: Sendable, Hashable {
    public var id: UUID
    public var name: String
    /// The folder the spectrum's file is in. Replicates group within one folder, and
    /// a spectrum takes the blank of its own folder when that folder has one.
    public var folder: String?

    public init(id: UUID, name: String, folder: String? = nil) {
        self.id = id
        self.name = name
        self.folder = folder
    }
}

/// Which spectra of a batch run together: the plan a ``RecipeGrouping`` makes from names.
public struct BatchGroupPlan: Sendable, Hashable {
    /// One spectrum the recipe's steps run on: a sample's replicates, or one spectrum.
    public struct Unit: Sendable, Hashable, Identifiable {
        /// The first member's id.
        public var id: UUID
        /// The sample's name: the replicates' shared stem, or the spectrum's own name.
        public var name: String
        /// The spectra averaged, in batch order. One member is run as it is.
        public var memberIDs: [UUID]
        /// The blanks subtracted (their average when there are several); empty when
        /// the recipe subtracts no blank or none was found for this unit.
        public var blankIDs: [UUID]
    }

    public var units: [Unit]
    /// The spectra used as blanks. They are not run themselves.
    public var blankIDs: [UUID]
    /// True when the recipe subtracts a blank; a unit without one then fails.
    public var needsBlank: Bool

    /// Plans `members` for `grouping`. Blanks are found first and taken out; the
    /// rest are grouped into samples. A sample uses the blanks of its own folder, or
    /// every blank of the batch when its folder has none.
    /// - Throws: ``ProcessingError/invalidParameter(_:)`` for a pattern that is not
    ///   a valid regular expression.
    public static func make(_ grouping: RecipeGrouping, members: [BatchGroupMember]) throws(ProcessingError) -> BatchGroupPlan {
        var blanks: [BatchGroupMember] = []
        var samples = members
        if let rule = grouping.blank {
            let regex = try rule.regex()
            blanks = members.filter { baseName($0.name).contains(regex) }
            let ids = Set(blanks.map(\.id))
            samples = members.filter { !ids.contains($0.id) }
        }
        let groups = try sampleGroups(samples, rule: grouping.replicates)
        let foldersByID = Dictionary(members.map { ($0.id, $0.folder) }, uniquingKeysWith: { first, _ in first })
        let units = groups.map { group -> Unit in
            let folder = group.memberIDs.first.flatMap { foldersByID[$0] } ?? nil
            let own = blanks.filter { $0.folder == folder }
            return Unit(id: group.memberIDs[0], name: group.name, memberIDs: group.memberIDs,
                        blankIDs: (own.isEmpty ? blanks : own).map(\.id))
        }
        return BatchGroupPlan(units: units, blankIDs: blanks.map(\.id), needsBlank: grouping.blank != nil)
    }

    /// The name without a file extension of letters, as replicate grouping reads it.
    private static func baseName(_ name: String) -> String {
        ReplicateGrouping.parse(name).baseName
    }

    private static func sampleGroups(_ samples: [BatchGroupMember], rule: RecipeGrouping.ReplicateRule?) throws(ProcessingError) -> [ReplicateGroup] {
        guard let rule else {
            return samples.map { ReplicateGroup(name: $0.name, memberIDs: [$0.id]) }
        }
        // Replicates group within a folder: "PLGA_1" in two folders is two samples.
        var folders: [String?] = []
        for sample in samples where !folders.contains(sample.folder) { folders.append(sample.folder) }
        var groups: [(first: Int, group: ReplicateGroup)] = []
        let position = Dictionary(samples.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let regex = try rule.pattern.map { pattern throws(ProcessingError) in try RecipeGrouping.regex(pattern, what: "replicate") }
        for folder in folders {
            let inFolder = samples.filter { $0.folder == folder }
            let made: [ReplicateGroup]
            if let regex {
                made = patternGroups(inFolder, regex: regex)
            } else {
                made = ReplicateGrouping.byNameStem(inFolder.map { ($0.id, $0.name) })
            }
            groups += made.map { (position[$0.memberIDs[0]] ?? 0, $0) }
        }
        // Samples keep the batch's order by their first member.
        return groups.sorted { $0.first < $1.first }.map(\.group)
    }

    /// Groups names by what the pattern's capture groups matched (the whole match
    /// without captures), ignoring case. A name that does not match runs on its own.
    private static func patternGroups(_ samples: [BatchGroupMember], regex: Regex<AnyRegexOutput>) -> [ReplicateGroup] {
        var order: [String] = []
        var groups: [String: ReplicateGroup] = [:]
        var singles = 0
        for sample in samples {
            let base = baseName(sample.name)
            guard let match = base.firstMatch(of: regex) else {
                singles += 1
                let key = "\u{0}single\(singles)"
                order.append(key)
                groups[key] = ReplicateGroup(name: base, memberIDs: [sample.id])
                continue
            }
            let captures = match.output.dropFirst().compactMap { $0.substring.map(String.init) }
            let label = captures.isEmpty ? String(base[match.range]) : captures.joined(separator: " ")
            // The key keeps each capture apart and an unmatched one in its place, so
            // "a b" + "c" and "a" + "b c" stay two samples though both read "a b c".
            let key = captures.isEmpty ? label.lowercased() : match.output.dropFirst()
                .map { $0.substring.map { "+" + $0.lowercased() } ?? "-" }.joined(separator: "\u{1}")
            if groups[key] == nil {
                order.append(key)
                groups[key] = ReplicateGroup(name: label.trimmingCharacters(in: .whitespaces), memberIDs: [])
            }
            groups[key]?.memberIDs.append(sample.id)
        }
        return order.compactMap { groups[$0] }
    }
}
