import Foundation

/// A frozen, reproducible preprocessing contract for already processed spectra.
/// Stores enabled steps, their algorithm versions, and every resolved reference
/// spectrum they read. Training and prediction compare settings, parameter versions,
/// algorithm versions and actual reference data, ignoring UI IDs, dates and names.
/// No inference from a spectrum's filename or units substitutes for its processing history.
public struct QuantPreprocessing: Sendable, Hashable, Codable {
    /// Newest contract format supported by this build.
    ///
    /// - 1: ordered enabled steps, references and units; steps without recorded
    ///   `stepAlgorithmVersions` represent algorithm revision 1.
    /// - 2: adds per-step `stepAlgorithmVersions` whenever any step uses an
    ///   algorithm revision above 1, so older builds refuse the contract instead of
    ///   silently ignoring algorithm revisions.
    public static let currentFormatVersion = 2

    public var formatVersion: Int
    public var steps: [ProcessingStep]
    /// Algorithm revision each enabled step in `steps` was recorded with, in order.
    /// Legacy format-1 contracts decoded without this field default every step to `1`.
    public var stepAlgorithmVersions: [Int]
    public var references: [RecipeReference]
    /// Units after preprocessing, the domain the fitted model actually reads.
    public var xUnit: XUnit
    public var yUnit: YUnit
    /// Optional x unit before step 0, persisted when an x-unit-changing step (such
    /// as `ramanShift` or `resample`) follows an x-unit-sensitive step (such as
    /// `smoothSimple`) so piped, `--in-place`, and app pipelines infer identical
    /// algorithm versions.
    public var inputXUnit: XUnit?
    /// Optional y unit before step 0, persisted when a unit-erasing step (such as
    /// `snv` or `detrend`) follows a unit-sensitive step (such as `normalize`) so
    /// piped and combined pipelines infer identical algorithm versions.
    public var inputYUnit: YUnit?
    /// Set when decoding a format-2+ contract whose `stepAlgorithmVersions` key was
    /// stripped (for example by an older writer). Decoding succeeds so opening a
    /// containing document is non-destructive, while ``validate()`` refuses use.
    private var missingStepAlgorithmVersions: Bool = false

    public init(
        steps: [ProcessingStep] = [],
        references: [RecipeReference] = [],
        xUnit: XUnit,
        yUnit: YUnit,
        inputXUnit: XUnit? = nil,
        inputYUnit: YUnit? = nil,
        stepAlgorithmVersions: [Int]? = nil
    ) {
        let enabled = steps.filter(\.isEnabled)
        self.steps = enabled
        let needed = Set(enabled.flatMap(\.parameters.operandEntryIDs))
        let filteredReferences = references.filter { needed.contains($0.id) }
        let referenceXUnits = Dictionary(
            filteredReferences.map { ($0.id, $0.spectrum.xUnit) },
            uniquingKeysWith: { first, _ in first }
        )
        let inferredUnits = ProcessingStep.inferredInputYUnits(
            for: enabled, initialYUnit: inputYUnit, finalYUnit: yUnit)
        let inferredXUnits = ProcessingStep.inferredInputXUnits(
            for: enabled, initialXUnit: inputXUnit, finalXUnit: xUnit, referenceXUnits: referenceXUnits)
        let versions = stepAlgorithmVersions ?? enabled.indices.map { i in
            ProcessingStep.algorithmVersion(
                for: enabled[i], inputYUnit: inferredUnits[i], inputXUnit: inferredXUnits[i])
        }
        self.stepAlgorithmVersions = versions
        self.references = filteredReferences
        self.xUnit = xUnit
        self.yUnit = yUnit
        // Retain inputXUnit/inputYUnit only when backward inference from final units
        // leaves at least one step's entering unit ambiguous, so encode/decode
        // round-trips keep exact Equatable/Hashable equality and unaffected v1
        // contracts stay byte-identical.
        let backwardXAmbiguous = ProcessingStep.inferredInputXUnits(
            for: enabled, finalXUnit: xUnit, referenceXUnits: referenceXUnits
        ).contains(nil)
        self.inputXUnit = backwardXAmbiguous ? inputXUnit : nil
        let backwardYAmbiguous = ProcessingStep.inferredInputYUnits(for: enabled, finalYUnit: yUnit).contains(nil)
        self.inputYUnit = backwardYAmbiguous ? inputYUnit : nil
        self.formatVersion = versions.contains(where: { $0 > 1 }) ? Self.currentFormatVersion : 1
        self.missingStepAlgorithmVersions = false
    }

