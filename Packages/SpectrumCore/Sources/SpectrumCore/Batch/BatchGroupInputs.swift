import Foundation

/// What a unit of a ``BatchGroupPlan`` was made from, kept with its result so the
/// table and the export say which spectra went into each row.
public struct BatchGroupSummary: Sendable, Hashable, Codable {
    /// The names of the spectra averaged; one name for a spectrum run on its own.
    public var members: [String]
    /// The names of the blanks subtracted; empty when none was.
    public var blanks: [String]

    public init(members: [String], blanks: [String] = []) {
        self.members = members
        self.blanks = blanks
    }
}

/// One unit of a ``BatchGroupPlan`` ready to run: the combined spectrum, and the
/// steps and references that made it, so the result can be saved with its history
/// like any other processing.
public struct BatchGroupInput: Sendable, Identifiable {
    public var unit: BatchGroupPlan.Unit
    /// The spectrum the recipe's steps run on: the average of the members with the
    /// blank subtracted. The first member as read when ``failure`` is set.
    public var spectrum: Spectrum
    /// The group steps as history: an Average (or Median) of the first member with
    /// the others, then a Subtract of the blank. They name ``references`` by id.
    public var steps: [ProcessingStep]
    /// The other replicates and the blank, as the steps name them.
    public var references: [RecipeReference]
    public var summary: BatchGroupSummary
    /// Why the unit could not be combined; the recipe is then not run on it.
    public var failure: String?

    public var id: UUID { unit.id }
}

extension BatchGroupPlan {
    /// Combines each unit's spectra. `spectra` and `names` are keyed by member id.
    /// Replicates are averaged first (the others interpolated onto the first one's
    /// x values over the range they share), then the blank is subtracted; several
    /// blanks are averaged into one. A unit that cannot be combined (units differ,
    /// no shared range, no blank found) carries the reason in
    /// ``BatchGroupInput/failure`` instead of stopping the batch.
    public func inputs(
        _ grouping: RecipeGrouping,
        spectra: [UUID: Spectrum],
        names: [UUID: String],
        applier: some StepApplier = ProcessingStepApplier()
    ) -> [BatchGroupInput] {
        // One averaged blank is shared by every unit that uses the same blanks.
        var blankReferences: [[UUID]: Result<RecipeReference, ProcessingError>] = [:]
        func blankReference(_ ids: [UUID]) -> Result<RecipeReference, ProcessingError> {
            if let made = blankReferences[ids] { return made }
            let made: Result<RecipeReference, ProcessingError>
            let found = ids.compactMap { spectra[$0] }
            if found.count != ids.count || found.isEmpty {
                made = .failure(.invalidParameter("a blank spectrum is missing"))
            } else if found.count == 1 {
                made = .success(RecipeReference(name: names[ids[0]] ?? found[0].name, spectrum: found[0], origin: "This batch's blank"))
            } else {
                do throws(ProcessingError) {
                    let mean = try Spectrum.average(of: found)
                    made = .success(RecipeReference(name: "Mean of \(found.count) blanks", spectrum: mean,
                                                    origin: ids.compactMap { names[$0] }.joined(separator: ", ")))
                } catch {
                    made = .failure(error)
                }
            }
            blankReferences[ids] = made
            return made
        }

        return units.compactMap { unit -> BatchGroupInput? in
            guard let first = unit.memberIDs.first.flatMap({ spectra[$0] }) else { return nil }
            let summary = BatchGroupSummary(
                members: unit.memberIDs.map { names[$0] ?? "" },
                blanks: unit.blankIDs.map { names[$0] ?? "" }
            )
            var input = BatchGroupInput(unit: unit, spectrum: first, steps: [], references: [], summary: summary, failure: nil)
            var steps: [ProcessingStep] = []
            var references: [RecipeReference] = []
            let others = unit.memberIDs.dropFirst()
            if !others.isEmpty {
                let made = others.compactMap { id in
                    spectra[id].map { RecipeReference(name: names[id] ?? $0.name, spectrum: $0, origin: "Replicate of \(unit.name)") }
                }
                guard made.count == others.count else {
                    input.failure = "a replicate spectrum is missing"
                    return input
                }
                references += made
                let method = grouping.replicates?.method ?? .mean
                // Replicates stay in stored units (co-adding %T is physically standard).
                steps.append(ProcessingStep(parameters: .arithmetic(ArithmeticParameters(operation: method.operation, operandEntryIDs: made.map(\.id)))))
            }
            if needsBlank {
                guard !unit.blankIDs.isEmpty else {
                    input.failure = "the recipe subtracts the batch's blank, and no blank was found among the spectra"
                    return input
                }
                switch blankReference(unit.blankIDs) {
                case let .success(reference):
                    references.append(reference)
                    let factor = grouping.blank?.factor ?? 1
                    // Builds a v2 subtract/scaledSubtract step so %T blank subtraction runs
                    // in absorbance and preserves strictly positive %T for downstream steps.
                    steps.append(ProcessingStep(parameters: .arithmetic(ArithmeticParameters(
                        operation: factor == 1 ? .subtract : .scaledSubtract, operandEntryIDs: [reference.id], factor: factor
                    ))))
                case let .failure(error):
                    input.failure = "the blanks could not be averaged: \(RecipeRunner.describe(error))"
                    return input
                }
            }
            let operands = Dictionary(references.map { ($0.id, $0.spectrum) }, uniquingKeysWith: { first, _ in first })
            do {
                var current = first
                for step in steps { current = try applier.apply(step, to: current, operands: operands) }
                // The combined spectrum carries the sample's name, like the result row.
                current.name = unit.name
                input.spectrum = current
                input.steps = steps
                input.references = references
            } catch {
                input.failure = RecipeRunner.describe(error)
            }
            return input
        }
    }
}
