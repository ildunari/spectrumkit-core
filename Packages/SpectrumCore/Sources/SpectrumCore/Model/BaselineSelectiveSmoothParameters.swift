import Foundation

/// Baseline-selective smoothing: Savitzky–Golay smoothing whose window grows toward
/// low y, so the baseline is smoothed hard while peaks keep their shape.
///
/// Version 2 runs `%T` spectra in absorbance (so `maxWindowPoints` smooths the
/// baseline near 0 A and `minWindowPoints` preserves peaks) and refuses `%R`.
/// Saved version-1 steps replay with legacy stored-y math.
///
/// Spectragryph offers a smoothing of this name ("increasing smoothing interval size
/// towards the baseline area at low y values"; the gradient of the increase is a
/// slider and the mapped y range can be set two ways) without publishing the formula.
/// SpectrumKit uses the formula documented in docs/scientific-contracts.md
/// (``Spectrum/smoothedBaselineSelective(_:)``); it has not been compared with
/// Spectragryph's output.
public struct BaselineSelectiveSmoothParameters: StepParameters {
    public static let currentVersion = 2

    /// The percentiles of the guide curve the automatic y range runs between.
    public static let automaticPercentiles: ClosedRange<Double> = 10...90

    /// Polynomial order of every local fit.
    public var polynomialOrder: Int
    /// The window at and above the top of the y range (peaks), in points (odd).
    public var minWindowPoints: Int
    /// The window at and below the bottom of the y range (baseline), in points (odd).
    public var maxWindowPoints: Int
    /// The exponent on the position inside the y range: 1 grows the window linearly
    /// toward the baseline, above 1 keeps it small until close to the baseline, below
    /// 1 grows it soon after leaving the peaks.
    public var gradient: Double
    /// The y range the window is mapped over: the window is `maxWindowPoints` at and
    /// below its lower end and `minWindowPoints` at and above its upper end. nil
    /// takes the ``automaticPercentiles`` of the guide curve.
    public var yRange: ClosedRange<Double>?
    /// Excluded from `CodingKeys` so legacy wire payloads stay byte-identical while
    /// equality, hashing and `formatVersion` distinguish v1 replay from v2 math.
    var replaysVersion1: Bool = false

    /// Whether this value was decoded from a legacy version-1 step and replays in
    /// stored y units (before v2 switched `%T` spectra to absorbance).
    public var isLegacyVersion1: Bool { replaysVersion1 }

    private enum CodingKeys: String, CodingKey {
        case polynomialOrder, minWindowPoints, maxWindowPoints, gradient, yRange
    }

    public init(
        polynomialOrder: Int = 2, minWindowPoints: Int = 5, maxWindowPoints: Int = 31,
        gradient: Double = 1, yRange: ClosedRange<Double>? = nil
    ) {
        self.polynomialOrder = polynomialOrder
        self.minWindowPoints = minWindowPoints
        self.maxWindowPoints = maxWindowPoints
        self.gradient = gradient
        self.yRange = yRange
    }

    public var formatVersion: Int {
        replaysVersion1 ? 1 : 2
    }

    public func adapted(fromParametersVersion version: Int) -> Self {
        guard version == 1 else { return self }
        var copy = self
        copy.replaysVersion1 = true
        return copy
    }
}