    /// Whether this contract requires format 2 on disk (`stepAlgorithmVersions` above 1,
    /// or already marked format 2). Used to gate containing `Project` and `RecipeSnapshot`
    /// format versions so older writers cannot strip `stepAlgorithmVersions`.
    public var requiresFormat2: Bool {
        formatVersion >= 2 || stepAlgorithmVersions.contains(where: { $0 > 1 })
    }

    /// Whether every step's recorded algorithm revision still matches what this build
    /// runs for this pipeline. False when a step's math changed since training, so the
    /// method must be rebuilt rather than replayed.
    public var matchesCurrentAlgorithmVersions: Bool {
        guard (try? validate()) != nil else { return false }
        let referenceXUnits = Dictionary(
            references.map { ($0.id, $0.spectrum.xUnit) },
            uniquingKeysWith: { first, _ in first }
        )
        let inferredUnits = ProcessingStep.inferredInputYUnits(
            for: steps, initialYUnit: inputYUnit, finalYUnit: yUnit)
        let inferredXUnits = ProcessingStep.inferredInputXUnits(
            for: steps, initialXUnit: inputXUnit, finalXUnit: xUnit, referenceXUnits: referenceXUnits)
        return steps.indices.allSatisfy { i in
            stepAlgorithmVersions[i] == ProcessingStep.algorithmVersion(
                for: steps[i], inputYUnit: inferredUnits[i], inputXUnit: inferredXUnits[i])
        }
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, steps, stepAlgorithmVersions, references, xUnit, yUnit, inputXUnit, inputYUnit
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try c.decode(Int.self, forKey: .formatVersion)
        steps = try c.decode([ProcessingStep].self, forKey: .steps)
        if let decoded = try c.decodeIfPresent([Int].self, forKey: .stepAlgorithmVersions) {
            stepAlgorithmVersions = decoded
            missingStepAlgorithmVersions = false
        } else {
            stepAlgorithmVersions = Array(repeating: 1, count: steps.count)
            missingStepAlgorithmVersions = formatVersion >= 2
        }
        references = try c.decode([RecipeReference].self, forKey: .references)
        xUnit = try c.decode(XUnit.self, forKey: .xUnit)
        yUnit = try c.decode(YUnit.self, forKey: .yUnit)
        inputXUnit = try c.decodeIfPresent(XUnit.self, forKey: .inputXUnit)
        inputYUnit = try c.decodeIfPresent(YUnit.self, forKey: .inputYUnit)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let needsFormat2 = stepAlgorithmVersions.contains(where: { $0 > 1 })
        let writtenFormat = needsFormat2 ? max(formatVersion, Self.currentFormatVersion) : formatVersion
        try c.encode(writtenFormat, forKey: .formatVersion)
        try c.encode(steps, forKey: .steps)
        if !missingStepAlgorithmVersions && (needsFormat2 || writtenFormat >= 2) {
            try c.encode(stepAlgorithmVersions, forKey: .stepAlgorithmVersions)
        }
        try c.encode(references, forKey: .references)
        try c.encode(xUnit, forKey: .xUnit)
        try c.encode(yUnit, forKey: .yUnit)
        // Persist inputXUnit/inputYUnit only when backward inference from final units
        // leaves at least one step's entering unit unknown, keeping unaffected v1 contracts byte-identical.
        let referenceXUnits = Dictionary(
            references.map { ($0.id, $0.spectrum.xUnit) },
            uniquingKeysWith: { first, _ in first }
        )
        if let inputXUnit,
           ProcessingStep.inferredInputXUnits(
               for: steps, finalXUnit: xUnit, referenceXUnits: referenceXUnits
           ).contains(nil) {
            try c.encode(inputXUnit, forKey: .inputXUnit)
        }
        if let inputYUnit, ProcessingStep.inferredInputYUnits(for: steps, finalYUnit: yUnit).contains(nil) {
            try c.encode(inputYUnit, forKey: .inputYUnit)
        }
    }

