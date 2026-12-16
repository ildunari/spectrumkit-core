import Foundation

// The quantification stage of a recipe (roadmap "Batch processing": a
// quantification stage): predicts a concentration in every processed spectrum
// with a saved quantification method, after the other measurements.

/// One quantification a recipe runs on each processed spectrum (schema 3).
///
/// The recipe keeps its own copy of the method version it was given, as it does
/// with references, so it runs the same outside the project the method was saved
/// in, and a result names exactly which method version made it. Using a newer
/// version of the method is an explicit edit that makes a new recipe version.
public struct RecipeQuantification: Sendable, Hashable, Codable, Identifiable {
    public let id: UUID
    public var method: QuantMethod

    public init(id: UUID = UUID(), method: QuantMethod) {
        self.id = id
        self.method = method
    }

    /// The column name: the analyte when there is one, else the method's name.
    public var name: String {
        let analyte = method.analyte.trimmingCharacters(in: .whitespaces)
        return analyte.isEmpty ? method.name : analyte
    }

    /// "PEG (mg/mL)", or just the name without a unit.
    public var label: String {
        method.concentrationUnit.isEmpty ? name : "\(name) (\(method.concentrationUnit))"
    }
}

extension RecipeRunner {
    /// Concatenates verified input history and the steps actually run, including
    /// overrides. Unverified preprocessed input cannot satisfy a strict method.
    static func quantPreprocessing(
        input: QuantPreprocessing?, rawInput: Bool, rawInputXUnit: XUnit? = nil,
        steps: [ProcessingStep], references: [RecipeReference], output: Spectrum
    ) -> QuantPreprocessing? {
        guard input != nil || rawInput else { return nil }
        if let input, (try? input.validate()) == nil { return nil }
        var combined = input?.references ?? []
        for reference in references {
            if let old = combined.first(where: { $0.id == reference.id }) {
                guard old.spectrum.xUnit == reference.spectrum.xUnit, old.spectrum.yUnit == reference.spectrum.yUnit,
                      old.spectrum.xValues == reference.spectrum.xValues, old.spectrum.yValues == reference.spectrum.yValues
                else { return nil }
            } else { combined.append(reference) }
        }
        let referenceXUnits = Dictionary(
            combined.map { ($0.id, $0.spectrum.xUnit) },
            uniquingKeysWith: { first, _ in first }
        )
        let inputSteps = input?.steps ?? []
        let enabledRecipeSteps = steps.filter(\.isEnabled)
        let combinedSteps = inputSteps + enabledRecipeSteps
        // Recover initial units before step 0 of `input` when `input` already has steps
        // (unambiguous inputs omit `inputXUnit`/`inputYUnit`, so backward inference from
        // `input.xUnit`/`input.yUnit` recovers them). Empty/raw inputs preserve xUnit
        // for x-scoped steps while keeping `inputYUnit` nil unless explicitly supplied,
        // preserving legacy empty-input `[normalize, snv]` contracts.
        let resolvedInitialXUnit: XUnit? = if let input {
            if let explicit = input.inputXUnit {
                explicit
            } else if input.steps.isEmpty {
                input.xUnit
            } else {
                ProcessingStep.inferredInputXUnits(
                    for: input.steps, finalXUnit: input.xUnit, referenceXUnits: referenceXUnits
                ).first ?? nil
            }
        } else {
            rawInput ? rawInputXUnit : nil
        }
        let resolvedInitialYUnit: YUnit? = input.flatMap { input in
            if let explicit = input.inputYUnit { return explicit }
            if input.steps.isEmpty { return nil }
            return ProcessingStep.inferredInputYUnits(for: input.steps, finalYUnit: input.yUnit).first ?? nil
        }
        let recipeEnteringXUnit: XUnit? = input?.xUnit ?? (rawInput ? rawInputXUnit : nil)
        let recipeEnteringYUnit: YUnit? = input.flatMap { $0.steps.isEmpty ? $0.inputYUnit : $0.yUnit }
        let recipeInputXUnits = ProcessingStep.inferredInputXUnits(
            for: enabledRecipeSteps,
            initialXUnit: recipeEnteringXUnit,
            finalXUnit: output.xUnit,
            referenceXUnits: referenceXUnits
        )
        let recipeInputYUnits = ProcessingStep.inferredInputYUnits(
            for: enabledRecipeSteps,
            initialYUnit: recipeEnteringYUnit,
            finalYUnit: output.yUnit
        )
        let recipeVersions = enabledRecipeSteps.indices.map { i in
            ProcessingStep.algorithmVersion(
                for: enabledRecipeSteps[i],
                inputYUnit: recipeInputYUnits[i],
                inputXUnit: recipeInputXUnits[i]
            )
        }
        return QuantPreprocessing(
            steps: combinedSteps,
            references: combined,
            xUnit: output.xUnit,
            yUnit: output.yUnit,
            inputXUnit: resolvedInitialXUnit,
            inputYUnit: resolvedInitialYUnit,
            stepAlgorithmVersions: (input?.stepAlgorithmVersions ?? []) + recipeVersions
        )
    }

