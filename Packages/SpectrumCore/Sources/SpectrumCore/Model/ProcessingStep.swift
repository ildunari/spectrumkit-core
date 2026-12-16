import Foundation

/// One operation in a spectrum's processing history.
///
/// The displayed spectrum is the original with every enabled step applied in order
/// (docs/architecture.md, "Data flow"). Steps are data, so undo adds or removes a
/// step instead of restoring arrays.
///
/// In `project.json` a step looks like:
///
/// ```json
/// { "id": "…", "kind": "baselineAdaptive", "parametersVersion": 2,
///   "parameters": { "coarseness": 15, "offset": 0 }, "isEnabled": true, "date": … }
/// ```
public struct ProcessingStep: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    public var parameters: ProcessingParameters
    public var isEnabled: Bool
    public var date: Date

    public var kind: ProcessingKind { parameters.kind }

    /// The serialized parameter format version for this step (`parameters.version`).
    public var parametersVersion: Int { parameters.version }

    /// The algorithm revision this build executes for this step.
    public var algorithmVersion: Int { Self.algorithmVersion(for: self) }

    /// The newest `parametersVersion` this build writes for `kind`.
    ///
    /// Individual steps may serialize with a lower ``parametersVersion`` when newer
    /// fields are unused (e.g. `normalize` and `scaleShift`) or when preserving a
    /// legacy v1 replay contract.
    public static func currentParametersVersion(for kind: ProcessingKind) -> Int {
        kind.currentParametersVersion
    }

    /// The algorithm revision this build runs for `step` when the input y unit is
    /// unknown (conservative: treats `%T`-scoped changes such as `normalize` as v2).
    /// Prefer ``algorithmVersion(for:inputYUnit:)`` when the input y unit is known.
    public static func algorithmVersion(for step: ProcessingStep) -> Int {
        algorithmVersion(for: step.parameters, inputYUnit: nil)
    }

    /// The algorithm revision this build runs for `step` when given a spectrum in
    /// `inputYUnit` (`nil` when unknown).
    public static func algorithmVersion(for step: ProcessingStep, inputYUnit: YUnit?) -> Int {
        algorithmVersion(for: step.parameters, inputYUnit: inputYUnit, inputXUnit: nil)
    }

    /// The algorithm revision this build runs for `step` when given a spectrum in
    /// `inputYUnit` and `inputXUnit` (`nil` when unknown).
    ///
    /// Starts at `1` for every step kind's baseline behavior. Bump the revision
    /// whenever a step's math changes without producing a distinct parameter payload
    /// (for example, `normalize` running `%T` spectra in absorbance since commit
    /// `aeeb40b`, which leaves absorbance and other units on algorithm version `1`,
    /// or `smoothSimple` scaling its width on `µm`/`eV`/`keV`/`THz`, which leaves
    /// `cm⁻¹`, `nm`, Raman shift and pixel axes on algorithm version `1`).
    /// Both ``parametersVersion`` and ``algorithmVersion(for:inputYUnit:inputXUnit:)``
    /// feed into ``ContentFingerprint`` and ``QuantPreprocessing``, so saved peak
    /// lists, fits and quantification methods detect math changes without invalidating
    /// unaffected pipelines.
    public static func algorithmVersion(
        for step: ProcessingStep, inputYUnit: YUnit?, inputXUnit: XUnit?
    ) -> Int {
        algorithmVersion(for: step.parameters, inputYUnit: inputYUnit, inputXUnit: inputXUnit)
    }

    /// The algorithm revision this build runs for `parameters`.
    public static func algorithmVersion(
        for parameters: ProcessingParameters, inputYUnit: YUnit? = nil, inputXUnit: XUnit? = nil
    ) -> Int {
        switch parameters {
        // Commit aeeb40b / PR #321 (2026-12-03) moved %T normalize into absorbance
        // (revision 2); Batch C3 excluded floored <= 0%T points from peak selection
        // and added absorbance-to-%T underflow clamping (revision 3).
        // Non-%T spectra (absorbance, Kubelka–Munk, arbitrary) stay on revision 1
        // (%R is refused by normalize).
        case .normalize:
            if let inputYUnit, inputYUnit != .transmittancePercent { return 1 }
            return 3
        // Batch D1 scaled Simple Smooth target width on µm, eV, keV and THz axes;
        // cm⁻¹, nm, Raman shift and pixel widths are unchanged (revision 1).
        case .smoothSimple:
            if let inputXUnit {
                switch inputXUnit {
                case .wavenumber, .wavelengthNanometers, .ramanShift, .pixel:
                    return 1
                case .wavelengthMicrometers, .electronVolts, .kiloElectronVolts, .terahertz:
                    return 2
                }
            }
            return 2
        // Batch D1 clamped Kubelka–Munk R > 1 to 1 (F(1) = 0); transmittance,
        // absorbance and reflectance outputs remain on revision 1.
        case let .referenceCorrection(p):
            return p.output == .kubelkaMunk ? 2 : 1
        // Batch D1 clamped cubic-spline %T overshoot <= 0%T to the positive input floor;
        // linear resampling and definite non-%T inputs remain on revision 1.
        case let .resample(p):
            guard p.method == .cubicSpline else { return 1 }
            if let inputYUnit, inputYUnit != .transmittancePercent { return 1 }
            return 2
        default:
            return currentAlgorithmVersion(for: parameters.kind)
        }
    }

    /// The highest algorithm revision this build runs for newly created steps of `kind`.
    public static func currentAlgorithmVersion(for kind: ProcessingKind) -> Int {
        switch kind {
        // %T normalize: revision 2 (aeeb40b absorbance domain) -> revision 3 (Batch C3
        // floored <= 0%T peak exclusion and %T underflow clamping).
        case .normalize:
            3
        case .smoothSimple, .referenceCorrection, .resample:
            2
        case .baselineLinear, .baselineAdaptive, .baselineScattering,
             .smoothMovingAverage, .smoothSavitzkyGolay, .cutRange, .scaleShift,
             .arithmetic, .derivative, .absorbanceTransmittance,
             .baselineAsLS, .baselineArPLS, .smoothPercentile,
             .align, .ramanShift, .pixelCalibration,
             .snv, .msc, .detrend, .removeSpikes, .removePeak,
             .merge, .smoothBaselineSelective, .sensitivityCorrection:
            1
        }
    }

    /// Infers the `YUnit` entering each step in `steps` from an optional known
    /// `initialYUnit` (before step 0) and/or `finalYUnit` (after the last step).
    /// Returns `nil` for a step when its entering y unit cannot be uniquely determined
    /// (for example, before a unit-converting or unit-erasing step with unknown initial unit).
    public static func inferredInputYUnits(
        for steps: [ProcessingStep],
        initialYUnit: YUnit? = nil,
        finalYUnit: YUnit? = nil
    ) -> [YUnit?] {
        let count = steps.count
        var inputUnits = [YUnit?](repeating: nil, count: count)
        var forward = initialYUnit
        for i in 0..<count {
            inputUnits[i] = forward
            if steps[i].isEnabled {
                forward = steps[i].parameters.outputYUnit(from: forward)
            }
        }
        var backward = finalYUnit
        for i in stride(from: count - 1, through: 0, by: -1) {
            if !steps[i].isEnabled {
                if inputUnits[i] == nil { inputUnits[i] = backward }
                continue
            }
            if steps[i].parameters.preservesYUnit {
                if inputUnits[i] == nil { inputUnits[i] = backward }
            } else {
                backward = nil
            }
        }
        return inputUnits
    }

    /// Infers the `XUnit` entering each step in `steps` from an optional known
    /// `initialXUnit` (before step 0) and/or `finalXUnit` (after the last step).
    /// Returns `nil` for a step when its entering x unit cannot be uniquely determined.
    public static func inferredInputXUnits(
        for steps: [ProcessingStep],
        initialXUnit: XUnit? = nil,
        finalXUnit: XUnit? = nil,
        referenceXUnits: [UUID: XUnit] = [:]
    ) -> [XUnit?] {
        let count = steps.count
        var inputUnits = [XUnit?](repeating: nil, count: count)
        var forward = initialXUnit
        for i in 0..<count {
            inputUnits[i] = forward
            if steps[i].isEnabled {
                forward = steps[i].parameters.outputXUnit(from: forward, referenceXUnits: referenceXUnits)
            }
        }
        var backward = finalXUnit
        for i in stride(from: count - 1, through: 0, by: -1) {
            if !steps[i].isEnabled {
                if inputUnits[i] == nil { inputUnits[i] = backward }
                continue
            }
            if steps[i].parameters.preservesXUnit {
                if inputUnits[i] == nil { inputUnits[i] = backward }
            } else {
                backward = nil
            }
        }
        return inputUnits
    }

    public init(
        id: UUID = UUID(),
        parameters: ProcessingParameters,
        isEnabled: Bool = true,
        date: Date = Date()
    ) {
        self.id = id
        self.parameters = parameters
        self.isEnabled = isEnabled
        self.date = date
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, parametersVersion, parameters, isEnabled, date
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        date = try container.decode(Date.self, forKey: .date)

        let kindName = try container.decode(String.self, forKey: .kind)
        guard let kind = ProcessingKind(rawValue: kindName) else {
            throw DecodingError.dataCorruptedError(
                forKey: .kind, in: container,
                debugDescription: "Unknown processing step kind \"\(kindName)\". The project may come from a newer version of the app."
            )
        }
        // Files written before parameters carried a version count as version 1.
        let version = try container.decodeIfPresent(Int.self, forKey: .parametersVersion) ?? 1
        parameters = try ProcessingParameters.decode(
            kind: kind, version: version, from: container, forKey: .parameters
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind.rawValue, forKey: .kind)
        try container.encode(parameters.version, forKey: .parametersVersion)
        try parameters.encodePayload(to: &container, forKey: .parameters)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(date, forKey: .date)
    }
}

