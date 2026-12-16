import Foundation

/// Automatic alignment: shift a spectrum along x so its bands line up with a
/// reference (docs/roadmap.md, "Automatic spectral alignment").
///
/// The step stores how to find the shift, not the shift itself, so it measures the
/// shift again on every replay: a recipe aligns each spectrum by its own amount, and
/// editing an earlier step (a baseline) re-measures instead of keeping a stale value.
/// The result moves every point by one constant amount, `x' = x + shift`; no
/// point is resampled and y values are untouched. Interpolating onto a common
/// grid is a different job (Combine's grid setting).
public struct AlignParameters: StepParameters {
    public static let currentVersion = 1

    public enum Method: String, Sendable, Hashable, Codable, CaseIterable {
        /// Find one band's top near `peakPosition` and move it to `targetPosition`.
        /// Needs no other spectrum, so it works in batch recipes (for example the
        /// polystyrene 1601 cm⁻¹ band, or a band every sample shares).
        case referencePeak
        /// Slide the spectrum against `referenceEntryID`'s spectrum and keep the
        /// shift where the two correlate best over `range`.
        case crossCorrelation
    }

    public var method: Method
    /// Largest shift tried, in x units, either way. For `referencePeak` it is also
    /// how far from `peakPosition` the band top may be.
    public var maxShift: Double

    // Reference peak
    /// Where the band is expected, in x units.
    public var peakPosition: Double?
    /// Where the band should end up; nil means `peakPosition`.
    public var targetPosition: Double?

    // Cross-correlation
    /// The project entry whose processed spectrum is the reference. It is an operand
    /// like a Combine step's, so the step is stale when the reference changes.
    public var referenceEntryID: UUID?
    /// The x range compared, in the reference's positions; nil compares wherever the
    /// two overlap. Pick a range with sharp bands and leave out noisy ends.
    public var range: ClosedRange<Double>?

    public init(
        method: Method,
        maxShift: Double,
        peakPosition: Double? = nil,
        targetPosition: Double? = nil,
        referenceEntryID: UUID? = nil,
        range: ClosedRange<Double>? = nil
    ) {
        self.method = method
        self.maxShift = maxShift
        self.peakPosition = peakPosition
        self.targetPosition = targetPosition
        self.referenceEntryID = referenceEntryID
        self.range = range
    }

    /// Align the band near `position` to `target` (default: back onto `position`).
    public static func referencePeak(at position: Double, target: Double? = nil, maxShift: Double) -> Self {
        Self(method: .referencePeak, maxShift: maxShift, peakPosition: position, targetPosition: target)
    }

    /// Align to another entry's spectrum by cross-correlation.
    public static func crossCorrelation(
        with reference: UUID, range: ClosedRange<Double>? = nil, maxShift: Double
    ) -> Self {
        Self(method: .crossCorrelation, maxShift: maxShift, referenceEntryID: reference, range: range)
    }

    /// Default largest shift for new steps, in cm⁻¹: well above the usual
    /// instrument-to-instrument offsets (under 1–2 cm⁻¹) without reaching the
    /// neighbouring band.
    public static let defaultMaxShift = 10.0

    /// ``defaultMaxShift`` in `unit`: about 10 cm⁻¹ near the mid-IR fingerprint
    /// region (0.04 µm at 6 µm). In nm, 2 nm, which suits UV-Vis and NIR data;
    /// Raman shift as wavenumber, and 5 pixels on an uncalibrated axis. On energy axes
    /// a converted 10 cm⁻¹ (0.0012 eV) would be under one sample of a typical UV-Vis,
    /// photoluminescence or XPS spectrum in eV, or an XRF spectrum in keV, so those use
    /// a few samples' worth: 0.02 eV and 0.02 keV. THz uses 10 cm⁻¹ converted (0.3 THz).
    public static func defaultMaxShift(for unit: XUnit) -> Double {
        switch unit {
        case .wavenumber, .ramanShift: defaultMaxShift
        case .wavelengthNanometers: 2
        case .pixel: 5
        case .wavelengthMicrometers: 0.04
        case .electronVolts, .kiloElectronVolts: 0.02
        case .terahertz: XAxisConversion.convert(defaultMaxShift, from: .wavenumber, to: unit) ?? defaultMaxShift
        }
    }
}