    /// The input history a quantification sees for a sample a group step made. An
    /// average of replicates or a blank-subtracted spectrum is not raw input: its
    /// Average and Subtract steps, and the spectra they used, go into the history,
    /// so a strict method made on single raw spectra does not accept it. A caller
    /// that already put the group steps in `input` (the command-line tool) is left
    /// alone; one that gave another history without them gets no verified history.
    static func groupProvenance(
        _ group: BatchGroupInput?, input: QuantPreprocessing?, rawInput: Bool
    ) -> (input: QuantPreprocessing?, rawInput: Bool) {
        guard let group, !group.steps.isEmpty else { return (input, rawInput) }
        if let input {
            let known = Set(input.steps.map(\.id))
            return group.steps.allSatisfy { known.contains($0.id) } ? (input, rawInput) : (nil, false)
        }
        guard rawInput else { return (nil, false) }
        return (QuantPreprocessing(steps: group.steps, references: group.references,
                                   xUnit: group.spectrum.xUnit, yUnit: group.spectrum.yUnit), false)
    }

    /// Predicts one concentration on a processed spectrum. A failure (a band
    /// outside the data, other units, a damaged method) flags the spectrum and
    /// leaves no value; the other measurements stand.
    static func runQuantification(_ quantification: RecipeQuantification, on spectrum: Spectrum,
                                  preprocessing: QuantPreprocessing? = nil) -> (result: QuantResult?, flags: [BatchFlag]) {
        let name = quantification.name
        let prediction: QuantResult
        do throws(QuantificationError) {
            try quantification.method.validate()
            prediction = try quantification.method.predict(spectrum, appliedPreprocessing: preprocessing)
        } catch {
            return (nil, [.quantificationFailed(name: name, reason: error.description)])
        }
        guard prediction.concentration.isFinite else {
            return (nil, [.quantificationFailed(name: name, reason: "the prediction is not a finite number")])
        }
        var flags: [BatchFlag] = []
        if prediction.belowDetectionLimit == true {
            flags.append(.belowDetectionLimit(name: name))
        } else if prediction.belowQuantitationLimit == true {
            flags.append(.belowQuantitationLimit(name: name))
        }
        flags += prediction.warnings.map { .quantificationWarning(name: name, warning: $0) }
        return (prediction, flags)
    }
}

extension QuantResult {
    /// "LOD" or "LOQ" when the prediction is under that limit, else nil.
    public var limitBelow: String? {
        if belowDetectionLimit == true { return "LOD" }
        if belowQuantitationLimit == true { return "LOQ" }
        return nil
    }

    /// The concentration to report. Below the LOD or LOQ a number is not
    /// reportable ("not detected", "detected but too imprecise"), so batch tables,
    /// exports and replicate statistics leave it out; `concentration` keeps the
    /// raw estimate.
    public var reportableConcentration: Double? {
        limitBelow == nil ? concentration : nil
    }

    /// The interval to report, under the same rule.
    public var reportableInterval: ClosedRange<Double>? {
        limitBelow == nil ? interval : nil
    }

    /// The table cell: the number, "< LOD" or "< LOQ".
    public func reportText(_ format: (Double) -> String) -> String {
        limitBelow.map { "< \($0)" } ?? format(concentration)
    }
}

extension QuantWarning {
    /// One line for the batch table, naming the quantification.
    public func message(quantification name: String) -> String {
        switch self {
        case .unverifiedPreprocessing: "\(name): this legacy method did not record its preprocessing; verify standards and unknowns were processed identically"
        case .unverifiedSampleGrouping: "\(name): legacy cross-validation split rows and did not record independent sample groups"
        case .transmittance: "\(name) was measured on %T, which is not proportional to concentration; convert to absorbance"
        case .rangeClipped: "\(name): the spectrum covers only part of a band, so the measured response is too small"
        case .smallDenominator: "\(name): the ratio's denominator band is nearly zero, so the ratio swings with noise"
        case .outsideCalibrationRange: "\(name) is outside the calibrated concentration range"
        case .unlikeCalibrationSpectra: "\(name): the spectrum is unlike the calibration spectra, so the prediction may not hold"
        }
    }
}
