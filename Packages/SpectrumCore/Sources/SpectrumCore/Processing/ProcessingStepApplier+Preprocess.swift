import Foundation

/// SNV, MSC, detrend and resample steps (Chemometrics.swift, Resampling.swift).
/// MSC and resampling onto another entry's grid read that entry from `operands`,
/// like Combine steps.
extension ProcessingStepApplier {
    static func msc(
        _ spectrum: Spectrum, _ parameters: MSCParameters, operands: [UUID: Spectrum]
    ) throws(ProcessingError) -> Spectrum {
        guard !parameters.referenceEntryIDs.isEmpty else {
            throw .invalidParameter("MSC needs a reference spectrum")
        }
        var references = [Spectrum]()
        for id in parameters.referenceEntryIDs {
            guard let reference = operands[id] else { throw .missingOperand(id) }
            references.append(reference)
        }
        // Several references: their mean, on the first one's grid.
        let reference = references.count == 1 ? references[0] : try Spectrum.average(of: references)
        return try spectrum.multiplicativeScatterCorrected(reference: reference, range: parameters.range)
    }

    static func resample(
        _ spectrum: Spectrum, _ parameters: ResampleParameters, operands: [UUID: Spectrum]
    ) throws(ProcessingError) -> Spectrum {
        guard parameters.grid == .entry else { return try spectrum.resampled(parameters) }
        guard let id = parameters.referenceEntryID else {
            throw .invalidParameter("resampling onto another spectrum's grid needs that spectrum")
        }
        guard let reference = operands[id] else { throw .missingOperand(id) }
        return try spectrum.resampled(parameters, reference: reference)
    }
}
