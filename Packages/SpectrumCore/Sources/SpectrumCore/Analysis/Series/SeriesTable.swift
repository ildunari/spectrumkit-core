import Foundation

/// A band-versus-coordinate table for an ordered series of spectra: one row per
/// spectrum, sorted by its declared coordinate, one column per declared band, plus
/// simple per-band descriptors.
///
/// What the numbers are and are not:
/// - Every cell is a measurement of one processed spectrum as given. Nothing is
///   interpolated between coordinates, and no kinetic or other model is fitted.
/// - A cell that cannot be measured says why (``SeriesNotAssessedReason``); it is
///   never filled with zero or left out of the row.
/// - The descriptors in ``SeriesBandSummary`` describe these numbers only. They are
///   not significance tests and say nothing about mechanism.
///
/// Maps and imaging, kinetic model fitting and 2D correlation spectroscopy are not
/// built here.
public struct SeriesTable: Sendable, Hashable, Codable {
    /// Raised when a field changes meaning; a reader refuses newer versions.
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var axis: SeriesAxis
    /// The x and y units every spectrum shares; band ranges are in ``xUnit``.
    public var xUnit: XUnit
    public var yUnit: YUnit
    public var bands: [SeriesBand]
    public var options: SeriesTableOptions
    /// One row per spectrum, in ascending coordinate; spectra at the same coordinate
    /// keep their input order.
    public var rows: [SeriesRow]
    /// One summary per band, in ``bands`` order.
    public var summaries: [SeriesBandSummary]
    /// Coordinates that more than one spectrum declares, ascending.
    public var duplicateCoordinates: [Double]
    public var spacing: SeriesSpacing
    public var flags: [SeriesFlag]

    public init(
        axis: SeriesAxis, xUnit: XUnit, yUnit: YUnit, bands: [SeriesBand], options: SeriesTableOptions,
        rows: [SeriesRow], summaries: [SeriesBandSummary], duplicateCoordinates: [Double],
        spacing: SeriesSpacing, flags: [SeriesFlag]
    ) {
        self.formatVersion = Self.currentFormatVersion
        self.axis = axis
        self.xUnit = xUnit
        self.yUnit = yUnit
        self.bands = bands
        self.options = options
        self.rows = rows
        self.summaries = summaries
        self.duplicateCoordinates = duplicateCoordinates
        self.spacing = spacing
        self.flags = flags
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try c.decode(Int.self, forKey: .formatVersion)
        guard formatVersion <= Self.currentFormatVersion else { throw SeriesTableError.unsupportedFormatVersion(formatVersion) }
        axis = try c.decode(SeriesAxis.self, forKey: .axis)
        xUnit = try c.decode(XUnit.self, forKey: .xUnit)
        yUnit = try c.decode(YUnit.self, forKey: .yUnit)
        bands = try c.decode([SeriesBand].self, forKey: .bands)
        options = try c.decode(SeriesTableOptions.self, forKey: .options)
        rows = try c.decode([SeriesRow].self, forKey: .rows)
        summaries = try c.decode([SeriesBandSummary].self, forKey: .summaries)
        duplicateCoordinates = try c.decode([Double].self, forKey: .duplicateCoordinates)
        spacing = try c.decode(SeriesSpacing.self, forKey: .spacing)
        flags = try c.decode([SeriesFlag].self, forKey: .flags)
    }
}

/// One spectrum's row.
public struct SeriesRow: Sendable, Hashable, Codable {
    public var spectrum: String
    public var coordinate: Double
    /// One cell per band, in ``SeriesTable/bands`` order.
    public var cells: [SeriesCell]

    public init(spectrum: String, coordinate: Double, cells: [SeriesCell]) {
        self.spectrum = spectrum
        self.coordinate = coordinate
        self.cells = cells
    }
}

/// One band on one spectrum: a value, or the reason there is none. Exactly one of the
/// two is set.
public struct SeriesCell: Sendable, Hashable, Codable {
    public var value: Double?
    public var notAssessed: SeriesNotAssessedReason?

    public static func measured(_ value: Double) -> SeriesCell { SeriesCell(value: value, notAssessed: nil) }
    public static func notAssessed(_ reason: SeriesNotAssessedReason) -> SeriesCell { SeriesCell(value: nil, notAssessed: reason) }
}

/// Why a band was not measured on a spectrum.
public enum SeriesNotAssessedReason: String, Sendable, Hashable, Codable, CaseIterable {
    /// The band's range does not overlap the spectrum.
    case bandOutsideData
    /// Part of the band's range lies outside the spectrum. A clipped area or height
    /// would not compare with the full band on the other rows, so none is given.
    case bandPartlyOutsideData
    /// Position and FWHM: no peak inside the band reaches the prominence threshold, or
    /// the band's extreme sits on its edge.
    case noPeakInBand
    /// FWHM: the curve does not fall to half height on both sides inside the peak's bases.
    case widthUndefined
    /// Centroid: positive and negative parts of the net area cancel, so the centroid
    /// could land anywhere.
    case centroidUndefined
}