/// Every v1 processing tool (docs/data-model.md, "Processing step kinds").
///
/// The raw values are written to `project.json`; never rename one.
public enum ProcessingKind: String, Sendable, Hashable, CaseIterable, Codable {
    case baselineLinear
    case baselineAdaptive
    case baselineScattering
    case normalize
    case smoothMovingAverage
    case smoothSavitzkyGolay
    case cutRange
    case scaleShift
    case arithmetic
    case derivative
    case absorbanceTransmittance
    case baselineAsLS
    case baselineArPLS
    case smoothPercentile
    case smoothSimple
    case align
    case ramanShift
    case pixelCalibration
    case referenceCorrection
    case snv
    case msc
    case detrend
    case resample
    case removeSpikes
    case removePeak
    case merge
    case smoothBaselineSelective
    case sensitivityCorrection

    /// The newest `parametersVersion` this build writes for this step kind.
    public var currentParametersVersion: Int {
        switch self {
        case .baselineLinear: LinearBaselineParameters.currentVersion
        case .baselineAdaptive: AdaptiveBaselineParameters.currentVersion
        case .baselineScattering: ScatteringBaselineParameters.currentVersion
        case .normalize: NormalizeParameters.currentVersion
        case .smoothMovingAverage: MovingAverageParameters.currentVersion
        case .smoothSavitzkyGolay: SavitzkyGolayParameters.currentVersion
        case .cutRange: CutRangeParameters.currentVersion
        case .scaleShift: ScaleShiftParameters.currentVersion
        case .arithmetic: ArithmeticParameters.currentVersion
        case .derivative: DerivativeParameters.currentVersion
        case .absorbanceTransmittance: AbsorbanceTransmittanceParameters.currentVersion
        case .baselineAsLS: AsLSBaselineParameters.currentVersion
        case .baselineArPLS: ArPLSBaselineParameters.currentVersion
        case .smoothPercentile: PercentileFilterParameters.currentVersion
        case .smoothSimple: SimpleSmoothParameters.currentVersion
        case .align: AlignParameters.currentVersion
        case .ramanShift: RamanShiftParameters.currentVersion
        case .pixelCalibration: PixelCalibrationParameters.currentVersion
        case .referenceCorrection: ReferenceCorrectionParameters.currentVersion
        case .snv: SNVParameters.currentVersion
        case .msc: MSCParameters.currentVersion
        case .detrend: DetrendParameters.currentVersion
        case .resample: ResampleParameters.currentVersion
        case .removeSpikes: SpikeRemovalParameters.currentVersion
        case .removePeak: PeakRemovalParameters.currentVersion
        case .merge: MergeParameters.currentVersion
        case .smoothBaselineSelective: BaselineSelectiveSmoothParameters.currentVersion
        case .sensitivityCorrection: SensitivityCorrectionParameters.currentVersion
        }
    }
}

