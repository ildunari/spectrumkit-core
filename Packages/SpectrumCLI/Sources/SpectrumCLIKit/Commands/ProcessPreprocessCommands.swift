import ArgumentParser
import Foundation
import SpectrumCore

// MARK: - Chemometric preprocessing

/// `spectrumkit process snv`: standard normal variate.
struct SNVCommand: StepCommand {
    static let kind = ProcessingKind.snv
    static let configuration = CommandConfiguration(
        commandName: "snv",
        abstract: "Standard normal variate: y' = (y − mean) / sd, with the sample standard deviation (n − 1).",
        discussion: """
        Barnes et al. 1989. With --range the mean and sd come from that x range only; \
        every point is corrected either way. The result is unitless.
        """
    )

    @Option(help: "x range the mean and sd are measured over, as low:high. Default: whole spectrum.")
    var range: RangeArgument?

    @OptionGroup var target: StepTargetOptions

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .snv(SNVParameters(range: range?.range))
    }
}

/// `spectrumkit process msc`: multiplicative scatter correction against a reference.
struct MSCCommand: StepCommand {
    static let kind = ProcessingKind.msc
    static let configuration = CommandConfiguration(
        commandName: "msc",
        abstract: "Multiplicative scatter correction: fit y ≈ a + b × reference, then y' = (y − a) / b.",
        discussion: """
        Geladi et al. 1985. --reference takes a file, or with a project input, the name \
        or id of another spectrum in it (which then keeps its own history and is not \
        corrected). Several references, or a file with several spectra, are averaged \
        point by point first. The reference is linearly interpolated onto each \
        spectrum's x values; with --range, a and b are fitted over that x range only.
        """
    )

    @Option(name: .customLong("reference"), help: "The reference spectrum (repeatable; several are averaged).")
    var references: [String] = []

    @Option(help: "x range a and b are fitted over, as low:high. Default: wherever the spectra overlap.")
    var range: RangeArgument?

    @OptionGroup var target: StepTargetOptions

    var operandReferences: [String] { references }
    var allowsMultipleSpectraPerOperand: Bool { true }

    var skipsOperandTargets: Bool { true }

    func validate() throws {
        guard !references.isEmpty else { throw ValidationError("Give a --reference spectrum.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .msc(MSCParameters(referenceEntryIDs: operandIDs, range: range?.range))
    }
}

/// `spectrumkit process detrend`: subtract a least-squares polynomial.
struct DetrendCommand: StepCommand {
    static let kind = ProcessingKind.detrend
    static let configuration = CommandConfiguration(
        commandName: "detrend",
        abstract: "Subtract a least-squares polynomial in x (order 0–3; 1 removes a global slope).",
        discussion: "With --range the polynomial is fitted to that x range and subtracted from every point."
    )

    @Option(help: "Polynomial order, 0 to 3.")
    var order: Int = 1

    @Option(help: "x range the polynomial is fitted over, as low:high. Default: whole spectrum.")
    var range: RangeArgument?

    @OptionGroup var target: StepTargetOptions

    func validate() throws {
        guard DetrendParameters.orders.contains(order) else { throw ValidationError("--order must be 0 to 3.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .detrend(DetrendParameters(order: order, range: range?.range))
    }
}

// MARK: - Resampling

/// `spectrumkit process resample`: interpolate onto a new grid.
struct ResampleCommand: StepCommand {
    static let kind = ProcessingKind.resample
    static let configuration = CommandConfiguration(
        commandName: "resample",
        abstract: "Interpolate onto an evenly spaced grid, or onto another spectrum's x values.",
        discussion: """
        Give --start and --end with --step or --points, or --onto a file or project \
        spectrum. Grid points outside a spectrum's x range are dropped, never \
        extrapolated. --grid-unit lays the grid out in another x unit (wavenumber, nm, µm, eV, \
        keV or THz), converting each spectrum first; --onto uses the other spectrum's unit. \
        y values are interpolated as they are.
        """
    )

    enum Method: String, ExpressibleByArgument, CaseIterable {
        case linear, spline

        var value: ResampleParameters.Method { self == .linear ? .linear : .cubicSpline }
    }

    @Option(help: "First x of the grid (may be above --end for a descending grid).")
    var start: Double?

    @Option(help: "Last x of the grid.")
    var end: Double?

    @Option(help: "Grid spacing, above 0.")
    var step: Double?

    @Option(help: "Number of grid points from --start to --end, both included.")
    var points: Int?

    @Option(help: "Use this spectrum's x values instead: a file, or a spectrum in the input project.")
    var onto: String?

    @Option(help: "linear or spline (natural cubic spline).")
    var method: Method = .linear

    @Option(name: .customLong("grid-unit"), help: "x unit of the grid and the result: wavenumber, nm, um, ev, kev or thz. Default: each spectrum's own.")
    var gridUnit: XUnitArgument?

    @OptionGroup var target: StepTargetOptions

    var operandReferences: [String] { onto.map { [$0] } ?? [] }

    var skipsOperandTargets: Bool { true }

    func validate() throws {
        if onto != nil {
            guard start == nil, end == nil, step == nil, points == nil, gridUnit == nil else {
                throw ValidationError("--onto takes the other spectrum's grid and unit; leave out --start, --end, --step, --points and --grid-unit.")
            }
            return
        }
        guard start != nil, end != nil else { throw ValidationError("Give --start and --end (with --step or --points), or --onto.") }
        guard (step == nil) != (points == nil) else { throw ValidationError("Give either --step or --points.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        guard onto != nil else {
            return .resample(ResampleParameters(
                grid: .uniform, method: method.value, start: start, end: end, step: step,
                pointCount: points, xUnit: gridUnit?.unit))
        }
        guard operandIDs.count == 1 else {
            throw CLIError("--onto must name exactly one spectrum; it named \(operandIDs.count).")
        }
        return .resample(.onto(operandIDs[0], method: method.value))
    }
}
