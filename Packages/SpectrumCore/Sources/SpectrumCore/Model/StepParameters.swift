import Foundation

/// Settings for one kind of processing step.
///
/// `currentVersion` is written next to the parameters in `project.json`. Bump it
/// whenever a stored field changes meaning or is removed, and teach
/// `ProcessingParameters.decode` to convert the older layout, so old projects still
/// open. Adding an optional field does not need a bump, unless an older build that
/// ignores it would compute a different result; then bump so older builds refuse it.
///
/// These structs only describe what to do. The math lives in the Processing module,
/// which implements `StepApplier`.
public protocol StepParameters: Sendable, Hashable, Codable {
    /// The newest serialized parameter version this build supports for this kind.
    static var currentVersion: Int { get }
    /// The serialized `parametersVersion` written for this specific value.
    ///
    /// Defaults to ``currentVersion``. Types that keep an older serialized version
    /// when newer options are unused (like ``NormalizeParameters`` and
    /// ``ScaleShiftParameters``) or that replay legacy v1 math override this.
    var formatVersion: Int { get }
    /// Adapts a value decoded from an older `parametersVersion` (`1 <= version < currentVersion`).
    ///
    /// Defaults to returning `self` unchanged. Types whose semantics changed in a
    /// newer `parametersVersion` override this so legacy saved steps keep replaying
    /// their original behavior without duplicating decoding logic in `ProcessingStep`.
    func adapted(fromParametersVersion version: Int) -> Self
}

extension StepParameters {
    public var formatVersion: Int { Self.currentVersion }
    public func adapted(fromParametersVersion version: Int) -> Self { self }
}

// MARK: - Baselines

/// Straight-line baseline through two or more anchor points.
public struct LinearBaselineParameters: StepParameters {
    public static let currentVersion = 1
    /// Anchor x positions, in the spectrum's x unit. The baseline passes through the
    /// spectrum's y value at each anchor.
    public var anchors: [Double]

    public init(anchors: [Double]) { self.anchors = anchors }
}

/// Spectragryph-style adaptive baseline: rolling minimum, then moving average (D08).
/// The settings mean what Spectragryph 1.2.16.1's sliders mean; `Baseline.swift`
/// describes the algorithm.
///
/// Version 1 stored a window width in x units and an offset in y units. Those steps
/// decode with `legacyWindowWidth` set and replay the older algorithm unchanged.
public struct AdaptiveBaselineParameters: StepParameters {
    public static let currentVersion = 2
    /// Spectragryph's coarseness slider, in percent (above 0, at most 100). The
    /// half-window is `coarseness × point count / 400` points, rounded down.
    /// Larger values follow the spectrum less closely.
    public var coarseness: Double
    /// Spectragryph's offset slider, from −100 ("down") to +100 ("up"). Each step
    /// raises the baseline by 0.1% of the spectrum's y range (absorbance range for %T).
    /// For a version-1 step: a shift in y units (absorbance for %T).
    public var offset: Double
    /// Set only on steps saved as version 1: the window width in x units. When set,
    /// `coarseness` is ignored and the step uses the older algorithm.
    public var legacyWindowWidth: Double?

    public init(coarseness: Double, offset: Double = 0) {
        self.coarseness = coarseness
        self.offset = offset
    }

    /// A step as version 1 stored it: window width in x units, offset in y units.
    public static func legacy(windowWidth: Double, offset: Double = 0) -> Self {
        var parameters = Self(coarseness: 15, offset: offset)
        parameters.legacyWindowWidth = windowWidth
        return parameters
    }

    /// Spectragryph's default coarseness.
    public static let defaultCoarseness = 15.0
    /// The offset slider's range.
    public static let offsetRange = -100.0...100.0
    /// Baseline shift per offset step, as a fraction of the spectrum's y range.
    public static let offsetStep = 0.001

    /// Half-window in points for a coarseness percentage: `coarseness × points / 400`,
    /// rounded down, at least 1.
    public static func halfWidth(coarseness: Double, pointCount: Int) -> Int {
        max(1, Int((coarseness * Double(pointCount) / 400).rounded(.down)))
    }

    /// The version-1 layout, read when an older project is opened.
    struct Version1: Decodable {
        var coarseness: Double
        var offset: Double
    }
}