/// A step's settings. Each case carries the parameter struct for one kind.
public enum ProcessingParameters: Sendable, Hashable {
    case baselineLinear(LinearBaselineParameters)
    case baselineAdaptive(AdaptiveBaselineParameters)
    case baselineScattering(ScatteringBaselineParameters)
    case normalize(NormalizeParameters)
    case smoothMovingAverage(MovingAverageParameters)
    case smoothSavitzkyGolay(SavitzkyGolayParameters)
    case cutRange(CutRangeParameters)
    case scaleShift(ScaleShiftParameters)
    case arithmetic(ArithmeticParameters)
    case derivative(DerivativeParameters)
    case absorbanceTransmittance(AbsorbanceTransmittanceParameters)
    case baselineAsLS(AsLSBaselineParameters)
    case baselineArPLS(ArPLSBaselineParameters)
    case smoothPercentile(PercentileFilterParameters)
    case smoothSimple(SimpleSmoothParameters)
    case align(AlignParameters)
    case ramanShift(RamanShiftParameters)
    case pixelCalibration(PixelCalibrationParameters)
    case referenceCorrection(ReferenceCorrectionParameters)
    case snv(SNVParameters)
    case msc(MSCParameters)
    case detrend(DetrendParameters)
    case resample(ResampleParameters)
    case removeSpikes(SpikeRemovalParameters)
    case removePeak(PeakRemovalParameters)
    case merge(MergeParameters)
    case smoothBaselineSelective(BaselineSelectiveSmoothParameters)
    case sensitivityCorrection(SensitivityCorrectionParameters)