/// The values at one coordinate. Replicates (several spectra declaring the same
/// coordinate) are summarized by their mean and sample SD; a lone spectrum has no SD.
public struct SeriesLevel: Sendable, Hashable, Codable {
    public var coordinate: Double
    /// Spectra at this coordinate whose band was measured.
    public var count: Int
    public var mean: Double
    /// Sample standard deviation (n − 1); nil below two values.
    public var standardDeviation: Double?

    public init(coordinate: Double, count: Int, mean: Double, standardDeviation: Double?) {
        self.coordinate = coordinate
        self.count = count
        self.mean = mean
        self.standardDeviation = standardDeviation
    }
}

/// Monotonic trend of a band against the coordinate.
///
/// Spearman's ρ is the Pearson correlation of the ranks (ties share their mean rank)
/// of the coordinate and of the band's per-coordinate means. Replicates are averaged
/// first, so ``n`` counts coordinates, not spectra: scanning a sample again at the
/// same coordinate does not add evidence of a trend. ρ = 1 or −1 means the means rise
/// or fall at every step; it does not say how much, and it is **not** a significance
/// test: no p-value is computed, and with few coordinates a perfect ρ arises easily
/// by chance (for n = 4 untied values, 1 in 12 random orderings gives |ρ| = 1).
public struct SeriesTrend: Sendable, Hashable, Codable {
    public var spearmanRho: Double?
    /// Coordinates with at least one measured value.
    public var n: Int
    public var notAssessed: SeriesTrendNotAssessedReason?

    public init(spearmanRho: Double?, n: Int, notAssessed: SeriesTrendNotAssessedReason?) {
        self.spearmanRho = spearmanRho
        self.n = n
        self.notAssessed = notAssessed
    }
}

public enum SeriesTrendNotAssessedReason: String, Sendable, Hashable, Codable, CaseIterable {
    /// Fewer than three coordinates with a measured value.
    case tooFewCoordinates
    /// Every per-coordinate mean is the same, so the ranks carry no order.
    case noVariation
}

/// The band at the lowest or highest coordinate where it was measured.
public struct SeriesEndpoint: Sendable, Hashable, Codable {
    public var coordinate: Double
    /// The mean when several spectra share the coordinate.
    public var value: Double
    public var count: Int

    public init(coordinate: Double, value: Double, count: Int) {
        self.coordinate = coordinate
        self.value = value
        self.count = count
    }
}

/// Descriptors of one band over the series. They describe the measured numbers only.
public struct SeriesBandSummary: Sendable, Hashable, Codable {
    public var band: String
    /// Spectra on which the band was measured, and on which it was not.
    public var measuredCount: Int
    public var notAssessedCount: Int
    /// One level per coordinate with a measured value, ascending.
    public var levels: [SeriesLevel]
    public var trend: SeriesTrend
    /// The first and last levels; nil when nothing was measured.
    public var first: SeriesEndpoint?
    public var last: SeriesEndpoint?
    /// last − first, in the band metric's unit; nil below two levels. A difference of
    /// two (possibly averaged) values: no uncertainty is attached to it.
    public var change: Double?

    public init(
        band: String, measuredCount: Int, notAssessedCount: Int, levels: [SeriesLevel], trend: SeriesTrend,
        first: SeriesEndpoint?, last: SeriesEndpoint?, change: Double?
    ) {
        self.band = band
        self.measuredCount = measuredCount
        self.notAssessedCount = notAssessedCount
        self.levels = levels
        self.trend = trend
        self.first = first
        self.last = last
        self.change = change
    }
}

/// Whether the distinct coordinates are evenly spaced.
public struct SeriesSpacing: Sendable, Hashable, Codable {
    public enum Assessment: String, Sendable, Hashable, Codable, CaseIterable {
        case uniform
        case nonUniform
        /// Fewer than three distinct coordinates: one step cannot be uneven.
        case notAssessed
    }

    public var assessment: Assessment
    /// Differences between consecutive distinct coordinates, ascending coordinate order.
    public var steps: [Double]

    public init(assessment: Assessment, steps: [Double]) {
        self.assessment = assessment
        self.steps = steps
    }
}

/// Things about the whole series to check before reading the table.
public enum SeriesFlag: String, Sendable, Hashable, Codable, CaseIterable {
    /// Coordinate steps differ. Plotting the rows at equal spacing, or treating the
    /// row number as the coordinate, would distort the trend.
    case nonUniformSpacing
    /// Some coordinates have more than one spectrum; their levels are means.
    case duplicateCoordinates
    /// The spectra are in %T or %R, where band areas and heights are not proportional
    /// to the amount of absorber. Convert to absorbance for amount-like trends.
    case transmittanceOrReflectance
}
