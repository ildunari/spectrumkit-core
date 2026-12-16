import ArgumentParser
import Foundation
import SpectrumCore

/// A `process` subcommand that builds one processing step from its options.
protocol StepCommand: ContextCommand {
    static var kind: ProcessingKind { get }
    var target: StepTargetOptions { get }
    /// Other spectra the step combines with: file paths, or entry names in the input project.
    var operandReferences: [String] { get }
    /// Whether project spectra named in `operandReferences` are left out of the
    /// spectra the step goes to (align: the reference is what the others move onto).
    var skipsOperandTargets: Bool { get }
    /// Whether an operand file may hold more than one spectrum (true for multi-operand
    /// steps like average/median, merge and MSC; false for single-reference steps).
    var allowsMultipleSpectraPerOperand: Bool { get }
    /// The step's settings; `operandIDs` are the ids given to `operandReferences`.
    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters
    /// The step's settings for one spectrum (as processed so far). Steps whose
    /// settings come from the data, such as `cut --auto`, override this.
    func parameters(operandIDs: [UUID], for spectrum: Spectrum) throws -> ProcessingParameters
}

extension StepCommand {
    var operandReferences: [String] { [] }
    var skipsOperandTargets: Bool { false }
    var allowsMultipleSpectraPerOperand: Bool { false }

    func parameters(operandIDs: [UUID], for spectrum: Spectrum) throws -> ProcessingParameters {
        try parameters(operandIDs: operandIDs)
    }

    func execute(in context: CLIContext) throws {
        try StepRunner.run(
            target: target,
            operandReferences: operandReferences,
            skipsOperandTargets: skipsOperandTargets,
            allowsMultipleSpectraPerOperand: allowsMultipleSpectraPerOperand,
            context: context
        ) { ids, spectrum in
            [ProcessingStep(parameters: try parameters(operandIDs: ids, for: spectrum))]
        }
    }
}

/// Inputs, output and `--in-place`, shared by every step.
struct StepTargetOptions: ParsableArguments {
    @OptionGroup var input: InputOptions

    @Flag(name: .customLong("in-place"), help: "Add the step to the history of the selected spectra in the input project and save it.")
    var inPlace = false

    @OptionGroup var output: OutputOptions
}

