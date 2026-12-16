import Foundation

/// Why a spectrum could not be unmixed.
public enum UnmixingError: Error, Equatable, Sendable {
    /// No reference spectra were given.
    case noComponents
    /// More references than ``UnmixingOptions/maximumComponents``.
    case tooManyComponents(Int)
    /// An option is out of range; the string says which and the rule.
    case invalidOption(String)
    /// A reference's x or y unit has no conversion to the sample's; the string says which.
    case incompatibleUnits(String)
    /// The sample, the region and the references share no x range.
    case noOverlap
    /// The fit grid has `available` points but the model needs more than `needed`.
    case tooFewPoints(needed: Int, available: Int)
    /// This reference is zero everywhere on the fit grid, so it cannot be scaled.
    case flatComponent(String)
    /// The named spectrum (the sample or a reference) has %T at or below zero at
    /// this x (in the sample's x unit), so it has no absorbance there. Nothing is
    /// clipped silently, matching ``Spectrum/converted(to:)``. The sample is checked
    /// inside the fitted range only; a reference everywhere, since it is converted
    /// before it is interpolated.
    case nonPositiveTransmittance(spectrum: String, x: Double)
    /// Reading a reference on the fit grid failed.
    case processing(ProcessingError)
}

extension UnmixingError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .noComponents: "Give at least one reference spectrum to unmix into."
        case let .tooManyComponents(count):
            "\(count) reference spectra is more than the \(UnmixingOptions.maximumComponents) a single-spectrum fit allows."
        case let .invalidOption(message): "Invalid unmixing option: \(message)."
        case let .incompatibleUnits(message): "Incompatible units: \(message)."
        case .noOverlap: "The sample, the region and the reference spectra have no x range in common."
        case let .tooFewPoints(needed, available):
            "The fit range has \(available) points; this model needs more than \(needed)."
        case let .flatComponent(name): "Reference \"\(name)\" is zero everywhere in the fit range."
        case let .nonPositiveTransmittance(spectrum, x):
            "\"\(spectrum)\" has %T at or below zero at x = \(SpectralUnmixing.format(x)), where absorbance is undefined; clip or cut it first."
        case let .processing(error): "Could not read a reference on the sample's grid: \(error)."
        }
    }
}
