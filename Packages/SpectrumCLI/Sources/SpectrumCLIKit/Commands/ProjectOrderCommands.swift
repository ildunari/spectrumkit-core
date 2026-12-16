import ArgumentParser
import Foundation
import SpectrumCore

// The app's Spectra menu and sidebar drag-reorder for scripts: remove spectra,
// sort, reverse and move them (`Project+Ordering`). The project order is the
// order of the sidebar's Project Order sort, the legend and the series colors.

struct ProjectRemoveCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "remove",
        abstract: "Remove spectra from a project, as the app's Delete and Spectra menu do.",
        discussion: """
        Give the spectra with --entry, or one of --hidden, --all or --last. A spectrum \
        another one reads (made from it by Combine, or using it in a Combine or Align \
        step) is kept: with --entry nothing is removed and the error names the readers, \
        as the sidebar's Delete refuses; with --hidden, --all or --last the others go and \
        a warning names what was kept and why, as the Spectra menu does.
        """
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The spectrum to remove, by name or id (repeatable).")
    var entry: [String] = []

    @Flag(help: "Remove every spectrum hidden from the plot.")
    var hidden = false

    @Flag(help: "Remove every spectrum.")
    var all = false

    @Flag(help: "Remove the last spectrum in project order.")
    var last = false

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let modes = [!entry.isEmpty, hidden, all, last].filter { $0 }.count
        guard modes == 1 else { throw CLIError("Give exactly one of --entry, --hidden, --all or --last.") }
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let outcome: EntryRemovalOutcome
        if !entry.isEmpty {
            let ids = Set(try ProjectStore.select(entry, in: loaded, projectName: url.lastPathComponent).map(\.id))
            let readers = loaded.dependents(ofRemoving: ids)
            guard readers.isEmpty else {
                let names = readers.map { "\"\($0.name)\"" }.formatted(.list(type: .and))
                throw CLIError("\(names) \(readers.count == 1 ? "uses" : "use") a spectrum you asked to remove (Combine or Align); remove \(readers.count == 1 ? "it" : "them") too, or remove that step first. Nothing was removed.")
            }
            outcome = loaded.removeEntriesKeepingReadOnes(ids)
        } else if hidden {
            outcome = loaded.removeHiddenEntries()
        } else if all {
            outcome = loaded.removeAllEntries()
        } else {
            outcome = loaded.removeLastEntry()
        }
        if outcome.isBlocked {
            context.warn(Self.blockedWarning(outcome, in: loaded))
        }
        if outcome.changed {
            try ProjectStore.write(loaded, to: url)
        } else if !outcome.isBlocked {
            context.warn("No spectra to remove.")
        }
        try ProjectListCommand.emit(loaded, url: url, entry: nil, output: output, context: context)
    }

    /// Names the kept spectra and the ones that read them; `project` is after the remove.
    static func blockedWarning(_ outcome: EntryRemovalOutcome, in project: Project) -> String {
        let names = { (ids: [UUID]) in
            ids.compactMap { id in project.entries.first { $0.id == id }?.name }.map { "\"\($0)\"" }
                .formatted(.list(type: .and))
        }
        return "Kept \(names(outcome.blockedIDs)): \(names(outcome.dependentIDs)) \(outcome.dependentIDs.count == 1 ? "uses" : "use") \(outcome.blockedIDs.count == 1 ? "it" : "them") in a Combine or Align step."
    }
}

struct ProjectSortCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "sort",
        abstract: "Sort the project's spectra, as the app's Spectra > Sort By does.",
        discussion: """
        Rewrites the project order. Names compare as Finder does ("S2" before "S10"); \
        spectra without an import date (combined ones) go last either way, and equal \
        spectra keep their order.
        """
    )

    enum Key: String, ExpressibleByArgument, CaseIterable {
        case name, legend, date

        var sortKey: EntrySortKey {
            switch self {
            case .name: .name
            case .legend: .legendText
            case .date: .date
            }
        }
    }

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "name, legend (the legend text, else the name) or date (when imported).")
    var by: Key = .name

    @Flag(help: "Sort in descending order (Z to A, newest first).")
    var descending = false

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        if loaded.sortEntries(by: by.sortKey, ascending: !descending) {
            try ProjectStore.write(loaded, to: url)
        }
        try ProjectListCommand.emit(loaded, url: url, entry: nil, output: output, context: context)
    }
}

struct ProjectReverseCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "reverse",
        abstract: "Reverse the order of the project's spectra, as the app's Spectra > Reverse Order does."
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "Only the spectra in this folder, by name or id. Default: every spectrum.")
    var folder: String?

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let changed: Bool
        if let folder {
            changed = loaded.reverseEntries(inFolder: try Self.folderID(folder, in: loaded, projectName: url.lastPathComponent))
        } else {
            changed = loaded.reverseEntries()
        }
        if changed { try ProjectStore.write(loaded, to: url) }
        try ProjectListCommand.emit(loaded, url: url, entry: nil, output: output, context: context)
    }

    static func folderID(_ reference: String, in project: Project, projectName: String) throws -> UUID {
        if let id = UUID(uuidString: reference), project.folders.contains(where: { $0.id == id }) { return id }
        let matches = project.folders.filter { $0.name.caseInsensitiveCompare(reference) == .orderedSame }
        guard let folder = matches.first else { throw CLIError("\(projectName) has no folder named \"\(reference)\".") }
        guard matches.count == 1 else { throw CLIError("\(projectName) has \(matches.count) folders named \"\(reference)\"; give its id.") }
        return folder.id
    }
}

struct ProjectMoveCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "move",
        abstract: "Move spectra in the project order, as dragging sidebar rows in Project Order does.",
        discussion: """
        The spectra keep their order among themselves and go just before --before, or \
        to the end with --to-end. Folders are not changed.
        """
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The spectrum to move, by name or id (repeatable).")
    var entry: [String]

    @Option(help: "Put them just before this spectrum, by name or id.")
    var before: String?

    @Flag(help: "Put them at the end instead.")
    var toEnd = false

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        guard !entry.isEmpty else { throw CLIError("Give the spectra to move with --entry.") }
        guard (before != nil) != toEnd else { throw CLIError("Give one of --before or --to-end.") }
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let name = url.lastPathComponent
        let ids = Set(try ProjectStore.select(entry, in: loaded, projectName: name).map(\.id))
        let target = try before.map { try ProjectStore.entry($0, in: loaded, projectName: name).id }
        if loaded.moveEntries(ids, before: target) { try ProjectStore.write(loaded, to: url) }
        try ProjectListCommand.emit(loaded, url: url, entry: nil, output: output, context: context)
    }
}