    public func validate() throws(QuantificationError) {
        guard (1...Self.currentFormatVersion).contains(formatVersion) else {
            throw .invalidMethod("unsupported preprocessing contract version \(formatVersion)")
        }
        if missingStepAlgorithmVersions {
            throw .invalidMethod("preprocessing contract format \(formatVersion) is missing stepAlgorithmVersions")
        }
        guard steps.allSatisfy(\.isEnabled), Set(references.map(\.id)).count == references.count else {
            throw .invalidMethod("preprocessing has disabled steps or duplicate reference IDs")
        }
        guard stepAlgorithmVersions.count == steps.count,
              stepAlgorithmVersions.allSatisfy({ $0 >= 1 }) else {
            throw .invalidMethod("preprocessing step algorithm versions do not match its steps")
        }
        if formatVersion == 1, stepAlgorithmVersions.contains(where: { $0 > 1 }) {
            throw .invalidMethod("preprocessing contract format 1 cannot record step algorithm versions above 1")
        }
        let available = Set(references.map(\.id))
        guard steps.flatMap(\.parameters.operandEntryIDs).allSatisfy({ available.contains($0) }) else {
            throw .preprocessingMismatch("a reference spectrum required by a step was not captured")
        }
    }

    /// Exact scientific settings/data equality, after renaming references in order
    /// of first use. A renamed reference or freshly captured step is compatible;
    /// changed reference measurements, parameter values, parameter/algorithm versions
    /// or operation order are not.
    public func isCompatible(with other: QuantPreprocessing) -> Bool {
        guard (try? validate()) != nil, (try? other.validate()) != nil,
              xUnit == other.xUnit, yUnit == other.yUnit else { return false }
        let a = canonicalized(), b = other.canonicalized()
        return a.steps == b.steps && a.data.count == b.data.count
            && zip(a.data, b.data).allSatisfy { lhs, rhs in
                lhs.xUnit == rhs.xUnit && lhs.yUnit == rhs.yUnit
                    && lhs.xValues == rhs.xValues && lhs.yValues == rhs.yValues
            }
    }

    /// Explicitly apply the stored pipeline to an unprocessed input. Callers must
    /// opt in: applying it implicitly to already processed data would process twice.
    public func apply(to raw: Spectrum) throws(QuantificationError) -> Spectrum {
        try validate()
        let operands = Dictionary(uniqueKeysWithValues: references.map { ($0.id, $0.spectrum) })
        var result = raw
        for (step, recordedAlgorithmVersion) in zip(steps, stepAlgorithmVersions) {
            if Task.isCancelled { throw .cancelled }
            let runtimeAlgorithmVersion = ProcessingStep.algorithmVersion(
                for: step, inputYUnit: result.yUnit, inputXUnit: result.xUnit)
            let conservativeAlgorithmVersion = ProcessingStep.algorithmVersion(
                for: step, inputYUnit: nil, inputXUnit: nil)
            guard recordedAlgorithmVersion == runtimeAlgorithmVersion
                    || (recordedAlgorithmVersion == conservativeAlgorithmVersion && runtimeAlgorithmVersion == 1) else {
                throw .preprocessingMismatch(
                    "\(step.kind.rawValue) requires algorithm version \(recordedAlgorithmVersion), but this build runs version \(runtimeAlgorithmVersion); rebuild the quantification method"
                )
            }
            do { result = try ProcessingStepApplier().apply(step, to: result, operands: operands) }
            catch { throw .preprocessingMismatch("\(step.kind.rawValue) failed: \(error)") }
        }
        guard result.xUnit == xUnit, result.yUnit == yUnit else {
            throw .preprocessingMismatch("the pipeline produced different units from its training data")
        }
        return result
    }

    private struct CanonicalStep: Equatable {
        let parametersVersion: Int
        let algorithmVersion: Int
        let parameters: ProcessingParameters
    }

    private func canonicalized() -> (steps: [CanonicalStep], data: [Spectrum]) {
        let lookup = Dictionary(uniqueKeysWithValues: references.map { ($0.id, $0.spectrum) })
        var replacements: [UUID: UUID] = [:]
        var data: [Spectrum] = []
        for id in steps.flatMap(\.parameters.operandEntryIDs) where replacements[id] == nil {
            let index = UInt64(data.count + 1)
            replacements[id] = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012llx", index))!
            if let spectrum = lookup[id] { data.append(spectrum) }
        }
        let canonicalSteps = zip(steps, stepAlgorithmVersions).map { step, algorithmVersion in
            CanonicalStep(
                parametersVersion: step.parametersVersion,
                algorithmVersion: algorithmVersion,
                parameters: step.parameters.replacingOperands(replacements)
            )
        }
        return (canonicalSteps, data)
    }
}
