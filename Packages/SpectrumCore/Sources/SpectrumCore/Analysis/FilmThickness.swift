import Foundation

// Film thickness from interference fringes. A thin film with parallel faces puts a
// ripple on its spectrum: light reflected at the two faces interferes, and the
// ripple's maxima sit where the optical path 2·n·d·cos θ′ is a whole number of
// wavelengths. Neighbouring maxima are therefore evenly spaced in wavenumber, by
// Δν̃ = 1 / (2·n·d·cos θ′), so counting m fringe periods between two maxima ν̃₁ and
// ν̃₂ gives
//
//     d = m / (2 · n · cos θ′ · (ν̃₂ − ν̃₁))
//
// with n the film's refractive index and θ′ the angle inside the film, from
// Snell's law (sin θ = n · sin θ′, the outside medium taken as air, n = 1).
// With ν̃ in cm⁻¹, d is in cm; it is reported in µm (× 10⁴).

/// Why a film thickness could not be worked out.
public enum FilmThicknessError: Error, Equatable, Sendable, LocalizedError {
    /// Fewer than two fringe maxima: no period to count.
    case tooFewFringes(found: Int)
    /// The x axis does not convert to wavenumber (Raman shift, pixels), so the
    /// fringe spacing has no optical meaning.
    case unsupportedUnit(XUnit)
    /// The refractive index is not a finite number above zero.
    case invalidRefractiveIndex(Double)
    /// The angle of incidence is not in 0° ..< 90°, or light at that angle cannot
    /// enter a film of this index (sin θ ≥ n).
    case invalidAngle(Double)
    /// Two fringes sit at the same wavenumber.
    case coincidentFringes

    public var errorDescription: String? {
        switch self {
        case .tooFewFringes(let found):
            found == 0 ? "No fringe maxima found. Widen the range or lower the minimum prominence."
                : "Only one fringe maximum found. At least two are needed."
        case .unsupportedUnit(let unit):
            "Fringes on a \(unit.quantity.lowercased()) axis have no wavenumber spacing. Use wavenumber or wavelength data."
        case .invalidRefractiveIndex:
            "The refractive index must be a number above 0."
        case .invalidAngle:
            "The angle of incidence must be from 0° up to 90°, and its sine smaller than the refractive index."
        case .coincidentFringes:
            "Two fringes are at the same position."
        }
    }
}

/// A film thickness worked out from fringe maxima.
public struct FilmThicknessResult: Sendable, Hashable, Codable {
    /// Thickness in micrometres.
    public var thicknessMicrometers: Double
    /// Fringe maxima used, in the spectrum's x unit, ascending.
    public var fringes: [Double]
    /// The same maxima in cm⁻¹, ascending.
    public var fringeWavenumbers: [Double]
    /// Fringe periods counted between the outermost maxima: one less than the
    /// number of maxima.
    public var periods: Int
    /// ν̃₂ − ν̃₁ between the outermost maxima, in cm⁻¹.
    public var wavenumberSpan: Double
    /// Mean spacing of neighbouring maxima in cm⁻¹ (`wavenumberSpan / periods`).
    public var meanSpacing: Double
    /// Sample standard deviation of the neighbouring spacings in cm⁻¹; nil with
    /// one period. A large value against ``meanSpacing`` means a fringe is missing
    /// or a band was counted as one.
    public var spacingStandardDeviation: Double?
    public var refractiveIndex: Double
    /// Angle of incidence outside the film, in degrees.
    public var incidenceAngleDegrees: Double
    /// Angle inside the film from Snell's law, in degrees.
    public var refractedAngleDegrees: Double
}

/// Film thickness from interference fringes (see the file comment for the formula).
public enum FilmThickness {
    /// The default smallest fringe prominence, as a fraction of the y span inside
    /// the searched range. Fringes are a regular ripple, so they stand well above
    /// noise; a quarter of the span keeps small bumps out.
    public static let defaultMinimumProminenceFraction = 0.25