    public var kind: ProcessingKind {
        switch self {
        case .baselineLinear: .baselineLinear
        case .baselineAdaptive: .baselineAdaptive
        case .baselineScattering: .baselineScattering
        case .normalize: .normalize
        case .smoothMovingAverage: .smoothMovingAverage
        case .smoothSavitzkyGolay: .smoothSavitzkyGolay
        case .cutRange: .cutRange
        case .scaleShift: .scaleShift
        case .arithmetic: .arithmetic
        case .derivative: .derivative
        case .absorbanceTransmittance: .absorbanceTransmittance
        case .baselineAsLS: .baselineAsLS
        case .baselineArPLS: .baselineArPLS
        case .smoothPercentile: .smoothPercentile
        case .smoothSimple: .smoothSimple
        case .align: .align
        case .ramanShift: .ramanShift
        case .pixelCalibration: .pixelCalibration
        case .referenceCorrection: .referenceCorrection
        case .snv: .snv
        case .msc: .msc
        case .detrend: .detrend
        case .resample: .resample
        case .removeSpikes: .removeSpikes
        case .removePeak: .removePeak
        case .merge: .merge
        case .smoothBaselineSelective: .smoothBaselineSelective
        case .sensitivityCorrection: .sensitivityCorrection
        }
    }

    /// Other project entries whose processed spectra the step reads: a Combine
    /// step's operands, a cross-correlation alignment's reference, a reference
    /// correction's reference and dark, MSC's reference, the entry a resample step
    /// takes its grid from, or a sensitivity correction's curve. Replay,
    /// staleness and cycle checks treat them all alike.
    public var operandEntryIDs: [UUID] {
        switch self {
        case let .arithmetic(p): p.operandEntryIDs
        case let .align(p): p.method == .crossCorrelation ? p.referenceEntryID.map { [$0] } ?? [] : []
        case let .referenceCorrection(p): p.operandEntryIDs
        case let .msc(p): p.referenceEntryIDs
        case let .resample(p): p.grid == .entry ? p.referenceEntryID.map { [$0] } ?? [] : []
        case let .merge(p): p.operandEntryIDs
        case let .sensitivityCorrection(p): [p.referenceEntryID]
        default: []
        }
    }

    /// Whether applying this step always keeps the input spectrum's `yUnit` unchanged.
    public var preservesYUnit: Bool {
        switch self {
        case .absorbanceTransmittance, .referenceCorrection, .snv, .derivative:
            false
        case let .detrend(p) where !p.replaysVersion1:
            false
        case let .arithmetic(p) where p.operation == .multiply || p.operation == .divide:
            false
        default:
            true
        }
    }

    /// The `yUnit` produced by applying this step to a spectrum in `inputYUnit`.
    public func outputYUnit(from inputYUnit: YUnit?) -> YUnit? {
        switch self {
        case let .absorbanceTransmittance(p): p.target
        case let .referenceCorrection(p): p.output.yUnit
        case .snv, .derivative: .arbitrary
        case let .detrend(p) where !p.replaysVersion1:
            switch inputYUnit {
            case .transmittancePercent, .reflectancePercent: .arbitrary
            default: inputYUnit
            }
        case let .arithmetic(p) where p.operation == .multiply || p.operation == .divide: .arbitrary
        default: inputYUnit
        }
    }

    /// Whether this step always outputs the same `xUnit` it received.
    public var preservesXUnit: Bool {
        switch self {
        case .ramanShift, .pixelCalibration:
            false
        case let .resample(p):
            p.grid == .uniform && p.xUnit == nil
        default:
            true
        }
    }

