// Inputs of a series table: an ordered experiment (time, temperature, position,
// concentration...) where each spectrum carries one declared numeric coordinate, and
// the bands measured on every spectrum. See ``SeriesTable`` for what comes out.

/// What one declared band contributes to a series table.
public enum SeriesBandMetric: String, Sendable, Hashable, Codable, CaseIterable {
    /// Signed area above the band's baseline (``Spectrum/integrate(over:baseline:coverage:gapPolicy:)``).
    case area
    /// Signed height above the band's baseline at its tallest point, as
    /// ``Spectrum/measure(_:)`` measures it for quantification.
    case height
    /// x of the most prominent peak picked inside the band (``Spectrum/findPeaks(_:)``).
    case position
    /// Full width at half maximum of that peak, measured from its prominence base.
    case fwhm
    /// Area-weighted mean x above the band's baseline (the integration centroid).
    case centroid
}

/// One band measured on every spectrum of a series.
///
/// The range is in the spectra's own x unit. A series refuses spectra in mixed units
/// (``SeriesTableError/mixedUnits(x:y:)``), so one range means the same on every row.
public struct SeriesBand: Sendable, Hashable, Codable {
    /// A short column label such as "1700–1760 area". Only for display.
    public var name: String
    public var range: ClosedRange<Double>
    public var metric: SeriesBandMetric
    /// The line areas, heights and centroids are measured from. Unused by position and FWHM.
    public var baseline: IntegrationBaseline
    /// Which way the band points. nil follows the spectrum: dips for %T and %R, peaks otherwise.
    public var direction: PeakDirection?

    public init(
        name: String = "",
        range: ClosedRange<Double>,
        metric: SeriesBandMetric = .area,
        baseline: IntegrationBaseline = .linear,
        direction: PeakDirection? = nil
    ) {
        self.name = name
        self.range = range
        self.metric = metric
        self.baseline = baseline
        self.direction = direction
    }
}

/// The ordered quantity a series varies: a label and a unit the user declares, such
/// as "time" in "min". SpectrumKit does not read either from the files; it only keeps
/// them with the numbers so a table says what its coordinate is.
public struct SeriesAxis: Sendable, Hashable, Codable {
    public var label: String
    public var unit: String

    public init(label: String, unit: String) {
        self.label = label
        self.unit = unit
    }
}

/// One spectrum of a series and its declared coordinate.
public struct SeriesMember: Sendable {
    /// How the row is named in the table: the spectrum or file name.
    public var name: String
    public var spectrum: Spectrum
    /// The declared coordinate, in ``SeriesAxis/unit``.
    public var coordinate: Double

    public init(name: String, spectrum: Spectrum, coordinate: Double) {
        self.name = name
        self.spectrum = spectrum
        self.coordinate = coordinate
    }
}

/// Settings for ``SeriesTable/build(_:axis:bands:options:)``.
public struct SeriesTableOptions: Sendable, Hashable, Codable {
    /// Position and FWHM: the smallest prominence a peak needs inside the band, as a
    /// percentage of the spectrum's whole y span. The batch recipe's peak stage
    /// defaults to the same 5%.
    public var peakProminencePercent: Double
    /// Coordinate steps are uniform when the largest and smallest step differ by no
    /// more than this fraction of the mean step.
    public var spacingTolerance: Double

    public init(peakProminencePercent: Double = 5, spacingTolerance: Double = 0.01) {
        self.peakProminencePercent = peakProminencePercent
        self.spacingTolerance = spacingTolerance
    }
}
