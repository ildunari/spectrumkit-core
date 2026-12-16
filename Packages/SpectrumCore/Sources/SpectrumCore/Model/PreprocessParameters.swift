import Foundation

// MARK: - Chemometric preprocessing

/// Standard normal variate (Barnes, Dhanoa & Lister 1989, Appl. Spectrosc. 43:772):
/// y' = (y − mean) / sd, with sd the sample standard deviation (n − 1).
///
/// The mean and sd come from the points inside `range`, or every point when nil;
/// the correction is applied to every point either way.
public struct SNVParameters: StepParameters {
    public static let currentVersion = 1
    /// The x range the mean and standard deviation are measured over; nil means the
    /// whole spectrum.
    public var range: ClosedRange<Double>?

    public init(range: ClosedRange<Double>? = nil) { self.range = range }
}

/// Multiplicative scatter correction (Geladi, MacDougall & Martens 1985, Appl.
/// Spectrosc. 39:491): fit y ≈ a + b·r against a reference spectrum r by least
/// squares, then y' = (y − a) / b.
///
/// The reference is another project entry, read as an operand like a Combine step's,
/// so the step is stale when that entry changes. With several entries the reference is
/// their point-by-point mean (`Spectrum.average(of:)`, on the first one's grid). The
/// reference is linearly interpolated onto the spectrum's x values, as Combine does.
public struct MSCParameters: StepParameters {
    public static let currentVersion = 1
    /// The reference entries, in order. One entry is used as it is; several are averaged.
    public var referenceEntryIDs: [UUID]
    /// The x range a and b are fitted over; nil fits wherever the spectrum and the
    /// reference overlap. Every point is corrected either way.
    public var range: ClosedRange<Double>?

    public init(referenceEntryIDs: [UUID], range: ClosedRange<Double>? = nil) {
        self.referenceEntryIDs = referenceEntryIDs
        self.range = range
    }
}

/// Subtracts a least-squares polynomial in x of order 0 (the mean) to 3. Order 1
/// removes a global slope, like `scipy.signal.detrend(type="linear")`.
///
/// Version 2 outputs `.arbitrary` when detrending `%T` or `%R`, since zero-centered
/// residuals are no longer valid percent transmittance or reflectance. Saved
/// version-1 steps keep their legacy input y unit on replay.
public struct DetrendParameters: StepParameters {
    public static let currentVersion = 2
    /// 0 to 3.
    public var order: Int
    /// The x range the polynomial is fitted over; nil means the whole spectrum. The
    /// polynomial is subtracted from every point.
    public var range: ClosedRange<Double>?
    /// Excluded from `CodingKeys` so legacy wire payloads stay byte-identical while
    /// equality, hashing and `formatVersion` distinguish v1 replay from v2 math.
    var replaysVersion1: Bool = false

    private enum CodingKeys: String, CodingKey {
        case order, range
    }

    public init(order: Int = 1, range: ClosedRange<Double>? = nil) {
        self.order = order
        self.range = range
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

    public static let orders = 0...3
}

// MARK: - Resampling

/// Interpolates a spectrum onto a new x grid: an evenly spaced one, or another
/// entry's x values. Output points outside the spectrum's own x range are dropped,
/// never extrapolated.
///
/// With `xUnit` set (and a uniform grid), the spectrum's x values are first converted
/// to that unit (`XAxisConversion`) and the grid is laid out in it, so converting
/// wavenumber to nm while resampling gives evenly spaced wavelengths. y values are
/// interpolated as they are; no Jacobian rescaling is applied.
public struct ResampleParameters: StepParameters {
    public static let currentVersion = 1

    public enum Grid: String, Sendable, Hashable, Codable, CaseIterable {
        /// From `start` to `end`, every `step` or with `pointCount` points.
        case uniform
        /// The x values (and x unit) of `referenceEntryID`'s processed spectrum.
        case entry
    }

    public enum Method: String, Sendable, Hashable, Codable, CaseIterable {
        /// Straight lines between neighbouring points (`numpy.interp`).
        case linear
        /// Natural cubic spline through every point
        /// (`scipy.interpolate.CubicSpline(bc_type="natural")`).
        case cubicSpline
    }

    public var grid: Grid
    public var method: Method
    /// Uniform grid: first x, in `xUnit` (or the spectrum's unit). May be above `end`
    /// for a descending grid (4000 → 400 cm⁻¹).
    public var start: Double?
    /// Uniform grid: last x. Reached exactly with `pointCount`; with `step` the grid
    /// stops at the last whole step that does not pass it.
    public var end: Double?
    /// Uniform grid: spacing, above 0. Give this or `pointCount`.
    public var step: Double?
    /// Uniform grid: number of points, at least 2, spread evenly from `start` to `end`.
    public var pointCount: Int?
    /// Uniform grid: the x unit of the result; nil keeps the spectrum's.
    public var xUnit: XUnit?
    /// Entry grid: the project entry whose x values are used.
    public var referenceEntryID: UUID?

    public init(
        grid: Grid,
        method: Method = .linear,
        start: Double? = nil,
        end: Double? = nil,
        step: Double? = nil,
        pointCount: Int? = nil,
        xUnit: XUnit? = nil,
        referenceEntryID: UUID? = nil
    ) {
        self.grid = grid
        self.method = method
        self.start = start
        self.end = end
        self.step = step
        self.pointCount = pointCount
        self.xUnit = xUnit
        self.referenceEntryID = referenceEntryID
    }

    /// Every `step` from `start` towards `end`.
    public static func uniform(
        from start: Double, to end: Double, step: Double, method: Method = .linear, xUnit: XUnit? = nil
    ) -> Self {
        Self(grid: .uniform, method: method, start: start, end: end, step: step, xUnit: xUnit)
    }

    /// `count` evenly spaced points from `start` to `end`, both included.
    public static func uniform(
        from start: Double, to end: Double, pointCount count: Int, method: Method = .linear, xUnit: XUnit? = nil
    ) -> Self {
        Self(grid: .uniform, method: method, start: start, end: end, pointCount: count, xUnit: xUnit)
    }

    /// Onto another entry's x values.
    public static func onto(_ entry: UUID, method: Method = .linear) -> Self {
        Self(grid: .entry, method: method, referenceEntryID: entry)
    }

    /// The largest uniform grid accepted, so a typo in `step` cannot allocate gigabytes.
    public static let maximumPointCount = 2_000_000
}