    /// Fringe maxima (or minima, as `direction` says) in `range`, ascending, in the
    /// spectrum's x unit: peaks whose prominence is at least
    /// `minimumProminenceFraction` of the y span inside the range. The whole
    /// spectrum when `range` is nil. Fringes always point up in the raw ripple, so
    /// the default direction is maxima whatever the y unit.
    public static func fringes(
        in spectrum: Spectrum,
        range: ClosedRange<Double>? = nil,
        direction: PeakDirection = .maxima,
        minimumProminenceFraction: Double = defaultMinimumProminenceFraction
    ) -> [Double] {
        let window = range ?? spectrum.xRange
        var low = Double.infinity, high = -Double.infinity
        for (x, y) in zip(spectrum.xValues, spectrum.yValues) where window.contains(x) && y.isFinite {
            low = min(low, y)
            high = max(high, y)
        }
        guard high > low else { return [] }
        let fraction = minimumProminenceFraction.isFinite ? max(0, minimumProminenceFraction) : defaultMinimumProminenceFraction
        let options = PeakSearchOptions(
            direction: direction, xRange: range,
            minimumProminence: fraction * (high - low)
        )
        return spectrum.findPeaks(options).map(\.position)
    }

    /// The thickness from fringe maxima at `fringes` (in `unit`, any order),
    /// counting one period between each pair of neighbours.
    public static func estimate(
        fringes: [Double],
        unit: XUnit,
        refractiveIndex: Double,
        incidenceAngleDegrees: Double = 0
    ) throws(FilmThicknessError) -> FilmThicknessResult {
        guard refractiveIndex.isFinite, refractiveIndex > 0 else { throw .invalidRefractiveIndex(refractiveIndex) }
        guard incidenceAngleDegrees.isFinite, incidenceAngleDegrees >= 0, incidenceAngleDegrees < 90 else {
            throw .invalidAngle(incidenceAngleDegrees)
        }
        let sine = sin(incidenceAngleDegrees * .pi / 180) / refractiveIndex
        guard sine < 1 else { throw .invalidAngle(incidenceAngleDegrees) }
        let cosine = (1 - sine * sine).squareRoot()

        // The axis first: on Raman shift or pixels no fringe count helps.
        guard unit == .wavenumber || XAxisConversion.canConvert(from: unit, to: .wavenumber) else {
            throw .unsupportedUnit(unit)
        }
        let finite = fringes.filter(\.isFinite)
        guard finite.count >= 2 else { throw .tooFewFringes(found: finite.count) }
        var wavenumbers: [Double] = []
        for x in finite {
            guard let w = XAxisConversion.convert(x, from: unit, to: .wavenumber) else { throw .unsupportedUnit(unit) }
            wavenumbers.append(w)
        }
        wavenumbers.sort()
        let spacings = zip(wavenumbers.dropFirst(), wavenumbers).map { $0 - $1 }
        guard spacings.allSatisfy({ $0 > 0 }) else { throw .coincidentFringes }

        let periods = wavenumbers.count - 1
        let span = wavenumbers[periods] - wavenumbers[0]
        let thicknessCentimeters = Double(periods) / (2 * refractiveIndex * cosine * span)
        let mean = span / Double(periods)
        var deviation: Double?
        if spacings.count > 1 {
            let squares = spacings.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
            deviation = (squares / Double(spacings.count - 1)).squareRoot()
        }
        return FilmThicknessResult(
            thicknessMicrometers: thicknessCentimeters * 1e4,
            fringes: finite.sorted(),
            fringeWavenumbers: wavenumbers,
            periods: periods,
            wavenumberSpan: span,
            meanSpacing: mean,
            spacingStandardDeviation: deviation,
            refractiveIndex: refractiveIndex,
            incidenceAngleDegrees: incidenceAngleDegrees,
            refractedAngleDegrees: asin(sine) * 180 / .pi
        )
    }
}
