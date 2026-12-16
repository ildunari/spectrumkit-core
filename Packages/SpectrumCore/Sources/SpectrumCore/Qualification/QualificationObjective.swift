import Foundation

// What a recipe qualification (RecipeQualification.swift) is asked to check: the
// bands and measurements the processing is for, the regions that should be free
// of bands, the regions to leave out, and how closely candidate recipes must agree.

/// What is measured on a target band.
public enum QualificationMeasurementKind: String, Sendable, Hashable, Codable, CaseIterable {
    /// Signed area between the curve and the band's integration baseline
    /// (``Spectrum/integrate(over:baseline:coverage:gapPolicy:)``).
    case area
    /// Area-weighted mean x of the same integral.
    case centroid
    /// x of the most prominent peak top inside the band, refined between samples
    /// (``Spectrum/findPeaks(_:)``).
    case position
    /// y at that peak top minus the band's integration baseline there: the straight
    /// line joining the curve at the band ends, or zero (100 %T for transmittance).
    /// Negative for %T dips.
    case height
    /// Full width at half prominence of that peak, measured inside the band window
    /// as peak picking measures it. Not assessed when a side never reaches half
    /// height inside the band.
    case fwhm

    /// Whether candidates are compared by their x difference (in sampling
    /// intervals) rather than by a relative difference in percent. 1 % of a
    /// wavenumber is far too loose for a band position.
    public var isPosition: Bool { self == .centroid || self == .position }
}

/// One target band: an x range in the spectra's own x unit and the measurement to take.
public struct QualificationBand: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var name: String
    public var range: ClosedRange<Double>
    public var measurement: QualificationMeasurementKind
    /// Baseline for area, centroid and height. Linear (the straight line joining the
    /// band ends) by default, as recipe integrations use.
    public var baseline: IntegrationBaseline

    public init(id: UUID = UUID(), name: String, range: ClosedRange<Double>, measurement: QualificationMeasurementKind = .area,
                baseline: IntegrationBaseline = .linear) {
        self.id = id
        self.name = name
        self.range = range
        self.measurement = measurement
        self.baseline = baseline
    }
}

/// A named x range, for reference (band-free) and excluded regions.
public struct QualificationRegion: Sendable, Hashable, Codable {
    public var name: String
    public var range: ClosedRange<Double>

    public init(name: String, range: ClosedRange<Double>) {
        self.name = name
        self.range = range
    }
}

/// The declared goal of a qualification: what the recipe must leave measurable.
///
/// Ranges are in the x unit of the spectra (``xUnit`` when given; a spectrum in
/// another unit is not assessed). They are never moved or widened to fit the data.
public struct QualificationObjective: Sendable, Hashable, Codable {
    /// The A2 acceptance-gate proposal in docs/research: at most 1 % band-area
    /// change in a declared low-distortion regime. A starting point, not a standard.
    public static let defaultTolerancePercent = 1.0
    /// The same proposal's centre shift: 0.1 sampling interval.
    public static let defaultPositionToleranceIntervals = 0.1
    /// Fewest raw points a band must hold to be measured at all.
    public static let defaultMinimumPointsPerBand = 5

    public var bands: [QualificationBand]
    /// Regions declared free of bands. Each candidate reports the processed
    /// spectrum's mean level and its RMS about that mean there: what baseline and
    /// structure the processing left behind.
    public var referenceRegions: [QualificationRegion]
    /// Regions left out of the removed-signal statistics, such as a CO₂ window the
    /// user does not care about. They are excluded, not deleted: the data stay in
    /// every spectrum, and points a step deletes are counted separately. A band may
    /// not overlap one.
    public var excludedRegions: [QualificationRegion]
    /// The x unit the ranges are in, or nil to take each spectrum's own.
    public var xUnit: XUnit?
    /// Largest relative difference, in percent of the larger magnitude, at which
    /// two candidates' area, height or FWHM still agree.
    public var tolerancePercent: Double
    /// Largest difference in centroid or position, in raw sampling intervals
    /// (median spacing), at which two candidates still agree.
    public var positionToleranceIntervals: Double
    public var minimumPointsPerBand: Int

    public init(
        bands: [QualificationBand],
        referenceRegions: [QualificationRegion] = [],
        excludedRegions: [QualificationRegion] = [],
        xUnit: XUnit? = nil,
        tolerancePercent: Double = Self.defaultTolerancePercent,
        positionToleranceIntervals: Double = Self.defaultPositionToleranceIntervals,
        minimumPointsPerBand: Int = Self.defaultMinimumPointsPerBand
    ) {
        self.bands = bands
        self.referenceRegions = referenceRegions
        self.excludedRegions = excludedRegions
        self.xUnit = xUnit
        self.tolerancePercent = tolerancePercent
        self.positionToleranceIntervals = positionToleranceIntervals
        self.minimumPointsPerBand = minimumPointsPerBand
    }

    /// Problems that make the objective itself unusable, in order; empty when it can run.
    public var problems: [String] {
        var found: [String] = []
        if bands.isEmpty { found.append("no target bands were declared") }
        for band in bands {
            if !(band.range.lowerBound.isFinite && band.range.upperBound.isFinite) || band.range.lowerBound >= band.range.upperBound {
                found.append("band \(band.name) needs a finite range with its start below its end")
            }
        }
        for region in referenceRegions + excludedRegions
        where !(region.range.lowerBound.isFinite && region.range.upperBound.isFinite) || region.range.lowerBound >= region.range.upperBound {
            found.append("region \(region.name) needs a finite range with its start below its end")
        }
        if !(tolerancePercent.isFinite && tolerancePercent >= 0) { found.append("the tolerance must be a number of 0 or more") }
        if !(positionToleranceIntervals.isFinite && positionToleranceIntervals >= 0) {
            found.append("the position tolerance must be a number of 0 or more")
        }
        if minimumPointsPerBand < 2 { found.append("a band needs at least 2 points") }
        if Set(bands.map(\.name)).count != bands.count { found.append("two bands share a name") }
        if Set(bands.map(\.id)).count != bands.count { found.append("two bands share an id") }
        return found
    }
}
