import Foundation

/// How the Waterfall arrangement spreads the spectra: the step between neighbours
/// along x and y as fractions of the plot's own spans, and whether each trace is
/// filled with the plot's background so a front trace hides the ones behind it
/// (`ViewSettings.waterfall`, `PlotViewSpec.waterfall`; format 4). The offsets
/// themselves are computed from these (`WaterfallLayout`), never stored per spectrum.
public struct WaterfallOptions: Sendable, Hashable, Codable {
    /// The step along x, as a fraction of the x span the spectra cover.
    public var dx: Double
    /// The step along y, as a fraction of the tallest spectrum's y span.
    public var dy: Double
    /// Fills under each trace with the background, so the traces behind hide.
    public var fillsUnderTraces: Bool

    public static let defaultDX = 0.02
    public static let defaultDY = 0.6
    /// The steps the controls and the file keep within, as fractions.
    public static let dxRange = 0.0...0.25
    public static let dyRange = 0.0...2.0

    public static let `default` = WaterfallOptions()

    public init(dx: Double = defaultDX, dy: Double = defaultDY, fillsUnderTraces: Bool = false) {
        self.dx = Self.clamped(dx, to: Self.dxRange, fallback: Self.defaultDX)
        self.dy = Self.clamped(dy, to: Self.dyRange, fallback: Self.defaultDY)
        self.fillsUnderTraces = fillsUnderTraces
    }

    private static func clamped(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    private enum CodingKeys: String, CodingKey { case dx, dy, fillsUnderTraces }

    /// Any field may be missing (it reads as its default) and a value outside the
    /// range is kept within it, so a hand-edited file still opens.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            dx: (try? c.decodeIfPresent(Double.self, forKey: .dx)) ?? Self.defaultDX,
            dy: (try? c.decodeIfPresent(Double.self, forKey: .dy)) ?? Self.defaultDY,
            fillsUnderTraces: (try? c.decodeIfPresent(Bool.self, forKey: .fillsUnderTraces)) ?? false
        )
    }

    /// Only what differs from the default is written.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if dx != Self.defaultDX { try c.encode(dx, forKey: .dx) }
        if dy != Self.defaultDY { try c.encode(dy, forKey: .dy) }
        if fillsUnderTraces { try c.encode(true, forKey: .fillsUnderTraces) }
    }

    /// nil when every field is the default, which is how an unset option is stored.
    public var storable: WaterfallOptions? { self == .default ? nil : self }
}

/// The offsets of the Waterfall arrangement: the spectra spread evenly along x and
/// y in display order, drawn back to front. The first spectrum is at the back, so
/// it is shifted furthest (up and to the right on screen) and drawn first; the last
/// is at the front, where its own display offset puts it, and drawn last. Each step
/// from the front adds ``WaterfallOptions/dx`` of the x span and
/// ``WaterfallOptions/dy`` of the largest y span.
///
/// The shifts are computed, never stored per spectrum, and are added on top of each
/// spectrum's own display offset (`TraceTransform`).
public enum WaterfallLayout {
    /// One spectrum's shift, in data units of the plot's axes.
    public struct Shift: Sendable, Hashable {
        public var dx: Double
        public var dy: Double

        public init(dx: Double, dy: Double) {
            self.dx = dx
            self.dy = dy
        }

        public static let zero = Shift(dx: 0, dy: 0)
    }

    /// The shift of each spectrum, in display order.
    ///
    /// `xRanges` are each spectrum's own x range and `yRanges` its y range as drawn
    /// (y scale and shift applied). The x span is that of the x ranges' union, taken
    /// without display x shifts so moving one spectrum along x does not change the
    /// steps; the y span is the largest single y range. `xReversed` is whether the axis runs high to low: the
    /// x shift then goes the other way in data units so it still moves to the right
    /// on screen.
    public static func shifts(
        xRanges: [ClosedRange<Double>], yRanges: [ClosedRange<Double>], options: WaterfallOptions, xReversed: Bool
    ) -> [Shift] {
        let count = min(xRanges.count, yRanges.count)
        guard count > 0 else { return [] }
        let xLow = xRanges[..<count].map(\.lowerBound).min() ?? 0
        let xHigh = xRanges[..<count].map(\.upperBound).max() ?? 0
        let xSpan = xHigh - xLow
        let ySpan = yRanges[..<count].map { $0.upperBound - $0.lowerBound }.max() ?? 0
        let dx = (xSpan.isFinite ? xSpan : 0) * options.dx * (xReversed ? -1 : 1)
        let dy = (ySpan.isFinite ? ySpan : 0) * options.dy
        return (0..<count).map { index in
            let steps = Double(count - 1 - index)
            return Shift(dx: steps * dx, dy: steps * dy)
        }
    }
}
