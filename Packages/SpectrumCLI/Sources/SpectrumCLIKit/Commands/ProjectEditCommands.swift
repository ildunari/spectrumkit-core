import ArgumentParser
import Foundation
import SpectrumCore

// The project edits the app makes from its sidebar and processing history, and the
// export sheet's tables of a project's saved results.

/// A history step picked by its 1-based number, as `project list --entry` numbers them.
private func step(_ number: Int?, of entry: SpectrumEntry) throws -> ProcessingStep {
    let history = entry.history
    guard !history.isEmpty else { throw CLIError("\(entry.name) has no processing steps.") }
    let number = number ?? history.count
    guard (1...history.count).contains(number) else {
        throw CLIError("\(entry.name) has \(history.count) step(s); there is no step \(number).")
    }
    return history[number - 1]
}

/// Saves an edited history after checking it still replays: no Combine step may make
/// the entry use itself, and every enabled step must run. `checking` names a step to
/// check as if it were on, so an edit to a step that is off is validated too.
private func saveHistoryEdit(
    _ project: Project, before: Project, entry: SpectrumEntry, checking stepID: UUID? = nil,
    url: URL, output: OutputOptions, context: CLIContext
) throws {
    var probe = project
    if let stepID, let index = probe.entries.firstIndex(where: { $0.id == entry.id }) {
        probe.entries[index].setStepEnabled(id: stepID, true)
    }
    // Each operand the edit adds is checked on its own, so a new loop is refused even
    // when the entry already sits in another one.
    let graph = probe.dependencies
    let added = graph.operands(of: entry.id).filter { !before.dependencies.operands(of: entry.id).contains($0) }
    if added.contains(where: { graph.wouldCycle(entry.id, using: $0) }) {
        throw CLIError("Spectrum \"\(entry.name)\" would depend on itself through its arithmetic steps; nothing was saved.")
    }
    if let stepID {
        let probed: ProjectReplay
        do {
            probed = try ProjectReplay(probe, entries: [entry.id])
        } catch {
            throw CLIError("\(entry.name): the edited step would not run (\(ErrorMessages.describe(error))); nothing was saved.")
        }
        // Replay skips a Combine step whose operand cannot be processed instead of throwing.
        if probed.skippedSteps[entry.id]?.contains(stepID) == true {
            throw CLIError("\(entry.name): the edited step would be skipped because a spectrum it uses cannot be processed; nothing was saved.")
        }
    }
    let replay = try ProjectReplay(project, entries: [entry.id])
    replay.warn(in: context)
    try ProjectStore.write(project, to: url)
    try ProjectListCommand.emit(project, url: url, entry: entry.id.uuidString, output: output, context: context)
}

struct ProjectStepOnCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "enable-step",
        abstract: "Turn a processing step back on (the last one by default), as the app's Turn On Step does."
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The spectrum, by name or id.")
    var entry: String

    @Option(help: "1-based step number. Default: the last step.")
    var step: Int?

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        try ProjectStepToggle.run(project: project, entry: entry, step: step, isEnabled: true, output: output, context: context)
    }
}

struct ProjectStepOffCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "disable-step",
        abstract: "Turn a processing step off without removing it (the last one by default), as the app's Turn Off Step does.",
        discussion: "A step that is off stays in the history but is skipped when the spectrum is processed."
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The spectrum, by name or id.")
    var entry: String

    @Option(help: "1-based step number. Default: the last step.")
    var step: Int?

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        try ProjectStepToggle.run(project: project, entry: entry, step: step, isEnabled: false, output: output, context: context)
    }
}

enum ProjectStepToggle {
    static func run(project path: String, entry reference: String, step number: Int?, isEnabled: Bool, output: OutputOptions, context: CLIContext) throws {
        let url = context.url(for: path)
        let before = try ProjectStore.read(url)
        let target = try ProjectStore.entry(reference, in: before, projectName: url.lastPathComponent)
        let chosen = try step(number, of: target)
        guard chosen.isEnabled != isEnabled else {
            context.warn("That step of \(target.name) is already \(isEnabled ? "on" : "off").")
            try ProjectListCommand.emit(before, url: url, entry: target.id.uuidString, output: output, context: context)
            return
        }
        var project = before
        guard let index = project.entries.firstIndex(where: { $0.id == target.id }) else { return }
        project.entries[index].setStepEnabled(id: chosen.id, isEnabled)
        try saveHistoryEdit(project, before: before, entry: target, url: url, output: output, context: context)
    }
}