/// Asymmetric least-squares (AsLS) baseline: a stiff smooth curve whose points above
/// the curve count with weight `p` and below it with `1 − p` (roadmap addition, D20).
/// Defaults match pybaselines' `asls`.
public struct AsLSBaselineParameters: StepParameters {
    public static let currentVersion = 1
    /// Smoothness penalty λ. Larger values give a stiffer baseline; FTIR spectra with a
    /// few thousand points usually need 1e5 to 1e8.
    public var lambda: Double
    /// Weight of points above the baseline, between 0 and 1; 0.001 to 0.05 is typical.
    public var p: Double
    /// Reweighting rounds after the first solve.
    public var maxIterations: Int
    /// Stop once the weights change by less than this fraction between rounds.
    public var tolerance: Double

    public init(lambda: Double = 1e6, p: Double = 0.01, maxIterations: Int = 50, tolerance: Double = 1e-3) {
        self.lambda = lambda
        self.p = p
        self.maxIterations = maxIterations
        self.tolerance = tolerance
    }
}

/// Asymmetrically reweighted penalized least-squares (arPLS) baseline (Baek et al. 2015):
/// like AsLS, but the weights come from the noise level of the points below the curve,
/// so there is no p to tune. Defaults match pybaselines' `arpls`.
public struct ArPLSBaselineParameters: StepParameters {
    public static let currentVersion = 1
    /// Smoothness penalty λ. Larger values give a stiffer baseline.
    public var lambda: Double
    /// Reweighting rounds after the first solve.
    public var maxIterations: Int
    /// Stop once the weights change by less than this fraction between rounds.
    public var tolerance: Double

    public init(lambda: Double = 1e5, maxIterations: Int = 50, tolerance: Double = 1e-3) {
        self.lambda = lambda
        self.maxIterations = maxIterations
        self.tolerance = tolerance
    }
}

/// Baseline for scattering samples: b(x) = a + c·xⁿ, least-squares fitted through
/// the spectrum's values at anchor points (`ScatteringBaseline.swift`).
public struct ScatteringBaselineParameters: StepParameters {
    public static let currentVersion = 1
    /// Anchor x positions, at least two, in the spectrum's x unit.
    public var anchors: [Double]
    /// Power of x in the scattering curve (4 for Rayleigh scattering in wavenumber;
    /// Spectragryph offers 2, 3 and 4). Any finite value but 0.
    public var exponent: Double

    public init(anchors: [Double], exponent: Double = 4) {
        self.anchors = anchors
        self.exponent = exponent
    }
}

// MARK: - Normalize, smooth, cut, scale

/// Normalization: one factor on every y so a peak, an area or a value equals `target`.
///
/// Version 2 added the manual choices: a peak picked near `referenceX` (`peakWindow`),
/// a linear area baseline (`areaBaseline`), and the x unit the positions were chosen
/// in (`xUnit`). A step that uses none of them is still written as version 1, so
/// older builds keep running automatic and typed-range steps; one that uses any is
/// written as version 2, which older builds refuse instead of ignoring the choice.
/// Version-1 peak and area steps ignored `referenceX`, so it is dropped when one is
/// read (`ProcessingParameters.decode`) and they replay as they always did.
public struct NormalizeParameters: StepParameters {
    public static let currentVersion = 2

    public enum Mode: String, Sendable, Hashable, Codable, CaseIterable {
        /// Divide so a peak equals `target`: the highest point in `range` (the whole
        /// spectrum when nil), or with `referenceX` set, the peak the user picked there.
        case peak
        /// Divide so the area over `range` equals `target`.
        case area
        /// Divide so the y value at `referenceX` equals `target`.
        case value
    }

    public var mode: Mode
    /// Region the peak or area is measured over; nil means the whole spectrum.
    public var range: ClosedRange<Double>?
    /// x position used by `.value`, and by `.peak` for a picked peak.
    public var referenceX: Double?
    public var target: Double
    /// `.peak` with `referenceX`: how far either side of it the top is looked for, in
    /// x units. nil or 0 takes y at `referenceX` itself. Version 2.
    public var peakWindow: Double?
    /// `.area`: the line the area is measured from; nil means y = 0. Version 2.
    public var areaBaseline: IntegrationBaseline?
    /// The x unit `range`, `referenceX` and `peakWindow` are in. nil means the unit
    /// the spectrum has when it reaches the step. When the spectrum reaches it in
    /// another unit (a recipe run on spectra in nm, a Resample before it), the
    /// positions are converted with `XAxisConversion`. Version 2.
    public var xUnit: XUnit?

