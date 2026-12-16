import ArgumentParser
import Foundation
import SpectrumCore

// MARK: - Baselines

struct BaselineLinearCommand: StepCommand {
    static let kind = ProcessingKind.baselineLinear
    static let configuration = CommandConfiguration(
        commandName: "baseline-linear",
        abstract: "Subtract a straight-line baseline through anchor points on the spectrum."
    )

    @Option(name: .customLong("anchor"), help: "x position the baseline passes through (repeat, at least 2).")
    var anchors: [Double] = []

    @OptionGroup var target: StepTargetOptions

    func validate() throws {
        guard anchors.count >= 2 else { throw ValidationError("Give at least two --anchor positions.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .baselineLinear(LinearBaselineParameters(anchors: anchors))
    }
}

struct BaselineAdaptiveCommand: StepCommand {
    static let kind = ProcessingKind.baselineAdaptive
    static let configuration = CommandConfiguration(
        commandName: "baseline-adaptive",
        abstract: "Subtract the adaptive (rolling minimum, then moving average) baseline."
    )

    @Option(help: "Coarseness in percent (0–100], as in Spectragryph; larger follows the spectrum less closely.")
    var coarseness: Double = AdaptiveBaselineParameters.defaultCoarseness

    @Option(help: "Offset steps from -100 to 100, as in Spectragryph; each step raises the baseline by 0.1% of the y range.")
    var offset: Double = 0

    @OptionGroup var target: StepTargetOptions

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .baselineAdaptive(AdaptiveBaselineParameters(coarseness: coarseness, offset: offset))
    }
}

struct BaselineAsLSCommand: StepCommand {
    static let kind = ProcessingKind.baselineAsLS
    static let configuration = CommandConfiguration(
        commandName: "baseline-asls",
        abstract: "Subtract an asymmetric least-squares (AsLS) baseline."
    )

    @Option(help: "Smoothness λ; FTIR spectra usually need 1e5 to 1e8.")
    var lambda: Double = AsLSBaselineParameters().lambda

    @Option(help: "Weight of points above the baseline, 0 to 1 (0.001 to 0.05 is typical).")
    var p: Double = AsLSBaselineParameters().p

    @Option(name: .customLong("max-iterations"), help: "Reweighting rounds.")
    var maxIterations: Int = AsLSBaselineParameters().maxIterations

    @Option(help: "Stop when the weights change by less than this fraction.")
    var tolerance: Double = AsLSBaselineParameters().tolerance

    @OptionGroup var target: StepTargetOptions

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .baselineAsLS(AsLSBaselineParameters(lambda: lambda, p: p, maxIterations: maxIterations, tolerance: tolerance))
    }
}

struct BaselineArPLSCommand: StepCommand {
    static let kind = ProcessingKind.baselineArPLS
    static let configuration = CommandConfiguration(
        commandName: "baseline-arpls",
        abstract: "Subtract an asymmetrically reweighted penalized least-squares (arPLS) baseline."
    )

    @Option(help: "Smoothness λ; larger is stiffer.")
    var lambda: Double = ArPLSBaselineParameters().lambda

    @Option(name: .customLong("max-iterations"), help: "Reweighting rounds.")
    var maxIterations: Int = ArPLSBaselineParameters().maxIterations

    @Option(help: "Stop when the weights change by less than this fraction.")
    var tolerance: Double = ArPLSBaselineParameters().tolerance

    @OptionGroup var target: StepTargetOptions

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .baselineArPLS(ArPLSBaselineParameters(lambda: lambda, maxIterations: maxIterations, tolerance: tolerance))
    }
}

struct BaselineScatteringCommand: StepCommand {
    static let kind = ProcessingKind.baselineScattering
    static let configuration = CommandConfiguration(
        commandName: "baseline-scattering",
        abstract: "Subtract a scattering baseline a + c·x^n fitted through anchor points (n = 4 for Rayleigh scattering in wavenumber)."
    )

    @Option(name: .customLong("anchor"), help: "x position the curve is fitted through (repeat, at least 2; with more it is a least-squares fit).")
    var anchors: [Double] = []

    @Option(help: "Power of x in the curve: 4 for Rayleigh scattering in wavenumber, 2 or 3 for larger particles, negative on a wavelength axis.")
    var exponent: Double = 4

    @OptionGroup var target: StepTargetOptions

    func validate() throws {
        guard anchors.count >= 2 else { throw ValidationError("Give at least two --anchor positions.") }
        guard exponent.isFinite, exponent != 0 else { throw ValidationError("--exponent must be a number other than 0.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .baselineScattering(ScatteringBaselineParameters(anchors: anchors, exponent: exponent))
    }
}

