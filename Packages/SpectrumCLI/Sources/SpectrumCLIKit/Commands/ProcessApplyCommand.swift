import ArgumentParser
import Foundation
import SpectrumCore

// MARK: - Steps from JSON

/// `spectrumkit process apply`: run a list of steps written as JSON.
struct ApplyStepsCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "apply",
        abstract: "Run processing steps from a JSON file, in order.",
        discussion: """
        The file holds a list of steps, each {"kind": …, "parameters": {…}}, using the \
        kind names and parameter fields of project.json (docs/data-model.md). The \
        history printed by other commands, or by `project list --entry`, has this shape. \
        Example: [{"kind": "baselineAsLS", "parameters": {"lambda": 1e6, "p": 0.01, \
        "maxIterations": 50, "tolerance": 0.001}}]
        """
    )

    @Option(help: "JSON file with the steps.")
    var steps: String

    @OptionGroup var target: StepTargetOptions

    func execute(in context: CLIContext) throws {
        let url = context.url(for: steps)
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw CLIError("Cannot read the steps file \(steps).")
        }
        let decoded = try Self.decodeSteps(data)
        // Combine steps name their operands by project entry id.
        let operandIDs = decoded.flatMap { step -> [UUID] in
            step.isEnabled ? step.parameters.operandEntryIDs : []
        }
        // A reference spectrum for Align, MSC, Resample or a sensitivity correction
        // does not get the step itself,
        // as with `process align`, a reference correction's reference and dark do not
        // get the step, and a Merge operand is not merged with itself, as with
        // `process merge`; arithmetic operands can still be targets.
        let alignReferences = decoded.flatMap { step -> [UUID] in
            guard step.isEnabled else { return [] }
            switch step.parameters {
            case .align, .msc, .resample, .referenceCorrection, .merge, .sensitivityCorrection: return step.parameters.operandEntryIDs
            default: return []
            }
        }
        try StepRunner.run(
            target: target, operandReferences: [], entryOperandIDs: operandIDs,
            skippedEntryIDs: alignReferences, context: context
        ) { _, _ in
            // Mint fresh IDs per application so saving steps with --in-place (across
            // multiple entries or repeated runs) never causes `--step N` ID collisions.
            decoded.map { step in
                ProcessingStep(id: UUID(), parameters: step.parameters, isEnabled: step.isEnabled, date: step.date)
            }
        }
    }

    /// Reads a step list, filling in the id, date and enabled flag a project file
    /// would carry. Accepts a list, one step, or {"steps": [...]}.
    static func decodeSteps(_ data: Data) throws -> [ProcessingStep] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            throw CLIError("The steps file is not valid JSON.")
        }
        let list: [Any]
        if let array = json as? [Any] {
            list = array
        } else if let object = json as? [String: Any], let array = object["steps"] as? [Any] {
            list = array
        } else if let object = json as? [String: Any], object["kind"] != nil {
            list = [object]
        } else {
            throw CLIError("The steps file must hold a list of {\"kind\", \"parameters\"} objects.")
        }
        let now = ISO8601DateFormatter().string(from: Date())
        return try list.enumerated().map { index, element in
            guard var step = element as? [String: Any] else {
                throw CLIError("Step \(index + 1) is not a JSON object.")
            }
            if step["id"] == nil { step["id"] = UUID().uuidString }
            if step["isEnabled"] == nil { step["isEnabled"] = true }
            if step["date"] == nil || step["date"] is NSNumber { step["date"] = now }
            if step["parameters"] == nil { step["parameters"] = [String: Any]() }
            do {
                let bytes = try JSONSerialization.data(withJSONObject: step)
                return try JSONOutput.decoder().decode(ProcessingStep.self, from: bytes)
            } catch {
                let kind = step["kind"] as? String ?? "?"
                let known = ProcessingKind.allCases.map(\.rawValue).joined(separator: ", ")
                throw CLIError("Step \(index + 1) (\(kind)) could not be read: \(error). Known kinds: \(known).")
            }
        }
    }
}