    public init(
        mode: Mode, range: ClosedRange<Double>? = nil, referenceX: Double? = nil, target: Double = 1,
        peakWindow: Double? = nil, areaBaseline: IntegrationBaseline? = nil, xUnit: XUnit? = nil
    ) {
        self.mode = mode
        self.range = range
        self.referenceX = referenceX
        self.target = target
        self.peakWindow = peakWindow
        self.areaBaseline = areaBaseline
        self.xUnit = xUnit
    }

    /// A peak picked near `x`: its top is the highest point within `window` either side.
    public static func peak(at x: Double, window: Double? = nil, target: Double = 1, xUnit: XUnit? = nil) -> Self {
        Self(mode: .peak, referenceX: x, target: target, peakWindow: window, xUnit: xUnit)
    }

    /// Whether the step picks a peak at `referenceX` rather than taking the highest point.
    public var picksPeak: Bool { mode == .peak && referenceX != nil }

    /// The version this step is written as: 1 unless it uses a version-2 choice.
    public var formatVersion: Int {
        let usesVersion2 = picksPeak || peakWindow != nil || (mode == .area && areaBaseline == .linear) || xUnit != nil
        return usesVersion2 ? 2 : 1
    }

    /// A step read as version 1: `referenceX` meant nothing to peak and area steps.
    func readAsVersion1() -> Self {
        var copy = self
        if mode != .value { copy.referenceX = nil }
        copy.peakWindow = nil
        copy.areaBaseline = nil
        copy.xUnit = nil
        return copy
    }

    public func adapted(fromParametersVersion version: Int) -> Self {
        version == 1 ? readAsVersion1() : self
    }
}

/// Version 2 added `ends`. Version-1 steps were saved before PR #63 mirrored the
/// ends, so they decode with `.truncate` and replay the numbers they were saved with.
public struct MovingAverageParameters: StepParameters {
    public static let currentVersion = 2
    /// Window width in points; odd so the window is centered.
    public var windowPoints: Int
    /// How the first and last `windowPoints/2` points are averaged.
    public var ends: SmoothingEnds

    public init(windowPoints: Int, ends: SmoothingEnds = .mirror) {
        self.windowPoints = windowPoints
        self.ends = ends
    }

    /// The version-1 layout, read when an older project or recipe is opened.
    struct Version1: Decodable {
        var windowPoints: Int
    }
}

/// Spectragryph's percentile filter (`SmoothingMethod.percentile`).
public struct PercentileFilterParameters: StepParameters {
    public static let currentVersion = 1
    /// Window width in points; odd.
    public var windowPoints: Int
    /// 0 (rolling minimum) to 100 (rolling maximum); 50 is a median.
    public var percent: Double

    public init(windowPoints: Int, percent: Double) {
        self.windowPoints = windowPoints
        self.percent = percent
    }
}

/// Spectragryph's Simple Smooth (`SmoothingMethod.simple`). It has no settings.
public struct SimpleSmoothParameters: StepParameters {
    public static let currentVersion = 1

    public init() {}
}

/// Version 2 added `ends`. Version-1 steps were saved before PR #63 mirrored the
/// ends, so they decode with `.truncate` (polynomial ends) and replay unchanged.
public struct SavitzkyGolayParameters: StepParameters {
    public static let currentVersion = 2
    /// Window width in points; odd.
    public var windowPoints: Int
    public var polynomialOrder: Int
    /// How the first and last `windowPoints/2` points are smoothed.
    public var ends: SmoothingEnds

    public init(windowPoints: Int, polynomialOrder: Int, ends: SmoothingEnds = .mirror) {
        self.windowPoints = windowPoints
        self.polynomialOrder = polynomialOrder
        self.ends = ends
    }

    /// The version-1 layout, read when an older project or recipe is opened.
    struct Version1: Decodable {
        var windowPoints: Int
        var polynomialOrder: Int
    }
}

public struct CutRangeParameters: StepParameters {
    public static let currentVersion = 1
    public var range: ClosedRange<Double>
    /// true keeps the points inside `range`; false removes them.
    public var keepInside: Bool

    public init(range: ClosedRange<Double>, keepInside: Bool = true) {
        self.range = range
        self.keepInside = keepInside
    }
}

// MARK: - Arithmetic, derivatives, conversion