struct ProjectEditStepCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "edit-step",
        abstract: "Change a processing step's settings in place (the last step by default), as the app's Edit… does.",
        discussion: """
        Each --set key=value replaces one field of the step's parameters, named as in \
        project.json (`project list --entry` prints them). The step keeps its place, \
        kind, id and on/off state. Values are read as JSON where they can be (numbers, \
        true/false, lists like [1800,1500]) and as text otherwise. Example: \
        spectrumkit project edit-step Lab.spectrumkit --entry "PLGA film" --step 2 --set lambda=1e5
        """
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The spectrum, by name or id.")
    var entry: String

    @Option(help: "1-based step number. Default: the last step.")
    var step: Int?

    @Option(name: .customLong("set"), help: "A parameter to change, key=value (repeatable).")
    var changes: [String] = []

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        guard !changes.isEmpty else { throw CLIError("Give at least one --set key=value.") }
        let url = context.url(for: project)
        let before = try ProjectStore.read(url)
        let target = try ProjectStore.entry(entry, in: before, projectName: url.lastPathComponent)
        let original = try SpectrumCLIKit.step(step, of: target)
        let edited = try Self.apply(changes, to: original)
        var project = before
        guard let index = project.entries.firstIndex(where: { $0.id == target.id }) else { return }
        project.entries[index].replaceStep(edited)
        try saveHistoryEdit(project, before: before, entry: target, checking: edited.id, url: url, output: output, context: context)
    }

    /// The step with `changes` merged into its parameters, read back through the
    /// same decoder as project.json so an invalid value is refused.
    static func apply(_ changes: [String], to step: ProcessingStep) throws -> ProcessingStep {
        let encoded = try JSONOutput.encoder(pretty: false).encode(step)
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            throw CLIError("The step could not be read.")
        }
        let current = object["parameters"] as? [String: Any] ?? [:]
        var parameters = current
        var setKeys: [String] = []
        for change in changes {
            guard let equals = change.firstIndex(of: "="), equals != change.startIndex else {
                throw CLIError("--set \"\(change)\" should look like key=value, for example lambda=1e5.")
            }
            let key = String(change[..<equals])
            let text = String(change[change.index(after: equals)...])
            // null clears an optional setting the step has.
            let newValue = value(text)
            if newValue is NSNull, current[key] == nil {
                throw unknownKey(key, of: step, current: current)
            }
            parameters[key] = newValue is NSNull ? nil : newValue
            if !(newValue is NSNull) { setKeys.append(key) }
        }
        object["parameters"] = parameters
        do {
            let data = try JSONSerialization.data(withJSONObject: object)
            let decoded = try JSONOutput.decoder().decode(ProcessingStep.self, from: data)
            guard decoded.kind == step.kind else { throw CLIError("The edit changed the step's kind.") }
            // An optional setting the step leaves unset is not in its JSON, so keys are
            // checked against what the decoded step writes back: a key the step type
            // does not know is dropped by the decoder and would be ignored silently.
            let reencoded = try JSONSerialization.jsonObject(with: JSONOutput.encoder(pretty: false).encode(decoded)) as? [String: Any]
            let written = reencoded?["parameters"] as? [String: Any] ?? [:]
            if let key = setKeys.first(where: { written[$0] == nil }) {
                throw unknownKey(key, of: step, current: current)
            }
            return decoded
        } catch let error as CLIError {
            throw error
        } catch let DecodingError.dataCorrupted(context) {
            let field = context.codingPath.last?.stringValue ?? "a parameter"
            throw CLIError("\(field) is not valid for a \(step.kind.rawValue) step: \(context.debugDescription)")
        } catch let DecodingError.typeMismatch(_, context) {
            let field = context.codingPath.last?.stringValue ?? "a parameter"
            throw CLIError("\(field) has the wrong type for a \(step.kind.rawValue) step: \(context.debugDescription)")
        } catch {
            throw CLIError("The edited \(step.kind.rawValue) step is not valid: \(error).")
        }
    }

    private static func unknownKey(_ key: String, of step: ProcessingStep, current: [String: Any]) -> CLIError {
        let known = current.keys.sorted().joined(separator: ", ")
        return CLIError("A \(step.kind.rawValue) step has no parameter \"\(key)\" (or it does not apply with these settings). Its current parameters: \(known.isEmpty ? "none" : known); docs/data-model.md lists the optional ones.")
    }

    /// JSON when the text is a JSON value (numbers, booleans, lists, objects), text otherwise.
    static func value(_ text: String) -> Any {
        if let number = Double(text), number.isFinite { return number }
        if let data = text.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            return json
        }
        return text
    }
}

