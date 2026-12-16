import Foundation

/// y' = y × yScale + yShift, x' = xPivot + (x − xPivot) × xScale + xShift.
///
/// Version 2 added the x stretch: `xScale` about `xPivot`, with the unit the pivot
/// was chosen in (`xUnit`). Spectragryph's "x Offset/Stretch" multiplies x, which
/// is a stretch about 0, the default pivot. A step that does not stretch is still
/// written as version 1, so older builds keep running plain shifts; one that does is
/// written as version 2, which older builds refuse instead of ignoring the stretch.
/// Version-1 steps read with `xScale` 1.
///
/// `xShift` is a distance along the axis in the unit the spectrum has when it reaches
/// the step, as it always was; a distance does not convert between units such as
/// cm⁻¹ and nm, so only the pivot carries a unit.
public struct ScaleShiftParameters: StepParameters {
    public static let currentVersion = 2

    public var xShift: Double
    public var yScale: Double
    public var yShift: Double
    /// x is multiplied by this about `xPivot`; 1 leaves the spacing alone. Version 2.
    public var xScale: Double
    /// The x the stretch keeps in place. Version 2.
    public var xPivot: Double
    /// The x unit `xPivot` is in; nil means the unit the spectrum has when it reaches
    /// the step. In another unit the pivot is converted (`XAxisConversion`). Version 2.
    public var xUnit: XUnit?

    public init(
        xShift: Double = 0, yScale: Double = 1, yShift: Double = 0,
        xScale: Double = 1, xPivot: Double = 0, xUnit: XUnit? = nil
    ) {
        self.xShift = xShift
        self.yScale = yScale
        self.yShift = yShift
        self.xScale = xScale
        self.xPivot = xPivot
        self.xUnit = xUnit
    }

    /// Whether the step stretches or compresses x.
    public var stretchesX: Bool { xScale != 1 }

    /// The version this step is written as: 1 unless it uses the x stretch.
    public var formatVersion: Int {
        stretchesX || xPivot != 0 || xUnit != nil ? 2 : 1
    }

    /// The pivot in `spectrumUnit`, the unit the spectrum reaches the step in.
    public func pivot(in spectrumUnit: XUnit) throws(ProcessingError) -> Double {
        guard let from = xUnit, from != spectrumUnit else { return xPivot }
        guard let converted = XAxisConversion.convert(xPivot, from: from, to: spectrumUnit) else {
            throw .incompatibleUnits("the stretch pivot was set in \(from.symbol), which does not convert to this spectrum's \(spectrumUnit.symbol)")
        }
        return converted
    }

    private enum CodingKeys: String, CodingKey {
        case xShift, yScale, yShift, xScale, xPivot, xUnit
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        xShift = try container.decode(Double.self, forKey: .xShift)
        yScale = try container.decode(Double.self, forKey: .yScale)
        yShift = try container.decode(Double.self, forKey: .yShift)
        xScale = try container.decodeIfPresent(Double.self, forKey: .xScale) ?? 1
        xPivot = try container.decodeIfPresent(Double.self, forKey: .xPivot) ?? 0
        xUnit = try container.decodeIfPresent(XUnit.self, forKey: .xUnit)
    }

    /// Writes the version-2 fields only when they are used, so a plain shift keeps
    /// the bytes older builds wrote.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(xShift, forKey: .xShift)
        try container.encode(yScale, forKey: .yScale)
        try container.encode(yShift, forKey: .yShift)
        guard formatVersion > 1 else { return }
        try container.encode(xScale, forKey: .xScale)
        try container.encode(xPivot, forKey: .xPivot)
        try container.encodeIfPresent(xUnit, forKey: .xUnit)
    }

    /// A step read as version 1, which had no stretch.
    func readAsVersion1() -> Self {
        Self(xShift: xShift, yScale: yScale, yShift: yShift)
    }

    public func adapted(fromParametersVersion version: Int) -> Self {
        version == 1 ? readAsVersion1() : self
    }
}