/// This spectrum combined with one or more other entries in the project.
///
/// Used as a history step (for example "subtract the blank"), and as the recipe of
/// an entry created by combining spectra (`SpectrumEntry.Origin.combined`).
///
/// Version 2 runs `subtract`, `scaledSubtract` and `add` on `%T` spectra in absorbance
/// (converting back to `%T`) and refuses linear `%R` subtract/add. Saved version-1
/// steps replay with their legacy linear math so existing projects do not shift.
/// `average`, `median`, `multiply` and `divide` keep version 1 and their stored-unit
/// semantics.
public struct ArithmeticParameters: StepParameters {
    public static let currentVersion = 2

    public enum Operation: String, Sendable, Hashable, Codable, CaseIterable {
        case subtract
        /// this − factor × other
        case scaledSubtract
        case add
        case multiply
        case divide
        case average
        /// The point-by-point median of this spectrum and the others
        /// (``Spectrum/median(of:)``). Added later; files written before it never
        /// hold it, so they decode unchanged.
        case median
    }

    /// How the spectra are put on one x grid before combining.
    public enum Grid: String, Sendable, Hashable, Codable, CaseIterable {
        /// Interpolate the operands onto the first spectrum's x values.
        case interpolateToFirst
        /// Require identical x values; fail otherwise.
        case requireShared
    }

    public var operation: Operation
    /// The other spectra, by `SpectrumEntry` id, in order.
    public var operandEntryIDs: [UUID]
    public var factor: Double
    public var grid: Grid
    /// Excluded from `CodingKeys` so legacy wire payloads stay byte-identical while
    /// equality, hashing and `formatVersion` distinguish v1 replay from v2 math.
    var replaysVersion1: Bool = false

    private enum CodingKeys: String, CodingKey {
        case operation, operandEntryIDs, factor, grid
    }

    public init(operation: Operation, operandEntryIDs: [UUID], factor: Double = 1, grid: Grid = .interpolateToFirst) {
        self.operation = operation
        self.operandEntryIDs = operandEntryIDs
        self.factor = factor
        self.grid = grid
    }

    private var usesAbsorbanceTransmittanceMath: Bool {
        switch operation {
        case .subtract, .scaledSubtract, .add: true
        case .multiply, .divide, .average, .median: false
        }
    }

    public var formatVersion: Int {
        usesAbsorbanceTransmittanceMath && !replaysVersion1 ? 2 : 1
    }

    public func adapted(fromParametersVersion version: Int) -> Self {
        guard version == 1, usesAbsorbanceTransmittanceMath else { return self }
        var copy = self
        copy.replaysVersion1 = true
        return copy
    }
}

/// Version 2 added `smoothsLikeSpectragryph`. Version 1 steps decode with it nil
/// (false); the bump makes older builds refuse a step they would replay differently.
public struct DerivativeParameters: StepParameters {
    public static let currentVersion = 2
    /// 1, 2, 3 or 4. Orders 3 and 4 were added later without a version bump: older
    /// builds refuse them by value rather than replaying them differently.
    public var order: Int
    /// Savitzky–Golay window used to smooth while differentiating; nil means a plain
    /// finite difference. The fitted polynomial is quadratic for orders 1 and 2 and
    /// of the derivative's own degree for orders 3 and 4.
    public var smoothingWindowPoints: Int?
    /// Smooth first the way Spectragryph's "smooth before derivation" does
    /// (`DerivativeMethod.spectragryphSmoothed`). When true, `smoothingWindowPoints`
    /// is ignored. Missing in steps saved before it existed, which means false.
    public var smoothsLikeSpectragryph: Bool?

    public init(order: Int, smoothingWindowPoints: Int? = nil, smoothsLikeSpectragryph: Bool = false) {
        self.order = order
        self.smoothingWindowPoints = smoothingWindowPoints
        self.smoothsLikeSpectragryph = smoothsLikeSpectragryph ? true : nil
    }

    /// The method these settings describe.
    public var method: DerivativeMethod {
        if smoothsLikeSpectragryph == true { return .spectragryphSmoothed }
        return smoothingWindowPoints.map { .savitzkyGolay(window: $0, polynomialOrder: max(2, order)) } ?? .finiteDifference
    }
}

/// Absorbance ↔ percent transmittance, A = 2 − log10(%T).
public struct AbsorbanceTransmittanceParameters: StepParameters {
    public static let currentVersion = 1
    /// The unit the y values are converted to.
    public var target: YUnit

    public init(target: YUnit) { self.target = target }
}
