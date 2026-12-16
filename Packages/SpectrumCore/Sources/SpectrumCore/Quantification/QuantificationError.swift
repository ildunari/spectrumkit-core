/// Why a quantification step could not run.
public enum QuantificationError: Error, Equatable, Sendable {
    /// A band's range does not overlap the spectrum at all.
    case bandOutsideData(name: String, range: ClosedRange<Double>, available: ClosedRange<Double>)
    /// A calibration standard does not cover a band's whole range.
    case standardBandClipped(name: String)
    /// A ratio's denominator band measured exactly zero.
    case zeroDenominator(name: String)
    /// Fewer standards than the model needs (`needed` is the minimum).
    case tooFewStandards(count: Int, needed: Int)
    /// Every standard has the same concentration, so no slope can be found.
    case noConcentrationSpread
    /// Every standard gives the same response (or spectrum), so it carries no information.
    case noResponseSpread
    /// The fitted slope is zero, so a response cannot be turned back into a concentration.
    case zeroSlope
    /// A value that must be a finite number is not (a concentration, response or setting).
    case nonFiniteValue(String)
    /// Spectra for a model must share the model's x and y units.
    case unitMismatch(expected: String, found: String)
    /// A spectrum does not cover the model's x ranges.
    case spectrumDoesNotCoverModel(name: String, needed: ClosedRange<Double>, available: ClosedRange<Double>)
    /// A row passed to a PLS model has a different number of values than the model has variables.
    case wrongVariableCount(expected: Int, found: Int)
    /// A saved method is internally inconsistent (a damaged or hand-edited file).
    case invalidMethod(String)
    /// The ranges chosen for a multivariate model hold no points.
    case noPointsInRanges
    /// More components were asked for than the data allow.
    case tooManyComponents(requested: Int, maximum: Int)
    /// The task building the model was cancelled before it finished (the inputs
    /// changed, or the window closed).
    case invalidSampleGroups(String)
    case preprocessingMismatch(String)
    /// External-test or validation inputs that cannot be evaluated as declared
    /// (a missing reference, inconsistent replicate references, calibration spectra
    /// that do not reproduce the saved method).
    case invalidValidationInput(String)
    case cancelled
}

extension QuantificationError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .bandOutsideData(let name, let range, let available):
            "Band \(name.isEmpty ? "" : "\"\(name)\" ")\(range.lowerBound)…\(range.upperBound) lies outside the spectrum (\(available.lowerBound)…\(available.upperBound))."
        case .standardBandClipped(let name):
            "Standard \"\(name)\" does not cover the whole band range; narrow the band or drop the standard."
        case .zeroDenominator(let name):
            "The ratio's denominator band\(name.isEmpty ? "" : " \"\(name)\"") measured zero."
        case .tooFewStandards(let count, let needed):
            "Needs at least \(needed) standards; got \(count)."
        case .noConcentrationSpread:
            "Every standard has the same concentration, so there is no slope to fit."
        case .noResponseSpread:
            "Every standard gives the same response, so the calibration carries no information."
        case .zeroSlope:
            "The calibration slope is zero, so responses cannot be turned into concentrations."
        case .nonFiniteValue(let what):
            "\(what) must be a finite number."
        case .unitMismatch(let expected, let found):
            "The model was built on \(expected) spectra; this one is \(found). Convert it first."
        case .spectrumDoesNotCoverModel(let name, let needed, let available):
            "\"\(name)\" covers \(available.lowerBound)…\(available.upperBound) but the model needs \(needed.lowerBound)…\(needed.upperBound)."
        case .wrongVariableCount(let expected, let found):
            "The model has \(expected) variables; the row has \(found) values."
        case .invalidMethod(let reason):
            "The method is damaged: \(reason)."
        case .noPointsInRanges:
            "The chosen x ranges contain no data points."
        case .tooManyComponents(let requested, let maximum):
            "Asked for \(requested) components; these standards allow at most \(maximum)."
        case .invalidSampleGroups(let reason):
            "Invalid sample grouping: \(reason)."
        case .preprocessingMismatch(let reason):
            "Preprocessing does not match the saved calibration: \(reason)."
        case .invalidValidationInput(let reason):
            "Cannot evaluate the method as declared: \(reason)."
        case .cancelled:
            "The calculation was cancelled."
        }
    }
}
