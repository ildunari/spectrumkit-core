import Foundation

/// System sensitivity correction: divide by a correction curve, as Spectragryph's
/// "Correct System Sensitivity" does for emission spectra (fluorescence, Raman).
///
/// The curve is another entry of the project (sensitivity against x), interpolated
/// linearly onto each spectrum's x values after converting its x unit when it has
/// another one. With `normalizesToMax` the curve is first divided by its highest
/// value (inside `maxRange` when set), so the result keeps the spectrum's scale and
/// only the shape is corrected.
public struct SensitivityCorrectionParameters: StepParameters {
    public static let currentVersion = 1

    /// The entry holding the correction curve.
    public var referenceEntryID: UUID
    /// Divide the curve by its highest value first.
    public var normalizesToMax: Bool
    /// Where that highest value is looked for; nil means the whole curve.
    public var maxRange: ClosedRange<Double>?
    /// The x unit `maxRange` is in; nil means the unit the spectrum has when it
    /// reaches the step.
    public var xUnit: XUnit?

    public init(referenceEntryID: UUID, normalizesToMax: Bool = false, maxRange: ClosedRange<Double>? = nil, xUnit: XUnit? = nil) {
        self.referenceEntryID = referenceEntryID
        self.normalizesToMax = normalizesToMax
        self.maxRange = maxRange
        self.xUnit = xUnit
    }
}
