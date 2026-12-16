import Foundation

/// Changes to a recipe for one spectrum in one batch run: a step skipped or run
/// with other settings, or an integration measured over another range. The recipe
/// itself does not change, and neither do the spectrum's original data; the
/// override is kept with that spectrum's result, shown in the batch table and
/// written to the results file, so a reader can see which numbers were not made
/// by the recipe as saved (roadmap "per-spectrum flags and overrides").
public struct RecipeOverride: Sendable, Hashable, Codable {
    /// One step's change.
    public struct StepChange: Sendable, Hashable, Codable {
        /// The recipe step, by ``ProcessingStep/id``.
        public var stepID: UUID
        /// Skip the step for this spectrum.
        public var isSkipped: Bool
        /// Run the step with these settings instead; must be the same kind of step.
        /// Ignored when ``isSkipped``.
        public var parameters: ProcessingStep?

        public init(stepID: UUID, isSkipped: Bool = false, parameters: ProcessingStep? = nil) {
            self.stepID = stepID
            self.isSkipped = isSkipped
            self.parameters = parameters
        }
    }

    /// One integration measured over another range.
    public struct RangeChange: Sendable, Hashable, Codable {
        /// The recipe integration, by ``RecipeIntegration/id``.
        public var integrationID: UUID
        public var range: ClosedRange<Double>

        public init(integrationID: UUID, range: ClosedRange<Double>) {
            self.integrationID = integrationID
            self.range = range
        }
    }

    public var steps: [StepChange]
    public var ranges: [RangeChange]
    /// Why, in the user's words ("bubble at 2350 in this one").
    public var note: String

    public init(steps: [StepChange] = [], ranges: [RangeChange] = [], note: String = "") {
        self.steps = steps
        self.ranges = ranges
        self.note = note
    }

    /// Nothing changed and nothing to say. A note on its own counts: it records
    /// that someone checked this spectrum.
    public var isEmpty: Bool { steps.isEmpty && ranges.isEmpty && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The recipe's enabled steps with this override applied, or a message saying
    /// why the override does not fit the recipe (a step it names is not in the
    /// recipe, or its new settings are for another kind of step).
    public func steps(of recipe: Recipe) -> Result<[ProcessingStep], OverrideMismatch> {
        let known = Set(recipe.steps.map(\.id))
        if let unknown = steps.first(where: { !known.contains($0.stepID) }) {
            return .failure(OverrideMismatch(message: "it changes a step the recipe does not have (\(unknown.stepID.uuidString.prefix(8)))"))
        }
        // New settings for a step the recipe has turned off would never run, so the
        // spectrum would be processed without the change the override asks for.
        let disabled = Set(recipe.steps.filter { !$0.isEnabled }.map(\.id))
        if let change = steps.first(where: { $0.parameters != nil && !$0.isSkipped && disabled.contains($0.stepID) }),
           let index = recipe.steps.firstIndex(where: { $0.id == change.stepID }) {
            return .failure(OverrideMismatch(message: "it changes the settings of step \(index + 1) (\(recipe.steps[index].kind.rawValue)), which the recipe has turned off"))
        }
        var result: [ProcessingStep] = []
        for step in recipe.activeSteps {
            guard let change = steps.first(where: { $0.stepID == step.id }) else {
                result.append(step)
                continue
            }
            if change.isSkipped { continue }
            guard let replacement = change.parameters else {
                result.append(step)
                continue
            }
            guard replacement.kind == step.kind else {
                return .failure(OverrideMismatch(message: "it gives \(step.kind.rawValue) settings of another kind (\(replacement.kind.rawValue))"))
            }
            guard Recipe.isReusable(replacement, references: recipe.references) else {
                return .failure(OverrideMismatch(message: "its \(step.kind.rawValue) settings use spectra the recipe does not carry"))
            }
            result.append(ProcessingStep(id: step.id, parameters: replacement.parameters, isEnabled: true, date: step.date))
        }
        return .success(result)
    }

    /// The recipe's integrations with this override's ranges.
    public func integrations(of recipe: Recipe) -> [RecipeIntegration] {
        recipe.analysis.integrations.map { integration in
            guard let change = ranges.first(where: { $0.integrationID == integration.id }) else { return integration }
            var changed = integration
            changed.range = change.range
            return changed
        }
    }

    /// The recipe's integrations with this override's ranges, or a message saying
    /// why a range override does not fit the recipe (an integration it names is not
    /// in the recipe, is listed more than once, or has an invalid interval).
    public func validatedIntegrations(of recipe: Recipe) -> Result<[RecipeIntegration], OverrideMismatch> {
        let known = Set(recipe.analysis.integrations.map(\.id))
        if let unknown = ranges.first(where: { !known.contains($0.integrationID) }) {
            return .failure(OverrideMismatch(message: "it changes an integration the recipe does not have (\(unknown.integrationID.uuidString.prefix(8)))"))
        }
        var seen: Set<UUID> = []
        if let duplicate = ranges.first(where: { !seen.insert($0.integrationID).inserted }) {
            let name = recipe.analysis.integrations.first { $0.id == duplicate.integrationID }?.name
                ?? String(duplicate.integrationID.uuidString.prefix(8))
            return .failure(OverrideMismatch(message: "it changes integration \(name) more than once"))
        }
        if let invalid = ranges.first(where: { !$0.range.lowerBound.isFinite || !$0.range.upperBound.isFinite || $0.range.lowerBound >= $0.range.upperBound }) {
            let name = recipe.analysis.integrations.first { $0.id == invalid.integrationID }?.name
                ?? String(invalid.integrationID.uuidString.prefix(8))
            return .failure(OverrideMismatch(message: "its range for integration \(name) is not a valid finite interval"))
        }
        return .success(integrations(of: recipe))
    }

    /// Validates both step and integration overrides against `recipe`, returning the
    /// resolved steps and integrations or the first mismatch found.
    public func apply(to recipe: Recipe) -> Result<(steps: [ProcessingStep], integrations: [RecipeIntegration]), OverrideMismatch> {
        switch steps(of: recipe) {
        case let .failure(mismatch): return .failure(mismatch)
        case let .success(resolvedSteps):
            switch validatedIntegrations(of: recipe) {
            case let .failure(mismatch): return .failure(mismatch)
            case let .success(resolvedIntegrations): return .success((resolvedSteps, resolvedIntegrations))
            }
        }
    }

    /// One line per change, for the batch table and the results file:
    /// "Skipped step 2 (smoothSavitzkyGolay)", "C=O over 1650–1800 (recipe 1680–1780)".
    public func descriptions(in recipe: Recipe) -> [String] {
        var lines: [String] = []
        for change in steps {
            guard let index = recipe.steps.firstIndex(where: { $0.id == change.stepID }) else { continue }
            let label = "step \(index + 1) (\(recipe.steps[index].kind.rawValue))"
            if change.isSkipped {
                lines.append("Skipped \(label)")
            } else if change.parameters != nil {
                lines.append("Changed settings of \(label)")
            }
        }
        for change in ranges {
            guard let integration = recipe.analysis.integrations.first(where: { $0.id == change.integrationID }) else { continue }
            lines.append("\(integration.name) over \(Self.span(change.range)) (recipe \(Self.span(integration.range)))")
        }
        if !note.isEmpty { lines.append("Note: \(note)") }
        return lines
    }

    private static func span(_ range: ClosedRange<Double>) -> String {
        String(format: "%g–%g", range.lowerBound, range.upperBound)
    }
}

/// Why an override could not be applied.
public struct OverrideMismatch: Error, Sendable, Hashable {
    public var message: String
}
