import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit process <step>`: one subcommand per SpectrumCore processing step.
struct ProcessCommand: ParsableCommand {
    /// One command per `ProcessingKind`. `CLICoverageTests` fails when a kind has
    /// no command here, so a new processing step cannot ship without one.
    static var stepCommands: [any StepCommand.Type] {
        [
            BaselineLinearCommand.self,
            BaselineAdaptiveCommand.self,
            BaselineAsLSCommand.self,
            BaselineArPLSCommand.self,
            BaselineScatteringCommand.self,
            NormalizeCommand.self,
            SmoothMovingAverageCommand.self,
            SmoothSavitzkyGolayCommand.self,
            SmoothPercentileCommand.self,
            SmoothSimpleCommand.self,
            CutRangeCommand.self,
            ScaleShiftCommand.self,
            ArithmeticCommand.self,
            DerivativeCommand.self,
            ConvertUnitsCommand.self,
            AlignStepCommand.self,
            RamanShiftCommand.self,
            PixelCalibrationCommand.self,
            ReferenceCorrectionCommand.self,
            SNVCommand.self,
            MSCCommand.self,
            DetrendCommand.self,
            ResampleCommand.self,
            RemoveSpikesCommand.self,
            RemovePeakCommand.self,
            MergeCommand.self,
            SmoothBaselineSelectiveCommand.self,
            SensitivityCorrectionCommand.self,
        ]
    }

    static let configuration = CommandConfiguration(
        commandName: "process",
        abstract: "Run a processing step (baseline, normalize, smooth, cut, arithmetic, …) on spectra.",
        discussion: """
        Each step prints the processed spectra as spectra JSON, so steps chain with pipes. \
        With a project as input and --in-place, the step is added to each selected \
        spectrum's history and the project is saved, exactly as if it were applied in the app.
        """,
        subcommands: stepCommands.map { $0 as ParsableCommand.Type } + [ApplyStepsCommand.self]
    )
}

// MARK: - Normalize, smooth, cut, scale

struct NormalizeCommand: StepCommand {
    static let kind = ProcessingKind.normalize
    static let configuration = CommandConfiguration(
        commandName: "normalize",
        abstract: "Scale so a peak, an area, or the value at one x equals a target.",
        discussion: """
        --to peak scales the highest point to --target, or with --at the peak you pick \
        there: the highest point within --window either side of --at (y at --at itself \
        without --window). --to area scales the area over --range (default: the whole \
        spectrum), measured from zero or with --baseline linear from the straight line \
        between the curve at the two ends. --to value scales y at --at. --position-unit \
        says which x unit --at, --window and --range are in when it differs from the \
        spectra's own, as in a recipe run on spectra in nm.
        """
    )

    enum Mode: String, ExpressibleByArgument, CaseIterable {
        case peak, area, value
    }

    enum Baseline: String, ExpressibleByArgument, CaseIterable {
        case zero, linear
    }

    @Option(name: [.customLong("to"), .customLong("mode")], help: "peak, area or value (--mode is the older name).")
    var mode: Mode = .peak

    @Option(help: "Range the highest peak or the area is measured over, as low:high. Default: whole spectrum.")
    var range: RangeArgument?

    @Option(name: .customLong("at"), help: "x of the peak to normalize to (--to peak), or of the value (--to value).")
    var referenceX: Double?

    @Option(help: "--to peak --at X: look for the top within this far either side of X, in x units.")
    var window: Double?

    @Option(help: "--to area: measure from zero (default) or from a linear baseline between the range's ends.")
    var baseline: Baseline?

    @Option(name: .customLong("position-unit"), help: "x unit of --at, --window and --range: wavenumber, nm, um, ev, kev or thz. Default: each spectrum's own.")
    var positionUnit: XUnitArgument?

    @Option(name: .customLong("target"), help: "Value the peak, area or point is scaled to.")
    var targetValue: Double = 1

    @OptionGroup var target: StepTargetOptions

    func validate() throws {
        if mode == .value && referenceX == nil { throw ValidationError("--to value needs --at <x>.") }
        if mode == .value && range != nil { throw ValidationError("--to value takes --at, not --range.") }
        if mode == .area && referenceX != nil { throw ValidationError("--to area takes --range, not --at.") }
        if mode == .peak && referenceX != nil && range != nil {
            throw ValidationError("--to peak takes --at (a peak you pick) or --range (the highest point in it), not both.")
        }
        if window != nil && (mode != .peak || referenceX == nil) { throw ValidationError("--window goes with --to peak --at <x>.") }
        if let window, !(window.isFinite && window >= 0) { throw ValidationError("--window must be zero or more.") }
        if baseline != nil && mode != .area { throw ValidationError("--baseline goes with --to area.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        let mode: NormalizeParameters.Mode = switch self.mode {
        case .peak: .peak
        case .area: .area
        case .value: .value
        }
        return .normalize(NormalizeParameters(
            mode: mode, range: range?.range, referenceX: referenceX, target: targetValue,
            peakWindow: window, areaBaseline: baseline == .linear ? .linear : nil, xUnit: positionUnit?.unit))
    }
}

struct SmoothMovingAverageCommand: StepCommand {
    static let kind = ProcessingKind.smoothMovingAverage
    static let configuration = CommandConfiguration(
        commandName: "smooth-moving-average",
        abstract: "Smooth with a centred moving average.",
        aliases: ["smooth-ma"]
    )

    @Option(help: "Window width in points (odd).")
    var window: Int = 5

    @OptionGroup var target: StepTargetOptions

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .smoothMovingAverage(MovingAverageParameters(windowPoints: window))
    }
}

struct SmoothSavitzkyGolayCommand: StepCommand {
    static let kind = ProcessingKind.smoothSavitzkyGolay
    static let configuration = CommandConfiguration(
        commandName: "smooth-savitzky-golay",
        abstract: "Smooth with a Savitzky–Golay filter.",
        aliases: ["smooth-sg"]
    )

    @Option(help: "Window width in points (odd).")
    var window: Int = 11

    @Option(name: .customLong("order"), help: "Polynomial order, below the window width.")
    var polynomialOrder: Int = 2

    @OptionGroup var target: StepTargetOptions

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .smoothSavitzkyGolay(SavitzkyGolayParameters(windowPoints: window, polynomialOrder: polynomialOrder))
    }
}

struct SmoothPercentileCommand: StepCommand {
    static let kind = ProcessingKind.smoothPercentile
    static let configuration = CommandConfiguration(
        commandName: "smooth-percentile",
        abstract: "Replace each point by a percentile of its window, like Spectragryph's percentile filter.",
        discussion: "--percent 0 is a rolling minimum, 50 a median, 100 a rolling maximum."
    )

    @Option(help: "Window width in points (odd).")
    var window: Int = 5

    @Option(help: "Percentile, 0 to 100.")
    var percent: Double = 50

    @OptionGroup var target: StepTargetOptions

    func validate() throws {
        guard (0...100).contains(percent) else { throw ValidationError("--percent must be between 0 and 100.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .smoothPercentile(PercentileFilterParameters(windowPoints: window, percent: percent))
    }
}

struct SmoothSimpleCommand: StepCommand {
    static let kind = ProcessingKind.smoothSimple
    static let configuration = CommandConfiguration(
        commandName: "smooth-simple",
        abstract: "Spectragryph's Simple Smooth: a quadratic Savitzky–Golay over 5 x-axis units (5 cm⁻¹ on wavenumbers) either side of each point."
    )

    @OptionGroup var target: StepTargetOptions

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .smoothSimple(SimpleSmoothParameters())
    }
}

struct CutRangeCommand: StepCommand {
    static let kind = ProcessingKind.cutRange
    static let configuration = CommandConfiguration(
        commandName: "cut",
        abstract: "Keep only an x range, or remove it with --remove. --auto keeps each spectrum minus its noisy ends."
    )

    @Option(help: "x range as low:high.")
    var range: RangeArgument?

    @Flag(help: "Remove the points inside the range instead of keeping them.")
    var remove = false

    @Flag(help: "Trim each spectrum's noisy ends (such as a detector-cutoff spike) instead of giving --range. A spectrum with clean ends is kept whole.")
    var auto = false

    @OptionGroup var target: StepTargetOptions

    func validate() throws {
        switch (range, auto) {
        case (nil, false): throw ValidationError("Give --range LOW:HIGH, or --auto to trim noisy ends.")
        case (.some, true): throw ValidationError("Give --range or --auto, not both.")
        default: break
        }
        if auto, remove { throw ValidationError("--auto keeps the clean middle; it does not combine with --remove.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        guard let range else { throw CLIError("--auto needs a spectrum to measure.") }
        return .cutRange(CutRangeParameters(range: range.range, keepInside: !remove))
    }

    func parameters(operandIDs: [UUID], for spectrum: Spectrum) throws -> ProcessingParameters {
        guard auto else { return try parameters(operandIDs: operandIDs) }
        return .cutRange(CutRangeParameters(range: spectrum.noiseFreeRange() ?? spectrum.xRange, keepInside: true))
    }
}

struct ScaleShiftCommand: StepCommand {
    static let kind = ProcessingKind.scaleShift
    static let configuration = CommandConfiguration(
        commandName: "scale-shift",
        abstract: "y' = y × y-scale + y-shift and x' = pivot + (x − pivot) × x-scale + x-shift.",
        discussion: """
        --x-scale stretches (above 1) or compresses (below 1) x about --x-pivot, which \
        stays in place (default 0, as Spectragryph's x Offset/Stretch multiplies x). \
        --position-unit says which x unit --x-pivot is in when it differs from the \
        spectra's own; --x-shift is always in the spectra's own unit.
        """
    )

    @Option(name: .customLong("x-shift")) var xShift: Double = 0
    @Option(name: .customLong("y-scale")) var yScale: Double = 1
    @Option(name: .customLong("y-shift")) var yShift: Double = 0
    @Option(name: .customLong("x-scale"), help: "Multiply x by this about --x-pivot (above 0).") var xScale: Double = 1
    @Option(name: .customLong("x-pivot"), help: "The x the stretch keeps in place.") var xPivot: Double = 0
    @Option(name: .customLong("position-unit"), help: "x unit of --x-pivot: wavenumber, nm, um, ev, kev or thz. Default: each spectrum's own.")
    var positionUnit: XUnitArgument?

    @OptionGroup var target: StepTargetOptions

    func validate() throws {
        guard xScale.isFinite, xScale > 0 else { throw ValidationError("--x-scale must be above 0.") }
        guard xPivot.isFinite else { throw ValidationError("--x-pivot must be a number.") }
        if xScale == 1 && (xPivot != 0 || positionUnit != nil) {
            throw ValidationError("--x-pivot and --position-unit go with --x-scale.")
        }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .scaleShift(ScaleShiftParameters(
            xShift: xShift, yScale: yScale, yShift: yShift, xScale: xScale,
            xPivot: xPivot, xUnit: xScale == 1 ? nil : positionUnit?.unit))
    }
}

// MARK: - Arithmetic, derivatives, conversion

struct ArithmeticCommand: StepCommand {
    static let kind = ProcessingKind.arithmetic
    static let configuration = CommandConfiguration(
        commandName: "arithmetic",
        abstract: "Combine each spectrum with other spectra: subtract a blank, add, multiply, divide, or take the mean or median.",
        discussion: """
        --operand takes a file, or with a project input, the name or id of another \
        spectrum in it. Several operands apply in order (a − b − c for subtract).
        """
    )

    enum Operation: String, ExpressibleByArgument, CaseIterable {
        case subtract, scaledSubtract = "scaled-subtract", add, multiply, divide, average, median

        var value: ArithmeticParameters.Operation {
            switch self {
            case .subtract: .subtract
            case .scaledSubtract: .scaledSubtract
            case .add: .add
            case .multiply: .multiply
            case .divide: .divide
            case .average: .average
            case .median: .median
            }
        }
    }

    enum Grid: String, ExpressibleByArgument, CaseIterable {
        case interpolate, shared
    }

    @Option(help: "subtract, scaled-subtract, add, multiply, divide, average (the mean) or median.")
    var operation: Operation

    @Option(name: .customLong("operand"), help: "The other spectrum (repeatable).")
    var operands: [String] = []

    @Option(help: "Factor for scaled-subtract: this − factor × other.")
    var factor: Double = 1

    @Option(help: "interpolate (operands onto this spectrum's x values) or shared (x values must match).")
    var grid: Grid = .interpolate

    @OptionGroup var target: StepTargetOptions

    var operandReferences: [String] { operands }
    var allowsMultipleSpectraPerOperand: Bool { operation == .average || operation == .median }

    func validate() throws {
        guard !operands.isEmpty else { throw ValidationError("Give at least one --operand.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .arithmetic(ArithmeticParameters(
            operation: operation.value, operandEntryIDs: operandIDs, factor: factor,
            grid: grid == .interpolate ? .interpolateToFirst : .requireShared
        ))
    }
}

struct DerivativeCommand: StepCommand {
    static let kind = ProcessingKind.derivative
    static let configuration = CommandConfiguration(
        commandName: "derivative",
        abstract: "First to fourth derivative, optionally smoothed with a Savitzky–Golay window or (orders 1 and 2) like Spectragryph."
    )

    @Option(help: "1, 2, 3 or 4.")
    var order: Int = 1

    @Option(help: "Savitzky–Golay window in points (quadratic fit; cubic or quartic for orders 3 and 4); omit for plain finite differences.")
    var window: Int?

    @Flag(name: .customLong("spectragryph-smoothing"), help: "Smooth first like Spectragryph's \"smooth before derivation\" box (instead of --window).")
    var spectragryphSmoothing = false

    @OptionGroup var target: StepTargetOptions

    func validate() throws {
        guard (1...4).contains(order) else { throw ValidationError("--order must be 1, 2, 3 or 4.") }
        if spectragryphSmoothing, order > 2 {
            throw ValidationError("--spectragryph-smoothing gives first and second derivatives only; use --window or plain finite differences for order \(order).")
        }
        if spectragryphSmoothing, window != nil {
            throw ValidationError("Give --window or --spectragryph-smoothing, not both.")
        }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .derivative(DerivativeParameters(
            order: order, smoothingWindowPoints: window, smoothsLikeSpectragryph: spectragryphSmoothing))
    }
}

struct ConvertUnitsCommand: StepCommand {
    static let kind = ProcessingKind.absorbanceTransmittance
    static let configuration = CommandConfiguration(
        commandName: "convert-units",
        abstract: "Convert y between absorbance and percent transmittance (A = 2 − log10 %T)."
    )

    enum Target: String, ExpressibleByArgument, CaseIterable {
        case absorbance, transmittance
    }

    @Option(help: "absorbance or transmittance.")
    var to: Target

    @OptionGroup var target: StepTargetOptions

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .absorbanceTransmittance(AbsorbanceTransmittanceParameters(target: to == .absorbance ? .absorbance : .transmittancePercent))
    }
}
