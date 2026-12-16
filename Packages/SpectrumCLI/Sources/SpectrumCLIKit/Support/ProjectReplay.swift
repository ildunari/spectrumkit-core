import Foundation
import SpectrumCore

/// A project's processed spectra: each entry's history replayed, with the processed
/// spectra of the entries its Combine (arithmetic) steps use as operands.
///
/// Combine dependencies come from the project's graph (`EntryDependencies`), as in
/// the app's replay, so one broken entry does not stop the others:
/// - A Combine step whose operand depends on the entry (a cycle) is skipped on every
///   entry in the cycle.
/// - A Combine step whose operand had a step skipped is skipped too, rather than
///   using a partial operand.
/// Each skip is listed in `skipped`. Any other failing step is an error, as before.
/// Only the entries asked for, and those they use, are replayed.
struct ProjectReplay {
    /// Processed spectra by entry id: the entries asked for and those they use.
    let spectra: [UUID: Spectrum]
    /// One line per skipped step, in the order found.
    let skipped: [String]
    /// Entries with a skipped step, their own or through an operand.
    let incomplete: Set<UUID>
    /// Ids of each entry's skipped steps.
    let skippedSteps: [UUID: Set<UUID>]
    /// Ordered coordinate changes of successful steps, for saved note positions.
    let xTransforms: [UUID: XCoordinateTransform]

    /// Replays `ids` (every entry when nil). Ids not in the project are ignored.
    init(_ project: Project, entries ids: [UUID]? = nil) throws {
        let entries = Dictionary(project.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let graph = project.dependencies
        let applier = ProcessingStepApplier()
        var spectra: [UUID: Spectrum] = [:]
        var skipped: [String] = []
        var incomplete: Set<UUID> = []
        var skippedSteps: [UUID: Set<UUID>] = [:]
        var xTransforms: [UUID: XCoordinateTransform] = [:]

        func process(_ id: UUID) throws -> Spectrum {
            if let spectrum = spectra[id] { return spectrum }
            guard let entry = entries[id] else { throw ProcessingError.missingOperand(id) }
            var current = entry.spectrum
            var xTransform = XCoordinateTransform(sourceUnit: entry.spectrum.xUnit)
            for (index, step) in entry.history.enumerated() where step.isEnabled {
                var operands: [UUID: Spectrum] = [:]
                if !step.parameters.operandEntryIDs.isEmpty {
                    var problem: String?
                    for operand in step.parameters.operandEntryIDs {
                        // The graph rules out cycles, so this recursion terminates.
                        if graph.wouldCycle(id, using: operand) {
                            problem = "it uses a spectrum that depends on this one"
                            break
                        }
                        let spectrum = try process(operand)
                        if incomplete.contains(operand) {
                            problem = "\"\(entries[operand]?.name ?? operand.uuidString)\" has a step that was skipped"
                            break
                        }
                        operands[operand] = spectrum
                    }
                    if let problem {
                        skipped.append("\(entry.name): skipped step \(index + 1) (\(step.kind.rawValue)): \(problem).")
                        incomplete.insert(id)
                        skippedSteps[id, default: []].insert(step.id)
                        continue
                    }
                }
                let before = current
                current = try applier.apply(step, to: current, operands: operands)
                xTransform.record(step.parameters, before: before, after: current)
            }
            spectra[id] = current
            xTransforms[id] = xTransform
            return current
        }

        for id in ids ?? project.entries.map(\.id) where entries[id] != nil {
            _ = try process(id)
        }
        self.spectra = spectra
        self.skipped = skipped
        self.incomplete = incomplete
        self.skippedSteps = skippedSteps
        self.xTransforms = xTransforms
    }

    /// The steps that ran on `entry`: enabled and not skipped.
    func appliedHistory(of entry: SpectrumEntry) -> [ProcessingStep] {
        let skipped = skippedSteps[entry.id] ?? []
        return entry.history.filter { $0.isEnabled && !skipped.contains($0.id) }
    }

    /// Writes each skipped step to standard error.
    func warn(in context: CLIContext) {
        for line in skipped { context.warn(line) }
    }
}
