import Foundation

/// A short text note pinned to a point on a spectrum's curve, placed with the plot's
/// Annotate tool. The note follows the curve: it stores the entry and an x value on
/// the entry's data before processing moved it along x. The plot replays the
/// successful coordinate conversions and shifts in order
/// (``plottedX(transform:axis:)``), at the curve's height there. So
/// processing, the y unit and the arrangement move it with the line.
public struct TextAnnotation: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    /// The entry whose curve the note points at. A note whose entry is gone is kept
    /// in the file but not drawn.
    public var entryID: UUID
    /// x of the point on the entry's data before any x shift, in ``xUnit``.
    public var x: Double
    /// The unit of ``x``: the entry's own x unit when placed in the app.
    public var xUnit: XUnit
    public var text: String

    public init(id: UUID = UUID(), entryID: UUID, x: Double, xUnit: XUnit, text: String) {
        self.id = id
        self.entryID = entryID
        self.x = x
        self.xUnit = xUnit
        self.text = text
    }

    /// The note after the successful history's ordered coordinate changes.
    /// Unsupported calibration transforms or invalid coordinates return nil.
    public func plottedX(transform: XCoordinateTransform, axis: XUnit) -> Double? {
        transform.forward(x, from: xUnit, to: axis)
    }

    /// Store a plotted coordinate in the imported spectrum's source unit.
    public static func storedX(plottedX: Double, axis: XUnit, transform: XCoordinateTransform) -> Double? {
        transform.inverse(plottedX, from: axis)
    }

    /// For a history containing translations in one unit only. Histories with
    /// coordinate conversions must use ``plottedX(transform:axis:)`` instead.
    /// Where the note sits on the plotted curve, in `axis`: ``x`` moved by `shift`,
    /// the total x shift the entry's processing applied in its own unit
    /// `spectrumUnit`. nil when the point has no value in either unit.
    public func plottedX(shift: Double, spectrumUnit: XUnit, axis: XUnit) -> Double? {
        guard let own = XAxisConversion.convert(x, from: xUnit, to: spectrumUnit) else { return nil }
        return XAxisConversion.convert(own + shift, from: spectrumUnit, to: axis)
    }

    /// The ``x`` to store for a point placed at `plottedX` (in `axis`) on a curve
    /// that processing shifted by `shift` in its own unit `spectrumUnit`: the
    /// inverse of ``plottedX(shift:spectrumUnit:axis:)``, in `spectrumUnit`.
    public static func storedX(plottedX: Double, axis: XUnit, spectrumUnit: XUnit, shift: Double) -> Double? {
        XAxisConversion.convert(plottedX, from: axis, to: spectrumUnit).map { $0 - shift }
    }
}

extension ProcessingParameters {
    /// Whether the step moves every point along x by one amount: Scale/Shift (by
    /// its x shift) and Align (by the shift it measures). Other steps keep x, drop
    /// points (Cut Range) or require matching x (Combine). A Scale/Shift that
    /// stretches x moves each point by a different amount; `XCoordinateTransform`
    /// records it as a stretch instead.
    public var shiftsX: Bool {
        switch self {
        case let .scaleShift(p): !p.stretchesX
        case .align: true
        default: false
        }
    }

    /// The x shift this step made, read from the spectrum before and after it;
    /// zero for a step that does not shift x or whose output does not line up point
    /// for point with its input.
    public func xShift(before: Spectrum, after: Spectrum) -> Double {
        guard shiftsX, before.xUnit == after.xUnit, before.xValues.count == after.xValues.count,
              let a = before.xValues.first, let b = after.xValues.first else { return 0 }
        let shift = b - a
        return shift.isFinite ? shift : 0
    }
}
