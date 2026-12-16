import ArgumentParser
import Foundation
import SpectrumCore

/// `recipe create` options for reference spectra the recipe carries.
struct RecipeReferenceOptions: ParsableArguments {
    @Option(name: .customLong("reference"), help: "A spectrum the recipe carries, as name=file (repeatable). The recipe keeps its own copy of the data.")
    var references: [String] = []

    @Option(name: .customLong("subtract-reference"), help: "Subtract this reference (by name) from every spectrum, before the other steps (repeatable).")
    var subtract: [String] = []

    /// The references, read from their files.
    func load(in context: CLIContext) throws -> [RecipeReference] {
        let loaded = try references.map { text in
            guard let equals = text.firstIndex(of: "="), equals != text.startIndex else {
                throw CLIError("--reference \(text): write it as name=file.")
            }
            let name = String(text[..<equals]).trimmingCharacters(in: .whitespaces)
            let path = String(text[text.index(after: equals)...])
            let set = try InputSet.load([path], entries: [], options: try ImportOptions.parse([]), context: context)
            let item = try set.single("--reference \(name)")
            return RecipeReference(name: name, spectrum: item.spectrum, origin: path)
        }
        // --subtract-reference finds a reference by name, so two with one name
        // would make it pick one of them silently.
        var seen: Set<String> = []
        for reference in loaded where !seen.insert(reference.name).inserted {
            throw CLIError("--reference \(reference.name) is given twice; give each reference its own name.")
        }
        return loaded
    }

    /// Subtraction steps for `--subtract-reference`, in order.
    func subtractionSteps(_ references: [RecipeReference]) throws -> [ProcessingStep] {
        try subtract.map { name in
            guard let reference = references.first(where: { $0.name == name }) else {
                throw CLIError("--subtract-reference \(name): no --reference is called \"\(name)\".")
            }
            return ProcessingStep(parameters: .arithmetic(ArithmeticParameters(operation: .subtract, operandEntryIDs: [reference.id])))
        }
    }
}

/// Per-spectrum overrides for `recipe run --overrides`, read from JSON keyed by
/// spectrum name (or project entry id):
///
/// ```json
/// { "PLGA_2": { "skip": [2], "ranges": { "C=O": [1650, 1800] },
///               "settings": { "1": { "kind": "scaleShift", "parameters": { "yScale": 2 } } },
///               "note": "bubble at 2350" } }
/// ```
///
/// Steps are numbered from 1 as `recipe show` lists them; ranges are by integration name.
enum RecipeOverrideFile {
    static func load(_ path: String, recipe: Recipe, in context: CLIContext) throws -> [String: RecipeOverride] {
        let url = context.url(for: path)
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw CLIError("Cannot read the overrides file \(path).")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CLIError("\(path) must be a JSON object keyed by spectrum name.")
        }
        var overrides: [String: RecipeOverride] = [:]
        for (key, value) in json {
            guard let object = value as? [String: Any] else {
                throw CLIError("\(path): the override for \(key) must be an object.")
            }
            overrides[key] = try parse(object, for: key, recipe: recipe)
        }
        return overrides
    }

    static func parse(_ object: [String: Any], for key: String, recipe: Recipe) throws -> RecipeOverride {
        func step(_ number: Int) throws -> ProcessingStep {
            guard number >= 1, number <= recipe.steps.count else {
                throw CLIError("Override for \(key): \(recipe.name) has no step \(number); it has \(recipe.steps.count).")
            }
            return recipe.steps[number - 1]
        }
        // A field of the wrong shape is an error, never ignored: running the recipe
        // unchanged when a change was asked for would give wrong numbers quietly.
        func fail(_ message: String) -> CLIError { CLIError("Override for \(key): \(message)") }
        let known: Set<String> = ["skip", "settings", "ranges", "note"]
        if let unknown = object.keys.sorted().first(where: { !known.contains($0) }) {
            throw fail("unknown field \"\(unknown)\"; use skip, settings, ranges or note.")
        }
        var note = ""
        if let value = object["note"] {
            guard let text = value as? String else { throw fail("note must be text.") }
            note = text
        }
        var skip: [Int] = []
        if let value = object["skip"] {
            guard let list = value as? [Any] else { throw fail("skip must be a list of step numbers, such as [2].") }
            skip = try list.map { element in
                guard !(element is String), !Self.isJSONBool(element), let number = element as? Double,
                      number.rounded() == number, let whole = Int(exactly: number) else {
                    throw fail("skip must list step numbers, such as [2], not \(element).")
                }
                return whole
            }
        }
        var settingsByStep: [String: Any] = [:]
        if let value = object["settings"] {
            guard let map = value as? [String: Any] else { throw fail("settings must be an object keyed by step number.") }
            settingsByStep = map
        }
        var ranges: [String: Any] = [:]
        if let value = object["ranges"] {
            guard let map = value as? [String: Any] else { throw fail("ranges must be an object keyed by integration name.") }
            ranges = map
        }
        var override = RecipeOverride(note: note)
        for number in skip {
            override.steps.append(.init(stepID: try step(number).id, isSkipped: true))
        }
        for (text, settings) in settingsByStep.sorted(by: { $0.key < $1.key }) {
            guard settings is [String: Any] else { throw fail("the settings for step \(text) must be an object with kind and parameters.") }
            guard let number = Int(text) else { throw CLIError("Override for \(key): settings are keyed by step number, not \"\(text)\".") }
            let original = try step(number)
            let data = try JSONSerialization.data(withJSONObject: [settings])
            guard let replacement = try ApplyStepsCommand.decodeSteps(data).first else { throw fail("the settings for step \(text) are empty.") }
            guard replacement.kind == original.kind else {
                throw CLIError("Override for \(key): step \(number) is \(original.kind.rawValue), not \(replacement.kind.rawValue).")
            }
            guard !skip.contains(number) else {
                throw fail("step \(number) is both skipped and given new settings; keep one.")
            }
            override.steps.removeAll { $0.stepID == original.id }
            override.steps.append(.init(stepID: original.id, parameters: replacement))
        }
        for (name, bounds) in ranges.sorted(by: { $0.key < $1.key }) {
            let matches = recipe.analysis.integrations.filter { $0.name == name }
            guard let integration = matches.first else {
                throw CLIError("Override for \(key): \(recipe.name) has no integration \"\(name)\".")
            }
            guard matches.count == 1 else {
                throw CLIError("Override for \(key): \(recipe.name) has \(matches.count) integrations called \"\(name)\"; rename them to tell them apart.")
            }
            guard let pair = bounds as? [Double], pair.count == 2, pair.allSatisfy(\.isFinite) else {
                throw CLIError("Override for \(key): the range for \(name) must be [low, high].")
            }
            override.ranges.append(.init(integrationID: integration.id, range: min(pair[0], pair[1])...max(pair[0], pair[1])))
        }
        return override
    }

    /// True for JSON true/false. `element is Bool` is not enough: an NSNumber 0 or 1
    /// from JSONSerialization also casts to Bool, so it would turn away "skip": [1].
    static func isJSONBool(_ element: Any) -> Bool {
        guard let number = element as? NSNumber else { return false }
        return String(cString: number.objCType) == "c"
    }
}
