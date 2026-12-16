import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit project average`: one new mean or median spectrum per group of a
/// project's spectra (`Project.averagePlan`, `Project.addAveragedEntries`).
struct ProjectAverageCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "average",
        abstract: "Add one averaged spectrum (mean or median) per group of a project's spectra.",
        discussion: """
        Groups come from --by: folder (one group per sidebar folder; spectra outside \
        folders form "Unfiled"), replicate (names that differ only in a trailing \
        replicate number, as `replicates` groups them), pattern (names matching \
        --pattern, a regular expression, grouped by what its capture groups match, so \
        names share a group only when every capture matched the same text; the \
        captured text names the group, with " | " between captures when two groups \
        would read the same) or all (every spectrum, or every --entry, as one \
        group). Each group of two or more becomes a new spectrum named "<group> mean" \
        or "<group> median", made from the members as processed now, on the first \
        member's x values over the range all of them cover. It records its members, \
        so they cannot be deleted while it exists, and does not follow later edits. \
        Earlier averages are not grouped again unless named with --entry.
        """
    )

    enum Grouping: String, ExpressibleByArgument, CaseIterable {
        case folder, replicate, pattern, all
    }

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "folder, replicate, pattern or all.")
    var by: Grouping

    @Option(help: "With --by pattern: a regular expression; its capture groups name the group, e.g. \"(sample-\\d+)-scan\\d+\".")
    var pattern: String?

    @Option(help: "Only these spectra (name or id, repeatable).")
    var entry: [String] = []

    @Flag(help: "Take the median at each point instead of the mean.")
    var median = false

    @Flag(name: .customLong("dry-run"), help: "Print the groups without adding anything.")
    var dryRun = false

    @OptionGroup var output: OutputOptions

    func validate() throws {
        if by == .pattern, pattern == nil { throw ValidationError("--by pattern needs --pattern <regex>.") }
        if by != .pattern, pattern != nil { throw ValidationError("--pattern goes with --by pattern.") }
    }

    struct Group: Encodable {
        var name: String
        var members: [String]
        /// The new entry, nil for a dry run.
        var entryID: UUID?
        var entryName: String?
    }

    struct Report: Encodable {
        var method: AveragingMethod
        var groups: [Group]
        var leftOut: [String]
    }

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let ids = try entry.isEmpty ? nil : entry.map { try ProjectStore.entry($0, in: loaded, projectName: url.lastPathComponent).id }
        let grouping: AverageGrouping = switch by {
        case .folder: .folder
        case .replicate: .replicateNumber
        case .pattern: .pattern(pattern ?? "")
        case .all: .all
        }
        let plan: AveragePlan
        do {
            plan = try loaded.averagePlan(grouping, among: ids)
        } catch {
            throw CLIError(ErrorMessages.describe(error))
        }
        guard !plan.groups.isEmpty else {
            throw CLIError("No group has two or more spectra to average; nothing was added.")
        }
        let names = Dictionary(loaded.entries.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let method: AveragingMethod = median ? .median : .mean

        var added: [SpectrumEntry] = []
        if !dryRun {
            let members = plan.groups.flatMap(\.memberIDs)
            let replay = try ProjectReplay(loaded, entries: members)
            if let broken = members.first(where: replay.incomplete.contains) {
                throw CLIError("\"\(names[broken] ?? broken.uuidString)\" has a Combine step that cannot run, so it cannot be averaged; nothing was added.")
            }
            do {
                added = try loaded.addAveragedEntries(plan.groups, method: method, processed: replay.spectra)
            } catch {
                throw CLIError("\(ErrorMessages.describe(error)); nothing was added.")
            }
            try ProjectStore.write(loaded, to: url)
        }

        let groups = plan.groups.enumerated().map { index, group in
            Group(
                name: group.name, members: group.memberIDs.map { names[$0] ?? $0.uuidString },
                entryID: added.indices.contains(index) ? added[index].id : nil,
                entryName: added.indices.contains(index) ? added[index].name : nil
            )
        }
        let report = Report(method: method, groups: groups, leftOut: plan.leftOut.map { names[$0] ?? $0.uuidString })
        let table = TextTable(
            title: dryRun ? "Groups (dry run)" : "Added to \(url.lastPathComponent)",
            header: ["Group", "Spectra", "New spectrum"],
            numericColumns: [], rows: groups.map { [$0.name, $0.members.joined(separator: ", "), $0.entryName ?? ""] }
        )
        try output.emit(report, tables: [table], in: context)
    }
}