struct ProjectFlagCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "flag",
        abstract: "Flag a spectrum, or clear its flag with --off, as the app's sidebar Flag does."
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The spectrum, by name or id (repeatable).")
    var entry: [String]

    @Flag(help: "Clear the flag instead.")
    var off = false

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        guard !entry.isEmpty else { throw CLIError("Give the spectrum to flag with --entry.") }
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let targets = try ProjectStore.select(entry, in: loaded, projectName: url.lastPathComponent)
        for target in targets {
            guard let index = loaded.entries.firstIndex(where: { $0.id == target.id }) else { continue }
            loaded.entries[index].isFlagged = !off
        }
        try ProjectStore.write(loaded, to: url)
        try ProjectListCommand.emit(loaded, url: url, entry: nil, output: output, context: context)
    }
}

struct ProjectTagCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "tag",
        abstract: "Add a tag to spectra, or remove it with --remove, as the app's sidebar Tags menu does."
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Argument(help: "The tag. Case and accents are ignored when matching an existing tag.")
    var tag: String

    @Option(help: "The spectrum, by name or id (repeatable).")
    var entry: [String]

    @Flag(help: "Remove the tag instead.")
    var remove = false

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        guard !entry.isEmpty else { throw CLIError("Give the spectra to tag with --entry.") }
        guard !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CLIError("The tag is empty.") }
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let targets = try ProjectStore.select(entry, in: loaded, projectName: url.lastPathComponent)
        loaded.setTag(tag, on: Set(targets.map(\.id)), present: !remove)
        try ProjectStore.write(loaded, to: url)
        try ProjectListCommand.emit(loaded, url: url, entry: nil, output: output, context: context)
    }
}

