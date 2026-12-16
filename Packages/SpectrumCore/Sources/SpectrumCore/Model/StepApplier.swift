import Foundation

/// Runs one processing step on a spectrum.
///
/// The Processing module implements this with the actual math. The model only
/// knows the order to run steps in, so tests and the app can swap in a fake.
public protocol StepApplier: Sendable {
    /// Returns a new spectrum; never edits `spectrum`.
    ///
    /// - Parameter operands: other entries' processed spectra, by entry id, for
    ///   arithmetic steps. Other kinds ignore it.
    func apply(
        _ step: ProcessingStep,
        to spectrum: Spectrum,
        operands: [UUID: Spectrum]
    ) throws -> Spectrum

    /// ``apply(_:to:operands:)``, plus what an Align step measured, so a preview can
    /// show the shift without searching again. The default measures nothing.
    func applyMeasuringAlignment(
        _ step: ProcessingStep,
        to spectrum: Spectrum,
        operands: [UUID: Spectrum]
    ) throws -> (spectrum: Spectrum, alignment: AlignmentEstimate?)
}

extension StepApplier {
    public func applyMeasuringAlignment(
        _ step: ProcessingStep,
        to spectrum: Spectrum,
        operands: [UUID: Spectrum]
    ) throws -> (spectrum: Spectrum, alignment: AlignmentEstimate?) {
        (try apply(step, to: spectrum, operands: operands), nil)
    }
}

extension SpectrumEntry {
    /// The spectrum with every enabled history step applied in order.
    public func processedSpectrum(
        using applier: some StepApplier,
        operands: [UUID: Spectrum] = [:]
    ) throws -> Spectrum {
        try history
            .filter(\.isEnabled)
            .reduce(spectrum) { current, step in
                try applier.apply(step, to: current, operands: operands)
            }
    }
}
