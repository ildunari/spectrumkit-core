import Foundation
import SpectrumCore

/// Shared provenance handling for quantification CLI entry points.
enum QuantifyPreprocessing {
    static func contract(_ item: LoadedSpectrum) -> QuantPreprocessing {
        guard let recorded = item.recordedAlgorithmVersions else {
            return QuantPreprocessing(steps: item.history, references: item.references,
                                      xUnit: item.spectrum.xUnit, yUnit: item.spectrum.yUnit,
                                      inputXUnit: item.initialXUnit, inputYUnit: item.initialYUnit)
        }
        let enabled = item.history.filter(\.isEnabled)
        guard recorded.count <= enabled.count else {
            return QuantPreprocessing(steps: enabled, references: item.references,
                                      xUnit: item.spectrum.xUnit, yUnit: item.spectrum.yUnit,
                                      inputXUnit: item.initialXUnit, inputYUnit: item.initialYUnit,
                                      stepAlgorithmVersions: recorded)
        }
        let referenceXUnits = Dictionary(
            item.references.map { ($0.id, $0.spectrum.xUnit) },
            uniquingKeysWith: { first, _ in first }
        )
        let inferredUnits = ProcessingStep.inferredInputYUnits(
            for: enabled, initialYUnit: item.initialYUnit, finalYUnit: item.spectrum.yUnit)
        let inferredXUnits = ProcessingStep.inferredInputXUnits(
            for: enabled, initialXUnit: item.initialXUnit, finalXUnit: item.spectrum.xUnit,
            referenceXUnits: referenceXUnits)
        let trailing = (recorded.count..<enabled.count).map { i in
            ProcessingStep.algorithmVersion(for: enabled[i], inputYUnit: inferredUnits[i], inputXUnit: inferredXUnits[i])
        }
        return QuantPreprocessing(steps: enabled, references: item.references,
                                  xUnit: item.spectrum.xUnit, yUnit: item.spectrum.yUnit,
                                  inputXUnit: item.initialXUnit, inputYUnit: item.initialYUnit,
                                  stepAlgorithmVersions: recorded + trailing)
    }

    static func common(_ set: InputSet) throws -> QuantPreprocessing {
        guard let first = set.items.first else { throw CLIError("No calibration standards.") }
        let expected = contract(first)
        try QuantifyHelpers.run(first.name) { () throws(QuantificationError) in try expected.validate() }
        for item in set.items.dropFirst() where !expected.isCompatible(with: contract(item)) {
            throw CLIError("\(item.name): all standards must use identical preprocessing settings and reference data.")
        }
        return expected
    }

    static func sampleGroups(_ pairs: [String], items: [LoadedSpectrum]) throws -> [String: String] {
        var groups: [String: String] = [:]
        for pair in pairs {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
                throw CLIError("--sample-group expects spectrum-name=independent-sample-ID.")
            }
            guard items.filter({ $0.name == parts[0] }).count == 1 else {
                throw CLIError("--sample-group name \"\(parts[0])\" must identify exactly one input spectrum.")
            }
            if let old = groups[parts[0]], old != parts[1] { throw CLIError("Conflicting sample groups for \(parts[0]).") }
            groups[parts[0]] = parts[1]
        }
        return groups
    }
}