    /// The `xUnit` produced by applying this step to a spectrum in `inputXUnit`.
    public func outputXUnit(
        from inputXUnit: XUnit?, referenceXUnits: [UUID: XUnit] = [:]
    ) -> XUnit? {
        switch self {
        case let .ramanShift(p):
            p.direction == .toWavelength ? .wavelengthNanometers : .ramanShift
        case let .pixelCalibration(p):
            p.outputUnit
        case let .resample(p):
            switch p.grid {
            case .uniform: p.xUnit ?? inputXUnit
            case .entry: p.referenceEntryID.flatMap { referenceXUnits[$0] }
            }
        default:
            inputXUnit
        }
    }

    /// The parameter format version this app writes for the step's kind.
    public var version: Int {
        switch self {
        case let .baselineLinear(p): p.formatVersion
        case let .baselineAdaptive(p): p.formatVersion
        case let .baselineScattering(p): p.formatVersion
        case let .normalize(p): p.formatVersion
        case let .smoothMovingAverage(p): p.formatVersion
        case let .smoothSavitzkyGolay(p): p.formatVersion
        case let .cutRange(p): p.formatVersion
        case let .scaleShift(p): p.formatVersion
        case let .arithmetic(p): p.formatVersion
        case let .derivative(p): p.formatVersion
        case let .absorbanceTransmittance(p): p.formatVersion
        case let .baselineAsLS(p): p.formatVersion
        case let .baselineArPLS(p): p.formatVersion
        case let .smoothPercentile(p): p.formatVersion
        case let .smoothSimple(p): p.formatVersion
        case let .align(p): p.formatVersion
        case let .ramanShift(p): p.formatVersion
        case let .pixelCalibration(p): p.formatVersion
        case let .referenceCorrection(p): p.formatVersion
        case let .snv(p): p.formatVersion
        case let .msc(p): p.formatVersion
        case let .detrend(p): p.formatVersion
        case let .resample(p): p.formatVersion
        case let .removeSpikes(p): p.formatVersion
        case let .removePeak(p): p.formatVersion
        case let .merge(p): p.formatVersion
        case let .smoothBaselineSelective(p): p.formatVersion
        case let .sensitivityCorrection(p): p.formatVersion
        }
    }

    fileprivate func encodePayload<Key: CodingKey>(
        to container: inout KeyedEncodingContainer<Key>, forKey key: Key
    ) throws {
        switch self {
        case .baselineLinear(let p): try container.encode(p, forKey: key)
        case .baselineAdaptive(let p): try container.encode(p, forKey: key)
        case .baselineScattering(let p): try container.encode(p, forKey: key)
        case .normalize(let p): try container.encode(p, forKey: key)
        case .smoothMovingAverage(let p): try container.encode(p, forKey: key)
        case .smoothSavitzkyGolay(let p): try container.encode(p, forKey: key)
        case .cutRange(let p): try container.encode(p, forKey: key)
        case .scaleShift(let p): try container.encode(p, forKey: key)
        case .arithmetic(let p): try container.encode(p, forKey: key)
        case .derivative(let p): try container.encode(p, forKey: key)
        case .absorbanceTransmittance(let p): try container.encode(p, forKey: key)
        case .baselineAsLS(let p): try container.encode(p, forKey: key)
        case .baselineArPLS(let p): try container.encode(p, forKey: key)
        case .smoothPercentile(let p): try container.encode(p, forKey: key)
        case .smoothSimple(let p): try container.encode(p, forKey: key)
        case .align(let p): try container.encode(p, forKey: key)
        case .ramanShift(let p): try container.encode(p, forKey: key)
        case .pixelCalibration(let p): try container.encode(p, forKey: key)
        case .referenceCorrection(let p): try container.encode(p, forKey: key)
        case .snv(let p): try container.encode(p, forKey: key)
        case .msc(let p): try container.encode(p, forKey: key)
        case .detrend(let p): try container.encode(p, forKey: key)
        case .resample(let p): try container.encode(p, forKey: key)
        case .removeSpikes(let p): try container.encode(p, forKey: key)
        case .removePeak(let p): try container.encode(p, forKey: key)
        case .merge(let p): try container.encode(p, forKey: key)
        case .smoothBaselineSelective(let p): try container.encode(p, forKey: key)
        case .sensitivityCorrection(let p): try container.encode(p, forKey: key)
        }
    }

