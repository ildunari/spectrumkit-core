import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit process smooth-baseline-selective`: Savitzky–Golay smoothing whose
/// window grows toward the baseline.
struct SmoothBaselineSelectiveCommand: StepCommand {
    static let kind = ProcessingKind.smoothBaselineSelective
    static let configuration = CommandConfiguration(
        commandName: "smooth-baseline-selective",
        abstract: "Savitzky–Golay smoothing whose window grows toward low y: hard on the baseline, light on peaks.",
        discussion: """
        Each point's window runs from --min-window at the top of the y range to \
        --max-window at its bottom: with g the smoothing over --min-window, \
        t = clamp((high − g)/(high − low), 0, 1)^gradient and half-width \
        h = h_min + round((h_max − h_min) · t). The y range is --y-range LOW:HIGH, or by \
        default the 10th to 90th percentile of g. Like Spectragryph's baseline-selective \
        smoothing in intent; not yet compared with Spectragryph's output.
        """
    )

    @Option(name: .customLong("min-window"), help: "Window on the peaks, in points (odd).")
    var minWindow: Int = 5

    @Option(name: .customLong("max-window"), help: "Window on the baseline, in points (odd).")
    var maxWindow: Int = 31

    @Option(name: .customLong("order"), help: "Polynomial order, below --min-window.")
    var polynomialOrder: Int = 2

    @Option(help: "How the window grows across the y range: 1 linear, above 1 only close to the baseline.")
    var gradient: Double = 1

    @Option(name: .customLong("y-range"), help: "y range the window is mapped over, as low:high (in absorbance for %T spectra). Default: 10th to 90th percentile.")
    var yRange: RangeArgument?

    @OptionGroup var target: StepTargetOptions

    func validate() throws {
        for (name, window) in [("--min-window", minWindow), ("--max-window", maxWindow)] {
            guard window >= 3, window % 2 == 1 else { throw ValidationError("\(name) must be an odd number of points, at least 3.") }
        }
        guard minWindow <= maxWindow else { throw ValidationError("--min-window cannot be larger than --max-window.") }
        guard polynomialOrder >= 0, polynomialOrder < minWindow else { throw ValidationError("--order must be below --min-window.") }
        guard gradient.isFinite, gradient > 0 else { throw ValidationError("--gradient must be above 0.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .smoothBaselineSelective(BaselineSelectiveSmoothParameters(
            polynomialOrder: polynomialOrder, minWindowPoints: minWindow, maxWindowPoints: maxWindow,
            gradient: gradient, yRange: yRange?.range))
    }
}

/// `spectrumkit process sensitivity-correction`: divide by a correction curve.
struct SensitivityCorrectionCommand: StepCommand {
    static let kind = ProcessingKind.sensitivityCorrection
    static let configuration = CommandConfiguration(
        commandName: "sensitivity-correction",
        abstract: "Divide by a system sensitivity curve (Spectragryph's Correct System Sensitivity).",
        discussion: """
        --reference takes a file, or with a project input, the name or id of another \
        spectrum in it (which does not get the step). The curve is converted to each \
        spectrum's x unit and interpolated linearly onto its x values; it must cover them. \
        --normalize-max divides the curve by its highest value first (inside \
        --max-range when given), so only the shape is corrected. --position-unit says \
        which x unit --max-range is in when it differs from the spectra's own.
        """
    )

    @Option(help: "The correction curve: sensitivity against x.")
    var reference: String

    @Flag(name: .customLong("normalize-max"), help: "Divide the curve by its highest value first.")
    var normalizesToMax = false

    @Option(name: .customLong("max-range"), help: "Where --normalize-max looks for the highest value, as low:high.")
    var maxRange: RangeArgument?

    @Option(name: .customLong("position-unit"), help: "x unit of --max-range: wavenumber, nm, um, ev, kev or thz. Default: each spectrum's own.")
    var positionUnit: XUnitArgument?

    @OptionGroup var target: StepTargetOptions

    var operandReferences: [String] { [reference] }

    var skipsOperandTargets: Bool { true }

    func validate() throws {
        if maxRange != nil && !normalizesToMax { throw ValidationError("--max-range goes with --normalize-max.") }
        if positionUnit != nil && maxRange == nil { throw ValidationError("--position-unit goes with --max-range.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        guard operandIDs.count == 1 else { throw CLIError("--reference must name exactly one spectrum.") }
        return .sensitivityCorrection(SensitivityCorrectionParameters(
            referenceEntryID: operandIDs[0], normalizesToMax: normalizesToMax,
            maxRange: maxRange?.range, xUnit: maxRange == nil ? nil : positionUnit?.unit))
    }
}
