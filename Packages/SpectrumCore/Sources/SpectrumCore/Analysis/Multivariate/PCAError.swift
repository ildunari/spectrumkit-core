/// Why a principal component analysis or a projection onto a saved model could not run.
public enum PCAError: Error, Equatable, Sendable {
    /// Fewer spectra than the analysis needs.
    case tooFewSpectra(count: Int, needed: Int)
    /// Spectra must share x and y units; nothing is converted.
    case unitMismatch(name: String, expected: String, found: String)
    /// With ``PCAGridPolicy/requireCommon``: the spectrum's x values inside the
    /// selected channels are not the model's.
    case gridMismatch(name: String, detail: String)
    /// The spectrum does not cover the model's grid, so its channels cannot all be read.
    case outsideModelGrid(name: String, needed: ClosedRange<Double>, available: ClosedRange<Double>)
    /// The spectrum repeats an x value inside the selected channels.
    case duplicateX(name: String, x: Double)
    /// The range and exclusions leave no channels, or the range is not valid.
    case noChannels
    case invalidRange(String)
    /// More components than the data support (after centring: at most n − 1, and no
    /// more than the numerical rank).
    case tooManyComponents(requested: Int, maximum: Int)
    /// Every spectrum is the same after preprocessing, so there is no variance to analyse.
    case noVariance
    /// The row pretreatment failed for one spectrum (SNV of a flat row, normalization by zero).
    case pretreatmentFailed(name: String, reason: String)
    /// A value is not finite after preprocessing.
    case nonFiniteValue(name: String)
    /// The singular value decomposition did not converge in its sweep limit.
    case didNotConverge
    /// A saved model is internally inconsistent (damaged or hand-edited).
    case invalidModel(String)
    case cancelled
}

extension PCAError: CustomStringConvertible {
    public var description: String {
        switch self {
        case let .tooFewSpectra(count, needed):
            "PCA needs at least \(needed) spectra; got \(count)."
        case let .unitMismatch(name, expected, found):
            "\"\(name)\" is in \(found) but the analysis uses \(expected). Convert it first; nothing is converted automatically."
        case let .gridMismatch(name, detail):
            "\"\(name)\" is not on the common measured grid (\(detail)). Resample it first, or allow interpolation explicitly."
        case let .outsideModelGrid(name, needed, available):
            "\"\(name)\" covers \(available.lowerBound)…\(available.upperBound) but the model's grid needs \(needed.lowerBound)…\(needed.upperBound); it lies outside the model's grid."
        case let .duplicateX(name, x):
            "\"\(name)\" has more than one point at x = \(x)."
        case .noChannels:
            "The range and exclusions leave no data points."
        case let .invalidRange(reason):
            "Invalid range: \(reason)."
        case let .tooManyComponents(requested, maximum):
            "Asked for \(requested) components; these spectra support at most \(maximum)."
        case .noVariance:
            "Every spectrum is the same after preprocessing, so there is no variance to analyse."
        case let .pretreatmentFailed(name, reason):
            "Preprocessing \"\(name)\" failed: \(reason)."
        case let .nonFiniteValue(name):
            "\"\(name)\" has a value that is not a finite number after preprocessing."
        case .didNotConverge:
            "The singular value decomposition did not converge."
        case let .invalidModel(reason):
            "The PCA model is damaged: \(reason)."
        case .cancelled:
            "The calculation was cancelled."
        }
    }
}
