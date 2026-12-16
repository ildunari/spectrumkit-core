import Foundation

extension PeakSearchOptions {
    /// Share of a spectrum's x span searched each side of a peak for its base
    /// (``baseReach``). 4% of a 4000–400 cm⁻¹ spectrum is 144 cm⁻¹: wider than real
    /// FTIR bands, so their widths do not change, but short of the far dips that made
    /// the top of a broad hump (aspirin's acid O–H) report an FWHM of 880 cm⁻¹.
    /// The app's Analyze tab and ``Spectrum/assignBands(catalog:peakOptions:scoring:)``
    /// both use it.
    public static let defaultBaseReachFraction = 0.04

    /// ``defaultBaseReachFraction`` of `spectrum`'s x span, in its x unit; nil for a
    /// spectrum with no span.
    public static func defaultBaseReach(for spectrum: Spectrum) -> Double? {
        let range = spectrum.xRange
        guard range.upperBound > range.lowerBound else { return nil }
        return (range.upperBound - range.lowerBound) * defaultBaseReachFraction
    }
}