enum StepRunner {
    /// Loads the inputs, resolves operands, applies the steps and prints the result.
    /// `entryOperandIDs` are project entries the steps already name as operands
    /// (Combine steps read from JSON); they are replayed like `operandReferences`.
    /// With `skipsOperandTargets`, project spectra used as operands do not get the steps.
    /// `skippedEntryIDs` are further project entries that do not get them.
    static func run(
        target: StepTargetOptions,
        operandReferences: [String],
        entryOperandIDs: [UUID] = [],
        skipsOperandTargets: Bool = false,
        allowsMultipleSpectraPerOperand: Bool = false,
        skippedEntryIDs: [UUID] = [],
        context: CLIContext,
        makeSteps: ([UUID], Spectrum) throws -> [ProcessingStep]
    ) throws {
        var set = try target.input.load(in: context)
        if target.inPlace {
            guard set.files.isEmpty, !set.projects.isEmpty else {
                throw CLIError("--in-place needs .spectrumkit project inputs only; files have no history to save into.")
            }
        }

        // Operands: entries of the (first) input project by name or id, else files.
        var operandIDs: [UUID] = []
        var operands: [UUID: Spectrum] = [:]
        var operandNames: [UUID: String] = [:]
        var operandOrigins: [UUID: String] = [:]
        let entryOperandIDs = entryOperandIDs.filter { id in
            set.projects.contains { $0.project.entries.contains { $0.id == id } }
        }
        // Operands are entries of one project, so steps naming them (given here or
        // stored in step JSON) cannot be saved into another; refuse before any
        // project is written.
        if target.inPlace, set.projects.count > 1, !operandReferences.isEmpty || !entryOperandIDs.isEmpty {
            throw CLIError("With --in-place and an operand or reference, give one project; its spectra are not in the others.")
        }
        for reference in operandReferences {
            if let loaded = set.projects.first,
               let entry = try ProjectStore.findEntry(reference, in: loaded.project, projectName: loaded.name) {
                operandIDs.append(entry.id)
                operandNames[entry.id] = entry.name
                operandOrigins[entry.id] = "Project entry"
                continue
            }
            guard !target.inPlace else {
                throw CLIError("With --in-place, operands must be spectra in the project; \"\(reference)\" is not one.")
            }
            let others = try InputSet.load([reference], entries: [], options: target.input.importOptions, context: context)
            if !allowsMultipleSpectraPerOperand, others.items.count != 1 {
                throw CLIError("\"\(reference)\" holds \(others.items.count) spectra; this command expects one spectrum per operand file.")
            }
            for item in others.items {
                let id = UUID()
                operandIDs.append(id)
                operands[id] = item.spectrum
                operandNames[id] = item.name
                operandOrigins[id] = item.source?.file ?? reference
            }
        }
        let skippedIDs = (skipsOperandTargets ? operandIDs : []) + skippedEntryIDs
        if !skippedIDs.isEmpty {
            let kept = set.items.filter { item in !(item.entryID.map(skippedIDs.contains) ?? false) }
            guard !kept.isEmpty else {
                throw CLIError("The only spectrum selected is the reference; select the spectra to move onto it.")
            }
            set.items = kept
        }
        for loaded in set.projects {
            let used = operandIDs + entryOperandIDs
            let replay = try ProjectReplay(loaded.project, entries: used)
            if let broken = used.first(where: replay.incomplete.contains) {
                let name = loaded.project.entries.first { $0.id == broken }?.name ?? broken.uuidString
                throw CLIError("\"\(name)\" has a Combine step that cannot run, so it cannot be used here.")
            }
            for (id, spectrum) in replay.spectra where operands[id] == nil {
                operands[id] = spectrum
                if operandNames[id] == nil, let entry = loaded.project.entry(id: id) {
                    operandNames[id] = entry.name
                    operandOrigins[id] = "Project entry"
                }
            }
        }

        let applier = ProcessingStepApplier()

        if target.inPlace {
            for index in set.projects.indices {
                var project = set.projects[index].project
                let selected = Set(set.items.filter { $0.projectIndex == index }.compactMap(\.entryID))
                let current = try ProjectReplay(project, entries: Array(selected)).spectra
                // The operands of the Combine steps added to each entry.
                var added: [UUID: [UUID]] = [:]
                for entryIndex in project.entries.indices where selected.contains(project.entries[entryIndex].id) {
                    let id = project.entries[entryIndex].id
                    guard var working = current[id] else { continue }
                    for step in try makeSteps(operandIDs, working) {
                        project.entries[entryIndex].appendStep(step)
                        guard step.isEnabled else { continue }
                        for warning in step.parameters.warnings(on: working, operands: operands) {
                            context.warn("\(project.entries[entryIndex].name): \(warning)")
                        }
                        added[id, default: []] += step.parameters.operandEntryIDs
                        if let next = try? applier.apply(step, to: working, operands: operands) {
                            working = next
                        }
                    }
                }
                // A new Combine step must not make an entry use itself; replaying would skip it.
                let graph = project.dependencies
                if let entry = project.entries.first(where: { entry in
                    added[entry.id, default: []].contains { graph.wouldCycle(entry.id, using: $0) }
                }) {
                    throw CLIError("Spectrum \"\(entry.name)\" would depend on itself through its arithmetic steps.")
                }
                // Replaying the saved histories checks the new steps run before saving.
                let replay = try ProjectReplay(project, entries: Array(selected))
                let processed = replay.spectra
                try ProjectStore.write(project, to: set.projects[index].url)
                set.projects[index].project = project
                for itemIndex in set.items.indices where set.items[itemIndex].projectIndex == index {
                    guard let id = set.items[itemIndex].entryID,
                          let entry = project.entries.first(where: { $0.id == id }) else { continue }
                    set.items[itemIndex].spectrum = processed[id] ?? set.items[itemIndex].spectrum
                    set.items[itemIndex].history = replay.appliedHistory(of: entry)
                    set.items[itemIndex].initialXUnit = entry.spectrum.xUnit
                    set.items[itemIndex].initialYUnit = entry.spectrum.yUnit
                    // What the new history combines with, as `Inputs` carries it on load.
                    set.items[itemIndex].references = replay.carriedReferences(of: entry, in: project)
                    set.items[itemIndex].replicates = replay.replicates(of: entry)
                }
            }
        } else {
            for index in set.items.indices {
                if set.items[index].initialXUnit == nil && set.items[index].history.isEmpty {
                    set.items[index].initialXUnit = set.items[index].spectrum.xUnit
                }
                if set.items[index].initialYUnit == nil && set.items[index].history.isEmpty {
                    set.items[index].initialYUnit = set.items[index].spectrum.yUnit
                }
                if set.items[index].recordedAlgorithmVersions == nil {
                    set.items[index].recordedAlgorithmVersions = QuantifyPreprocessing.contract(set.items[index]).stepAlgorithmVersions
                }
                var stepOperands = operands
                for carried in set.items[index].references where stepOperands[carried.id] == nil {
                    stepOperands[carried.id] = carried.spectrum
                }
                for step in try makeSteps(operandIDs, set.items[index].spectrum) where step.isEnabled {
                    let name = set.items[index].name
                    let enteringYUnit = set.items[index].spectrum.yUnit
                    let enteringXUnit = set.items[index].spectrum.xUnit
                    for warning in step.parameters.warnings(on: set.items[index].spectrum, operands: stepOperands) {
                        context.warn("\(name): \(warning)")
                    }
                    do {
                        set.items[index].spectrum = try applier.apply(step, to: set.items[index].spectrum, operands: stepOperands)
                    } catch {
                        throw CLIError("\(name): \(ErrorMessages.describe(error))")
                    }
                    set.items[index].history.append(step)
                    set.items[index].recordedAlgorithmVersions?.append(
                        ProcessingStep.algorithmVersion(for: step, inputYUnit: enteringYUnit, inputXUnit: enteringXUnit)
                    )
                    for id in step.parameters.operandEntryIDs
                    where !set.items[index].references.contains(where: { $0.id == id }) {
                        if let operand = stepOperands[id] {
                            let refName = set.items[index].references.freeName(operandNames[id] ?? operand.name)
                            set.items[index].references.append(
                                RecipeReference(id: id, name: refName, spectrum: operand, origin: operandOrigins[id])
                            )
                        }
                    }
                }
            }
        }
        try target.output.emitSpectra(set.items, in: context)
    }
}
