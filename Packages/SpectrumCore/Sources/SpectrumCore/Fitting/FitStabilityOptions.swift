import Foundation

// The options, alternatives and errors of FitStability (FitStability.swift).

/// One alternative fit the caller declares as a justified choice to compare with
/// the primary fit: another x range, another baseline, or another set of
/// components. Fields left nil keep the primary fit's choice. FitStability never
/// invents alternatives; it only fits the ones given.
public struct FitStabilityAlternative: Sendable, Hashable, Codable {
    /// A short name for the report, such as "range 1700:1600" or "3 components".
    public var label: String
    public var range: ClosedRange<Double>?
    public var baseline: FitBaseline?
    /// A different component set (for example one more or one fewer band). Each
    /// component's values are its starting point, as for the primary fit. A
    /// component that keeps a primary component's id is compared with it.
    public var components: [FitComponent]?

    public init(label: String, range: ClosedRange<Double>? = nil, baseline: FitBaseline? = nil, components: [FitComponent]? = nil) {
        self.label = label
        self.range = range
        self.baseline = baseline
        self.components = components
    }
}

public struct FitStabilityOptions: Sendable {
    /// The fitter settings every run uses (baseline, direction, tolerances, solver).
    public var fit: PeakFitOptions
    /// Total number of starts, the caller's own seeds included as start 1. At least 1.
    public var starts: Int
    /// Seed of the deterministic generator that draws the alternative starts. The
    /// same seed and inputs give the same report.
    public var seed: UInt64
    /// How far a start may move a parameter that has no finite bound of its own:
    /// center by ± this fraction of the starting FWHM, height and FWHM by ± this
    /// fraction of their starting value. A parameter with a finite user bound is
    /// drawn uniformly inside that bound instead. Mixing is drawn from 0 to 1
    /// (inside any user bound).
    public var perturbation: Double
    /// Runs whose residual sum of squares is within this fraction of the best one
    /// count as equally good ("near best"). 0.01 is 1 %.
    public var ssrTolerance: Double
    /// Equally good runs disagree when a parameter or area differs by more than
    /// this fraction of its scale (center: of the FWHM; height, FWHM, area: of the
    /// value; mixing: absolute). Also the tolerance that groups runs into distinct
    /// solutions.
    public var parameterTolerance: Double
    /// Declared alternatives (range, baseline or component-count variants).
    public var alternatives: [FitStabilityAlternative]

    public init(
        fit: PeakFitOptions = PeakFitOptions(),
        starts: Int = 20,
        seed: UInt64 = 1,
        perturbation: Double = 0.3,
        ssrTolerance: Double = 0.01,
        parameterTolerance: Double = 0.02,
        alternatives: [FitStabilityAlternative] = []
    ) {
        self.fit = fit
        self.starts = starts
        self.seed = seed
        self.perturbation = perturbation
        self.ssrTolerance = ssrTolerance
        self.parameterTolerance = parameterTolerance
        self.alternatives = alternatives
    }
}

public enum FitStabilityError: Error, Equatable, Sendable {
    /// `starts` is below 1 or above ``FitStability/maximumStarts``, or a tolerance
    /// or the perturbation is not a finite, non-negative number.
    case invalidOptions
    /// The caller's own start could not be fitted at all (bad components, too few
    /// points). Alternative starts that fail are recorded in the report instead.
    case fit(PeakFitError)
    /// The cancellation check returned true (or the task was cancelled) before
    /// every run finished. No partial report is returned.
    case cancelled(completedRuns: Int)
}

/// SplitMix64: a small, fast, deterministic generator, so a stability report can
/// be reproduced from its seed on any platform.
struct FitStartGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in 0..<1 from the top 53 bits, spelled out so the draw does not
    /// depend on the standard library's own conversion.
    mutating func unit() -> Double {
        Double(next() >> 11) * 0x1p-53
    }

    /// Uniform in -1..<1.
    mutating func symmetric() -> Double {
        2 * unit() - 1
    }
}
