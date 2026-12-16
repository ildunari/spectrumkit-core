import Foundation

/// Runs stored history steps with the processing tools in this folder.
///
/// Where a stored parameter struct leaves a choice open, this applier picks:
/// - Moving average steps use rectangular weights.
/// - Derivative steps with a smoothing window use a quadratic Savitzky–Golay fit
///   (cubic or quartic for third and fourth derivatives); with Spectragryph
///   smoothing, its pre-smoothing; otherwise finite differences.
/// - Arithmetic steps with several operands apply the operation one operand at a time,
///   in order (a − b − c for subtract). Average takes the mean of this spectrum and
///   all operands, Median their median.
/// - Merge steps join the operands on one at a time, in order.
/// - Cross-correlation alignment steps read their reference from `operands`, like
///   Combine steps.
/// - Reference correction steps read their reference and dark from `operands`.
/// - MSC steps with several references correct against their mean; MSC and
///   resampling onto another entry's grid read that entry from `operands`.
/// - Sensitivity correction steps read their correction curve from `operands`.
public struct ProcessingStepApplier: StepApplier {
    public init() {}

    public func apply(
        _ step: ProcessingStep,
        to spectrum: Spectrum,
        operands: [UUID: Spectrum]
    ) throws -> Spectrum {
        switch step.parameters {
        case let .baselineLinear(p):
            return try spectrum.subtractingLinearBaseline(anchors: p.anchors.map { LinearBaselineAnchor(x: $0) })
        case let .baselineAdaptive(p):
            return try spectrum.subtractingAdaptiveBaseline(p)
        case let .baselineAsLS(p):
            return try spectrum.subtractingAsLSBaseline(p)
        case let .baselineArPLS(p):
            return try spectrum.subtractingArPLSBaseline(p)
        case let .baselineScattering(p):
            return try spectrum.subtractingScatteringBaseline(p)
        case let .normalize(p):
            return try spectrum.normalized(p.method(on: spectrum.xUnit))
        case let .smoothMovingAverage(p):
            return try spectrum.smoothed(.movingAverage(window: p.windowPoints, ends: p.ends))
        case let .smoothSavitzkyGolay(p):
            return try spectrum.smoothed(.savitzkyGolay(
                window: p.windowPoints, polynomialOrder: p.polynomialOrder, ends: p.ends))
        case let .smoothPercentile(p):
            return try spectrum.smoothed(.percentile(window: p.windowPoints, percent: p.percent))
        case let .smoothBaselineSelective(p):
            return try spectrum.smoothedBaselineSelective(p)
        case .smoothSimple:
            return try spectrum.smoothed(.simple)
        case let .cutRange(p):
            return p.keepInside ? try spectrum.cut(to: p.range) : try spectrum.removing(p.range)
        case let .scaleShift(p):
            return try spectrum.scaledAndShifted(p)
        case let .arithmetic(p):
            return try Self.combine(spectrum, p, operands: operands)
        case let .derivative(p):
            return try spectrum.derivative(order: p.order, method: p.method)
        case let .absorbanceTransmittance(p):
            return try spectrum.converted(to: p.target)
        case let .align(p):
            return try spectrum.aligned(p, reference: Self.alignReference(p, operands: operands))
        case let .ramanShift(p):
            return try spectrum.ramanShifted(p)
        case let .pixelCalibration(p):
            return try spectrum.pixelCalibrated(p)
        case let .referenceCorrection(p):
            guard let reference = operands[p.referenceEntryID] else { throw ProcessingError.missingOperand(p.referenceEntryID) }
            var dark: Spectrum?
            if let id = p.darkEntryID {
                guard let operand = operands[id] else { throw ProcessingError.missingOperand(id) }
                dark = operand
            }
            return try spectrum.referenceCorrected(p, reference: reference, dark: dark)
        case let .snv(p):
            return try spectrum.standardNormalVariate(range: p.range)
        case let .msc(p):
            return try Self.msc(spectrum, p, operands: operands)
        case let .detrend(p):
            return try spectrum.detrended(p)
        case let .resample(p):
            return try Self.resample(spectrum, p, operands: operands)
        case let .removeSpikes(p):
            return try spectrum.removingSpikes(p)
        case let .removePeak(p):
            return try spectrum.removingPeak(p)
        case let .merge(p):
            guard !p.operandEntryIDs.isEmpty else {
                throw ProcessingError.invalidParameter("a merge step needs at least one other spectrum")
            }
            var result = spectrum
            for id in p.operandEntryIDs {
                guard let other = operands[id] else { throw ProcessingError.missingOperand(id) }
                if p.replaysVersion1 {
                    result = try result.mergedLegacyV1(with: other, overlap: p.overlap, scalesToMatch: p.scalesToMatch)
                } else {
                    result = try result.merged(with: other, overlap: p.overlap, scalesToMatch: p.scalesToMatch)
                }
            }
            return result
        case let .sensitivityCorrection(p):
            guard let reference = operands[p.referenceEntryID] else { throw ProcessingError.missingOperand(p.referenceEntryID) }
            return try spectrum.sensitivityCorrected(p, reference: reference)
        }
    }

    /// Like `apply`; an Align step also returns the estimate it moved the spectrum
    /// by, from the same search.
    public func applyMeasuringAlignment(
        _ step: ProcessingStep,
        to spectrum: Spectrum,
        operands: [UUID: Spectrum]
    ) throws -> (spectrum: Spectrum, alignment: AlignmentEstimate?) {
        guard case let .align(p) = step.parameters else {
            return (try apply(step, to: spectrum, operands: operands), nil)
        }
        let result = try spectrum.alignedMeasuring(p, reference: Self.alignReference(p, operands: operands))
        return (result.spectrum, result.estimate)
    }

    /// A cross-correlation step's reference, from `operands`; nil for a reference peak.
    static func alignReference(_ p: AlignParameters, operands: [UUID: Spectrum]) throws(ProcessingError) -> Spectrum? {
        guard p.method == .crossCorrelation else { return nil }
        guard let id = p.referenceEntryID else {
            throw .invalidParameter("cross-correlation alignment needs a reference spectrum")
        }
        guard let operand = operands[id] else { throw .missingOperand(id) }
        return operand
    }

    static func combine(
        _ spectrum: Spectrum,
        _ parameters: ArithmeticParameters,
        operands: [UUID: Spectrum]
    ) throws(ProcessingError) -> Spectrum {
        guard !parameters.operandEntryIDs.isEmpty else {
            throw .invalidParameter("an arithmetic step needs at least one other spectrum")
        }
        var others = [Spectrum]()
        for id in parameters.operandEntryIDs {
            guard let other = operands[id] else { throw .missingOperand(id) }
            if parameters.grid == .requireShared, other.xValues != spectrum.xValues {
                throw .gridMismatch
            }
            others.append(other)
        }

        let operation: SpectrumOperation
        switch parameters.operation {
        case .average: return try Spectrum.average(of: [spectrum] + others)
        case .median: return try Spectrum.median(of: [spectrum] + others)
        case .subtract: operation = .subtract
        case .scaledSubtract: operation = .scaledSubtract(factor: parameters.factor)
        case .add: operation = .add
        case .multiply: operation = .multiply
        case .divide: operation = .divide
        }
        var result = spectrum
        for other in others {
            if parameters.replaysVersion1 {
                result = try result.combinedLegacyLinear(with: other, operation)
            } else {
                result = try result.combined(with: other, operation)
            }
        }
        return result
    }
}