    fileprivate static func decode<Key: CodingKey>(
        kind: ProcessingKind, version: Int,
        from container: KeyedDecodingContainer<Key>, forKey key: Key
    ) throws -> ProcessingParameters {
        func payload<P: StepParameters>(_ type: P.Type) throws -> P {
            guard version <= P.currentVersion else {
                throw DecodingError.dataCorruptedError(
                    forKey: key, in: container,
                    debugDescription: "\(kind.rawValue) parameters are version \(version); this app reads up to version \(P.currentVersion)."
                )
            }
            guard version >= 1 else {
                throw DecodingError.dataCorruptedError(
                    forKey: key, in: container,
                    debugDescription: "\(kind.rawValue) parameters have invalid version \(version)."
                )
            }
            // Older payloads whose JSON shape still decodes as `P` adapt through
            // `StepParameters.adapted(fromParametersVersion:)`; kinds whose layout
            // changed decode their legacy `Version1` struct below.
            let decoded = try container.decode(P.self, forKey: key)
            return version < P.currentVersion ? decoded.adapted(fromParametersVersion: version) : decoded
        }

        switch kind {
        case .baselineLinear: return .baselineLinear(try payload(LinearBaselineParameters.self))
        case .baselineAdaptive:
            if version == 1 {
                let old = try container.decode(AdaptiveBaselineParameters.Version1.self, forKey: key)
                return .baselineAdaptive(.legacy(windowWidth: old.coarseness, offset: old.offset))
            }
            return .baselineAdaptive(try payload(AdaptiveBaselineParameters.self))
        case .baselineScattering: return .baselineScattering(try payload(ScatteringBaselineParameters.self))
        case .normalize: return .normalize(try payload(NormalizeParameters.self))
        case .smoothMovingAverage:
            if version == 1 {
                let old = try container.decode(MovingAverageParameters.Version1.self, forKey: key)
                return .smoothMovingAverage(MovingAverageParameters(windowPoints: old.windowPoints, ends: .truncate))
            }
            return .smoothMovingAverage(try payload(MovingAverageParameters.self))
        case .smoothSavitzkyGolay:
            if version == 1 {
                let old = try container.decode(SavitzkyGolayParameters.Version1.self, forKey: key)
                return .smoothSavitzkyGolay(SavitzkyGolayParameters(
                    windowPoints: old.windowPoints, polynomialOrder: old.polynomialOrder, ends: .truncate))
            }
            return .smoothSavitzkyGolay(try payload(SavitzkyGolayParameters.self))
        case .cutRange: return .cutRange(try payload(CutRangeParameters.self))
        case .scaleShift: return .scaleShift(try payload(ScaleShiftParameters.self))
        case .arithmetic: return .arithmetic(try payload(ArithmeticParameters.self))
        case .derivative: return .derivative(try payload(DerivativeParameters.self))
        case .absorbanceTransmittance: return .absorbanceTransmittance(try payload(AbsorbanceTransmittanceParameters.self))
        case .baselineAsLS: return .baselineAsLS(try payload(AsLSBaselineParameters.self))
        case .baselineArPLS: return .baselineArPLS(try payload(ArPLSBaselineParameters.self))
        case .smoothPercentile: return .smoothPercentile(try payload(PercentileFilterParameters.self))
        case .smoothSimple: return .smoothSimple(try payload(SimpleSmoothParameters.self))
        case .align: return .align(try payload(AlignParameters.self))
        case .ramanShift: return .ramanShift(try payload(RamanShiftParameters.self))
        case .pixelCalibration: return .pixelCalibration(try payload(PixelCalibrationParameters.self))
        case .referenceCorrection: return .referenceCorrection(try payload(ReferenceCorrectionParameters.self))
        case .snv: return .snv(try payload(SNVParameters.self))
        case .msc: return .msc(try payload(MSCParameters.self))
        case .detrend: return .detrend(try payload(DetrendParameters.self))
        case .resample: return .resample(try payload(ResampleParameters.self))
        case .removeSpikes: return .removeSpikes(try payload(SpikeRemovalParameters.self))
        case .removePeak: return .removePeak(try payload(PeakRemovalParameters.self))
        case .merge: return .merge(try payload(MergeParameters.self))
        case .smoothBaselineSelective: return .smoothBaselineSelective(try payload(BaselineSelectiveSmoothParameters.self))
        case .sensitivityCorrection: return .sensitivityCorrection(try payload(SensitivityCorrectionParameters.self))
        }
    }
}
