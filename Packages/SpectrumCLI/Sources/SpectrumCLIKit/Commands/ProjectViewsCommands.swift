import ArgumentParser
import Foundation
import SpectrumCore

// The project's plot views: the app's in-window tabs over the plot (View > New
// View, Duplicate View, Close View, and Rename on a tab). Each view has its own
// shown spectra, layout, saved zoom, plot shape, cards, plot style, axis lock and
// display offsets. `figure --view` draws one.

/// One row of `project views list` and what the other view commands print.
struct PlotViewRow: Encodable {
    var index: Int
    var id: UUID
    var name: String
    var isActive: Bool
    var arrangement: String
    var shownCount: Int
    var hiddenCount: Int
    var hasPlotStyle: Bool
    var hasAxisLock: Bool
    var offsetCount: Int
}

enum PlotViewListing {
    static func rows(_ project: Project) -> [PlotViewRow] {
        let entryIDs = Set(project.entries.map(\.id))
        let active = project.activePlotViewID
        return project.plotViews.enumerated().compactMap { index, listed in
            guard let view = project.plotView(listed.id) else { return nil }
            let hidden = view.hiddenEntryIDs.filter(entryIDs.contains).count
            return PlotViewRow(
                index: index + 1, id: view.id, name: view.name, isActive: view.id == active,
                arrangement: view.arrangement.rawValue, shownCount: project.entries.count - hidden, hiddenCount: hidden,
                hasPlotStyle: view.plotStyle != nil, hasAxisLock: view.axisLock != nil,
                offsetCount: (view.displayOffsets ?? [:]).keys.filter { UUID(uuidString: $0).map(entryIDs.contains) ?? false }.count
            )
        }
    }

    static func emit(_ project: Project, projectName: String, output: OutputOptions, context: CLIContext) throws {
        let rows = rows(project)
        let table = TextTable(
            title: "\(projectName): plot views",
            header: ["#", "View", "Layout", "Shown", "Hidden", "Style", "Lock", "Offsets", "On screen"],
            numericColumns: [0, 3, 4, 7],
            rows: rows.map { row in
                [String(row.index), row.name, row.arrangement, String(row.shownCount), String(row.hiddenCount),
                 row.hasPlotStyle ? "yes" : "", row.hasAxisLock ? "yes" : "", String(row.offsetCount),
                 row.isActive ? "yes" : ""]
            }
        )
        try output.emit(rows, tables: [table], in: context)
    }

    /// The view `reference` names, or an error listing how to find them.
    static func viewID(_ reference: String, in project: Project, projectName: String) throws -> UUID {
        guard let id = project.plotViewID(matching: reference) else {
            throw CLIError("\(projectName) has no plot view \"\(reference)\". Run `spectrumkit project views list \(projectName)` to see them.")
        }
        return id
    }
}

struct ProjectViewsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "views",
        abstract: "List, add, remove and rename the project's plot views (the app's tabs over the plot).",
        discussion: """
        A view is referred to by its place in the tabs (1, 2 …), its id or its name. \
        A project with one view stores none; adding a second stores both and saves \
        the project as format 4. `spectrumkit figure --view` draws a view.
        """,
        subcommands: [
            ProjectViewsListCommand.self, ProjectViewsAddCommand.self,
            ProjectViewsRemoveCommand.self, ProjectViewsRenameCommand.self,
        ]
    )
}

struct ProjectViewsListCommand: ContextCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List the plot views; the one the app shows is marked.")

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        try PlotViewListing.emit(try ProjectStore.read(url), projectName: url.lastPathComponent, output: output, context: context)
    }
}

struct ProjectViewsAddCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Add a plot view, as View > New View or Duplicate View does, and make it the one shown.",
        discussion: """
        A new view shows every spectrum in Overlay at all data, with the default \
        shape, cards and style and no axis lock or offsets. --duplicate copies a view \
        instead, placing the copy after it.
        """
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "Name of the new view. Default: View N, or \"<name> copy\" with --duplicate.")
    var name: String?

    @Option(help: "Copy this view (place, id or name) instead of starting clean.")
    var duplicate: String?

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        if let name, PlotViewSpec.storableName(name) == nil { throw CLIError("--name cannot be blank.") }
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        if let duplicate {
            let source = try PlotViewListing.viewID(duplicate, in: loaded, projectName: url.lastPathComponent)
            loaded.duplicatePlotView(source, named: name)
        } else {
            loaded.addPlotView(named: name)
        }
        try ProjectStore.write(loaded, to: url)
        try PlotViewListing.emit(loaded, projectName: url.lastPathComponent, output: output, context: context)
    }
}

struct ProjectViewsRemoveCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "remove",
        abstract: "Remove a plot view, as View > Close View does. The last view stays.",
        discussion: """
        Removing the view shown makes the one after it shown (the one before, for the \
        last). When one view is left the project stores no views again, and a project \
        that holds nothing else of format 4 saves as format 3.
        """
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Argument(help: "The view: its place in the tabs (1, 2 …), id or name.")
    var view: String

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let id = try PlotViewListing.viewID(view, in: loaded, projectName: url.lastPathComponent)
        guard loaded.plotViews.count > 1 else { throw CLIError("\(url.lastPathComponent) has one plot view; it cannot be removed.") }
        loaded.removePlotView(id)
        try ProjectStore.write(loaded, to: url)
        try PlotViewListing.emit(loaded, projectName: url.lastPathComponent, output: output, context: context)
    }
}

struct ProjectViewsRenameCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "rename",
        abstract: "Rename a plot view, as Rename on its tab does.",
        discussion: "A project's only view is not stored, so it keeps no name; add a second view first."
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Argument(help: "The view: its place in the tabs (1, 2 …), id or name.")
    var view: String

    @Argument(help: "The new name.")
    var name: String

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        guard PlotViewSpec.storableName(name) != nil else { throw CLIError("The name cannot be blank.") }
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let id = try PlotViewListing.viewID(view, in: loaded, projectName: url.lastPathComponent)
        guard loaded.plotViews.count > 1 else {
            throw CLIError("\(url.lastPathComponent) has one plot view, which keeps no name. Add a view with `project views add` first.")
        }
        if loaded.renamePlotView(id, to: name) { try ProjectStore.write(loaded, to: url) }
        try PlotViewListing.emit(loaded, projectName: url.lastPathComponent, output: output, context: context)
    }
}
