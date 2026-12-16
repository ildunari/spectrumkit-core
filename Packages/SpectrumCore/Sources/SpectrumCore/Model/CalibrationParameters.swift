import Foundation

// MARK: - Raman shift

/// Wavelength ↔ Raman shift for a known laser line (`Processing/RamanShift.swift`).
///
/// Raman shift Δν̃ [cm⁻¹] = 10⁷/λ_laser − 10⁷/λ with both wavelengths in nm. Stokes
/// lines (λ > λ_laser) have positive shifts and anti-Stokes lines negative ones.
public struct RamanShiftParameters: StepParameters {
    public static let currentVersion = 1

    public enum Direction: String, Sendable, Hashable, Codable, CaseIterable {
        /// A wavelength axis (nm or µm) becomes Raman shift.
        case toShift
        /// A Raman shift axis becomes wavelength in nm.
        case toWavelength
    }

    /// Which side of the laser line counts as positive shift.
    public enum Sign: String, Sendable, Hashable, Codable, CaseIterable {
        /// Stokes lines positive: Δν̃ = 10⁷/λ_laser − 10⁷/λ, the usual convention.
        case stokesPositive
        /// Anti-Stokes lines positive: the shift's sign is flipped, for spectra
        /// recorded on the blue side of the laser.
        case antiStokesPositive
    }

    /// Laser (excitation) wavelength in nm, for example 532 or 785.
    public var laserWavelength: Double
    public var direction: Direction
    public var sign: Sign
    /// To Raman shift only: points below this shift (cm⁻¹, after `sign`) are dropped,
    /// for example 100 to leave out the Rayleigh line and the notch filter's edge.
    /// Nil keeps the full range.
    public var minimumShift: Double?
    /// Rescale intensities by the Jacobian of the axis change so the area under a
    /// band is kept: counts per nm become counts per cm⁻¹ (× λ²/10⁷), and back
    /// (× 10⁷/λ²). See `Processing/RamanShift.swift` for the source.
    public var appliesJacobian: Bool

    public init(
        laserWavelength: Double,
        direction: Direction = .toShift,
        sign: Sign = .stokesPositive,
        minimumShift: Double? = nil,
        appliesJacobian: Bool = false
    ) {
        self.laserWavelength = laserWavelength
        self.direction = direction
        self.sign = sign
        self.minimumShift = minimumShift
        self.appliesJacobian = appliesJacobian
    }
}

// MARK: - Pixel calibration

/// Replaces the x axis with a polynomial of the pixel number,
/// x' = c₀ + c₁·p + c₂·p² + c₃·p³ (+ c₄·p⁴) (`Processing/PixelCalibration.swift`).
public struct PixelCalibrationParameters: StepParameters {
    public static let currentVersion = 1

    /// What p is.
    public enum Source: String, Sendable, Hashable, Codable, CaseIterable {
        /// The point's index in storage order, starting at `firstPixel`.
        case pointIndex
        /// The spectrum's own x values (a pixel column, or a rough axis to correct).
        case xValues
    }

    /// The highest polynomial order accepted. Spectragryph's calibration dialog goes
    /// to fourth order (gap list F181).
    public static let maximumOrder = 4

    /// c₀, c₁, … in increasing power; 1 to `maximumOrder + 1` of them.
    public var coefficients: [Double]
    /// The unit the calibrated x values are in.
    public var outputUnit: XUnit
    public var source: Source
    /// The number of the first point with `.pointIndex`: 0 or 1, by how the
    /// spectrometer counts its pixels.
    public var firstPixel: Int

    public init(coefficients: [Double], outputUnit: XUnit, source: Source = .pointIndex, firstPixel: Int = 0) {
        self.coefficients = coefficients
        self.outputUnit = outputUnit
        self.source = source
        self.firstPixel = firstPixel
    }
}

// MARK: - Reference intensity correction

/// A sample's raw intensity measured against a reference (blank or white standard)
/// and an optional dark spectrum, both other project entries
/// (`Processing/ReferenceCorrection.swift`). With S the sample, R the reference and D
/// the dark (zero when none is given), the ratio is (S − D)/(R − D).
public struct ReferenceCorrectionParameters: StepParameters {
    public static let currentVersion = 2

    public enum Output: String, Sendable, Hashable, Codable, CaseIterable {
        /// %T = 100 · ratio.
        case transmittance
        /// A = −log₁₀(ratio). With a reflectance standard this is log(1/R).
        case absorbance
        /// %R = 100 · ratio.
        case reflectance
        /// Kubelka–Munk F(R) = (1 − R)² / 2R with R = ratio as a fraction.
        case kubelkaMunk

        /// The y unit the step's result is in.
        public var yUnit: YUnit {
            switch self {
            case .transmittance: .transmittancePercent
            case .absorbance: .absorbance
            case .reflectance: .reflectancePercent
            case .kubelkaMunk: .kubelkaMunk
            }
        }
    }

    public var output: Output
    /// The reference (blank, background or white standard) entry.
    public var referenceEntryID: UUID
    /// The dark (shutter closed) entry, subtracted from sample and reference; nil for none.
    public var darkEntryID: UUID?
    /// How the reference and dark are put on the sample's x values, as for Combine steps.
    public var grid: ArithmeticParameters.Grid
    /// Excluded from `CodingKeys` so legacy wire payloads stay byte-identical while
    /// equality, hashing and `formatVersion` distinguish v1 replay from v2 unit guards.
    var replaysVersion1: Bool = false

    private enum CodingKeys: String, CodingKey {
        case output, referenceEntryID, darkEntryID, grid
    }

    public init(
        output: Output,
        referenceEntryID: UUID,
        darkEntryID: UUID? = nil,
        grid: ArithmeticParameters.Grid = .interpolateToFirst
    ) {
        self.output = output
        self.referenceEntryID = referenceEntryID
        self.darkEntryID = darkEntryID
        self.grid = grid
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

    /// The reference, then the dark when there is one.
    public var operandEntryIDs: [UUID] {
        [referenceEntryID] + (darkEntryID.map { [$0] } ?? [])
    }
}