struct ProjectExportCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Export a project's saved peak lists, fits or band labels as the app's export sheet writes them.",
        discussion: """
        Uses the results saved in the project (by the app, or by --save on the command \
        line) instead of computing new ones: the latest peak list and fit of each \
        spectrum, and every band label. A result made before the spectrum's latest \
        processing change is marked "no" in the table's Up to date column. \
        --what peaks, fits (one row per component), curves (the data, fit, baseline, \
        each component and the residual at every point; one fitted spectrum, picked \
        with --entry when there are several) or labels (the band report). CSV by \
        default; -f tsv for tabs, -f xlsx for an Excel workbook.
        """
    )

    enum What: String, ExpressibleByArgument, CaseIterable {
        case peaks, fits, curves, labels
    }

    /// The export sheet's table formats; JSON of the saved results is what
    /// `project list --entry` prints.
    enum TableFormat: String, ExpressibleByArgument, CaseIterable {
        case csv, tsv, xlsx

        var file: TableFileFormat {
            switch self {
            case .csv: .csv
            case .tsv: .tsv
            case .xlsx: .xlsx
            }
        }
    }

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "peaks, fits, curves or labels.")
    var what: What

    @Option(name: .customLong("entry"), help: "Only these spectra, by name or id (repeatable). Default: all.")
    var entries: [String] = []

    @Option(name: .shortAndLong, help: "csv, tsv or xlsx (an Excel workbook).")
    var format: TableFormat = .csv

    @Option(name: .shortAndLong, help: "Write to this file instead of standard output.")
    var output: String?

    /// Writes a table in the chosen format; XLSX puts it on a sheet named `sheetName`.
    private func emit(_ sheetName: String, in context: CLIContext, _ table: (DelimitedFormat) -> String) throws {
        let data = try format.file.data(sheetName: sheetName, table)
        if let output, output != "-" {
            try FileWriting.write(data, to: context.url(for: output))
        } else {
            context.write(data)
        }
    }

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        let loaded = try ProjectStore.read(url)
        let name = url.lastPathComponent
        let selected = try ProjectStore.select(entries, in: loaded, projectName: name)
        // A result is labelled with the units saved with it. Results saved before units
        // were recorded take the processed spectrum's units, which are right while the
        // result is up to date (a %T import converted to absorbance reports absorbance).
        // Only the spectra that have the saved result are replayed, one at a time, so a
        // spectrum whose history fails elsewhere in the project does not stop the export.
        var replayed: [UUID: Spectrum] = [:]
        var failed: Set<UUID> = []
        if what != .labels {
            let withResults = selected.filter { entry in
                what == .peaks
                    ? loaded.peakLists.contains { $0.entryID == entry.id && !$0.peaks.isEmpty }
                    : loaded.fitResults.contains { $0.entryID == entry.id && !$0.components.isEmpty }
            }
            for entry in withResults {
                do {
                    let replay = try ProjectReplay(loaded, entries: [entry.id])
                    replay.warn(in: context)
                    replayed[entry.id] = replay.spectra[entry.id]
                    // A skipped step leaves the spectrum only partly processed.
                    if replay.incomplete.contains(entry.id) { failed.insert(entry.id) }
                } catch {
                    failed.insert(entry.id)
                    context.warn("\(entry.name) could not be processed (\(ErrorMessages.describe(error))); its units are shown as imported.")
                }
            }
        }
        func processed(_ entry: SpectrumEntry) -> Spectrum { replayed[entry.id] ?? entry.spectrum }
        var unrecorded: [String] = []
        func units(saved x: XUnit?, _ y: YUnit?, stale: Bool, of entry: SpectrumEntry) -> (XUnit, YUnit) {
            let spectrum = processed(entry)
            if stale, x == nil || y == nil { unrecorded.append(entry.name) }
            return (x ?? spectrum.xUnit, y ?? spectrum.yUnit)
        }
        defer {
            if !unrecorded.isEmpty {
                context.warn("Out-of-date results saved by an older SpectrumKit have no recorded units, so they are labelled with today's processed units: \(unrecorded.joined(separator: ", ")). Save them again to fix this.")
            }
        }
        switch what {
        case .peaks:
            let sources = selected.compactMap { entry -> PeakTableExport.Source? in
                guard let list = loaded.peakLists.last(where: { $0.entryID == entry.id }), !list.peaks.isEmpty else { return nil }
                let stale = list.isStale(in: loaded)
                let (x, y) = units(saved: list.xUnit, list.yUnit, stale: stale, of: entry)
                return PeakTableExport.Source(spectrumName: entry.name, xUnit: x, yUnit: y, peaks: list.peaks, isStale: stale)
            }
            guard !sources.isEmpty else { throw CLIError("\(name) has no saved peak lists for these spectra. Save some with `spectrumkit peaks --save`.") }
            try emit("Peaks", in: context) { PeakTableExport.table(sources, format: $0) }
        case .fits, .curves:
            let fits = selected.compactMap { entry -> (SpectrumEntry, FitTableExport.Source)? in
                guard let fit = loaded.fitResults.last(where: { $0.entryID == entry.id }), !fit.components.isEmpty else { return nil }
                // Standard errors are not saved with a fit, so the table leaves them empty.
                let stale = fit.isStale(in: loaded)
                let (x, y) = units(saved: fit.xUnit, fit.yUnit, stale: stale, of: entry)
                return (entry, FitTableExport.Source(
                    spectrumName: entry.name, xUnit: x, yUnit: y, result: fit, uncertainties: [:], isStale: stale
                ))
            }
            guard !fits.isEmpty else { throw CLIError("\(name) has no saved fits for these spectra. Save one with `spectrumkit fit --save`.") }
            if what == .fits {
                try emit("Fit components", in: context) { FitTableExport.componentTable(fits.map(\.1), format: $0) }
                return
            }
            guard fits.count == 1, let (entry, source) = fits.first else {
                throw CLIError("\(fits.count) spectra have saved fits (\(fits.map(\.0.name).joined(separator: ", "))); pick one with --entry for its curves.")
            }
            // The imported data is not what the fit was made on, so its residual would be wrong.
            guard !failed.contains(entry.id) else {
                throw CLIError("\(entry.name) could not be processed, so its fit curves cannot be drawn on it. Fix or turn off the failing step first.")
            }
            // An out-of-date fit from an older SpectrumKit may be in other units than
            // the spectrum is now, and nothing says which.
            if source.isStale, source.result.xUnit == nil || source.result.yUnit == nil {
                throw CLIError("The fit of \(entry.name) is out of date and was saved by an older SpectrumKit without its units, so its curves cannot be drawn safely. Fit it again.")
            }
            if source.isStale { context.warn("The fit of \(entry.name) was made before its latest processing change.") }
            // The curves sit on the spectrum as processed now, as in the app.
            let spectrum = processed(entry)
            guard source.xUnit == spectrum.xUnit, source.yUnit == spectrum.yUnit else {
                throw CLIError("The fit of \(entry.name) was made in \(source.xUnit.rawValue) and \(source.yUnit.rawValue), but the spectrum is now processed to \(spectrum.xUnit.rawValue) and \(spectrum.yUnit.rawValue), so its curves cannot be drawn on it. Fit it again.")
            }
            let points = zip(spectrum.xValues, spectrum.yValues).filter { source.result.range.contains($0.0) }
            try emit("Fit curves", in: context) { FitTableExport.curveTable(source, xValues: points.map(\.0), data: points.map(\.1), format: $0) }
        case .labels:
            let assignments = entries.isEmpty
                ? loaded.assignments
                : loaded.assignments.filter { assignment in selected.contains { $0.owns(assignment) } }
            guard !assignments.isEmpty else { throw CLIError("\(name) has no saved band labels for these spectra. Save some with `spectrumkit bands match --save`.") }
            try emit("Band labels", in: context) { BandReportExport.table(assignments, spectrumNames: loaded.assignmentSpectrumNames, format: $0) }
        }
    }
}

struct ProjectPlotShapeCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "plot-shape",
        abstract: "Show or set the plot's on-screen shape, as the app's bottom bar lock and shape menu do.",
        discussion: """
        Locked, the plot's axes box keeps the chosen ratio; unlocked, the plot fills \
        the window. With no option, prints the saved shape as JSON.
        """
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The ratio to lock the plot at: 4:3, 3:2, 16:9 or square. Locks the shape.")
    var aspect: FigureAspect?

    @Flag(help: "Keep the saved ratio and lock the plot to it.")
    var lock = false

    @Flag(help: "Let the plot fill the window.")
    var unlock = false

    @Flag(help: "Indent the JSON output.")
    var pretty = false

    func execute(in context: CLIContext) throws {
        guard !(lock && unlock) else { throw CLIError("Give --lock or --unlock, not both.") }
        guard !(aspect != nil && unlock) else { throw CLIError("--aspect locks the plot; drop --unlock.") }
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        var shape = loaded.viewSettings.resolvedPlotShape
        if let aspect { shape = PlotShape(aspect: aspect, isLocked: true) }
        if lock { shape.isLocked = true }
        if unlock { shape.isLocked = false }
        if aspect != nil || lock || unlock {
            loaded.viewSettings.resolvedPlotShape = shape
            try ProjectStore.write(loaded, to: url)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        context.write(try encoder.encode(shape) + Data("\n".utf8))
    }
}

extension FigureAspect: @retroactive ExpressibleByArgument {}
