import Foundation

/// What Colorize colors spectra by, as Spectragryph's "colorize by" does.
public enum ColorizeProperty: Sendable, Hashable {
    /// The y value at an x position (straight-line interpolation): a band's height.
    case value(at: Double)
    /// The signed area over an x range against a zero or linear baseline.
    case area(over: ClosedRange<Double>, baseline: IntegrationBaseline)
    /// The spectrum's place in the list: first to last.
    case order

    /// The property's value for one spectrum at `index` of `count`, or nil when it
    /// has none (the position or range lies outside its data).
    public func value(of spectrum: Spectrum, index: Int) -> Double? {
        guard covers(spectrum) else { return nil }
        switch self {
        case .value(let x):
            return SpectrumReadout(spectrum).value(at: x)
        case .area(let range, let baseline):
            return try? spectrum.integrate(over: range, baseline: baseline).area
        case .order:
            return Double(index)
        }
    }

    /// Whether the spectrum's x data reaches the position, or both ends of the range.
    /// An area is not clipped to the data: a cropped spectrum would get part of one.
    public func covers(_ spectrum: Spectrum) -> Bool {
        switch self {
        case .value(let x): spectrum.xRange.contains(x)
        case .area(let range, _): spectrum.xRange.contains(range.lowerBound) && spectrum.xRange.contains(range.upperBound)
        case .order: true
        }
    }
}

/// Color scales for Colorize, from the low end (0) to the high end (1). The stops
/// are the published matplotlib maps (viridis, plasma) and Moreland's cool-warm.
public enum ColorGradient: String, Sendable, Hashable, Codable, CaseIterable {
    case viridis, plasma, coolWarm

    public var title: String {
        switch self {
        case .viridis: "Viridis"
        case .plasma: "Plasma"
        case .coolWarm: "Cool to Warm"
        }
    }

    /// Evenly spaced stops, low to high.
    public var stops: [RGBAColor] {
        let hexes: [Int] = switch self {
        case .viridis: [0x440154, 0x482878, 0x3E4A89, 0x31688E, 0x26828E, 0x1F9E89, 0x35B779, 0x6DCD59, 0xB4DE2C, 0xFDE725]
        case .plasma: [0x0D0887, 0x5B02A3, 0x9A179B, 0xCB4678, 0xEB7852, 0xFBB32F, 0xF0F921]
        case .coolWarm: [0x3B4CC0, 0x7396F5, 0xB0CBFC, 0xDDDDDD, 0xF6BFA6, 0xE7745B, 0xB40426]
        }
        return hexes.map {
            RGBAColor(red: Double(($0 >> 16) & 0xFF) / 255, green: Double(($0 >> 8) & 0xFF) / 255, blue: Double($0 & 0xFF) / 255)
        }
    }

    /// The color at `position` (0 to 1, clamped), blended between the nearest stops.
    public func color(at position: Double) -> RGBAColor {
        let stops = self.stops
        let t = position.isFinite ? min(max(position, 0), 1) : 0.5
        let scaled = t * Double(stops.count - 1)
        let lower = min(Int(scaled.rounded(.down)), stops.count - 2)
        let f = scaled - Double(lower)
        let a = stops[lower], b = stops[lower + 1]
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * f }
        return RGBAColor(red: mix(a.red, b.red), green: mix(a.green, b.green), blue: mix(a.blue, b.blue))
    }
}

/// Colors a set of spectra along a gradient by a property: each spectrum's value,
/// its place between the lowest and highest value (0 to 1), and its color.
public struct Colorization: Sendable, Hashable {
    /// Why a spectrum was left out of a run in the plot's units.
    public enum Issue: Sendable, Hashable {
        /// None of its points has a value in the axis's x unit.
        case noXInAxisUnit(XUnit)
        /// Its y values cannot be shown in the unit the others are measured in.
        case yUnitDiffers(stored: YUnit, shared: YUnit)
        /// Its x data (this range) does not reach the position, or both ends of the
        /// range, so it has no value there or only part of the area.
        case outsideData(ClosedRange<Double>)

        public var description: String {
            switch self {
            case .noXInAxisUnit(let unit): "No values in \(unit.symbol)"
            case .yUnitDiffers(let stored, let shared): "\(stored.label), not \(shared.label)"
            case .outsideData(let range): String(format: "Data covers only %g–%g", range.lowerBound, range.upperBound)
            }
        }
    }

    public struct Item: Sendable, Hashable {
        public var name: String
        /// nil when the spectrum has no value for the property; it keeps its color.
        public var value: Double?
        public var position: Double?
        public var color: RGBAColor?
        /// Set when the spectrum could not be put in the shared units and was left out.
        public var issue: Issue?
    }

    public var property: ColorizeProperty
    public var gradient: ColorGradient
    public var items: [Item]
    /// The lowest and highest value, the ends of the color bar; nil when no
    /// spectrum has a value.
    public var valueRange: ClosedRange<Double>?
    /// The y unit the values are measured in when units were given; nil uses each
    /// spectrum's own.
    public var yUnit: YUnit?

    /// Spectra in `spectra` order. Equal values (or a single spectrum) sit in the
    /// middle of the gradient.
    ///
    /// With `xUnit` and `yUnit` (the plot's axis unit and display unit) each spectrum
    /// is first converted as the plot converts it (`PlotXDisplay`, `PlotYDisplay`),
    /// so a position or range means the same on every spectrum and heights and areas
    /// compare. A spectrum with no point in `xUnit`, or whose y cannot be shown in the
    /// unit the others share, is left out with an ``Issue``. When none converts to
    /// `yUnit` but all share one stored unit (all arbitrary intensity, say), that unit
    /// is used, as the plot draws them as stored.
    public init(_ spectra: [Spectrum], property: ColorizeProperty, gradient: ColorGradient = .viridis, xUnit: XUnit? = nil, yUnit: YUnit? = nil) {
        self.property = property
        self.gradient = gradient
        let (measured, measuredIssues, sharedY) = Self.measured(spectra, property: property, xUnit: xUnit, yUnit: yUnit)
        self.yUnit = sharedY
        var issues = measuredIssues
        for (index, spectrum) in measured.enumerated() {
            if let spectrum, !property.covers(spectrum) { issues[index] = .outsideData(spectrum.xRange) }
        }
        let values = measured.enumerated().map { index, spectrum in
            spectrum.flatMap { property.value(of: $0, index: index) }.flatMap { $0.isFinite ? $0 : nil }
        }
        let positions = Self.positions(for: values)
        let present = values.compactMap { $0 }
        valueRange = present.min().flatMap { low in present.max().map { low...$0 } }
        items = spectra.indices.map { index in
            Item(
                name: spectra[index].name, value: values[index], position: positions[index],
                color: positions[index].map(gradient.color(at:)), issue: issues[index]
            )
        }
    }

    /// The spectra in the shared units (nil where one was left out), why each was
    /// left out, and the y unit used.
    private static func measured(
        _ spectra: [Spectrum], property: ColorizeProperty, xUnit: XUnit?, yUnit: YUnit?
    ) -> (spectra: [Spectrum?], issues: [Issue?], yUnit: YUnit?) {
        var issues: [Issue?] = Array(repeating: nil, count: spectra.count)
        // Order needs nothing from the data; without units each is used as stored.
        if case .order = property { return (spectra, issues, yUnit) }
        guard xUnit != nil || yUnit != nil else { return (spectra, issues, nil) }

        var converted: [(x: [Double], y: PlotYDisplay, xUnit: XUnit)?] = []
        for (index, spectrum) in spectra.enumerated() {
            let axis = xUnit ?? spectrum.xUnit
            guard let x = PlotXDisplay.resolve(x: spectrum.xValues, y: spectrum.yValues, from: spectrum.xUnit, to: axis) else {
                issues[index] = .noXInAxisUnit(axis)
                converted.append(nil)
                continue
            }
            let y = PlotYDisplay.resolve(x.y, from: spectrum.yUnit, requested: yUnit ?? spectrum.yUnit)
            converted.append((x.x, y, axis))
        }
        var shared = yUnit
        let units = Set(converted.compactMap { $0?.y.unit })
        if let requested = yUnit, !units.contains(requested), units.count == 1 {
            shared = units.first
        }
        var result: [Spectrum?] = []
        for (index, entry) in converted.enumerated() {
            guard let entry else {
                result.append(nil)
                continue
            }
            if let shared, entry.y.unit != shared {
                issues[index] = .yUnitDiffers(stored: entry.y.unit, shared: shared)
                result.append(nil)
                continue
            }
            let source = spectra[index]
            result.append(try? Spectrum(
                id: source.id, name: source.name, xValues: entry.x, yValues: entry.y.values,
                xUnit: entry.xUnit, yUnit: entry.y.unit
            ))
        }
        return (result, issues, shared)
    }

    /// Each value's place between the lowest (0) and the highest (1); nil stays nil.
    public static func positions(for values: [Double?]) -> [Double?] {
        let present = values.compactMap { $0 }
        guard let low = present.min(), let high = present.max() else { return values.map { _ in nil } }
        // Halved first, so values near both ends of Double's range can't overflow.
        let span = high / 2 - low / 2
        return values.map { value in
            value.map { span > 0 ? min(max(($0 / 2 - low / 2) / span, 0), 1) : 0.5 }
        }
    }

    /// How many spectra got a color.
    public var coloredCount: Int { items.filter { $0.color != nil }.count }
}

extension RGBAColor {
    /// "#RRGGBB", for tables and the command line.
    public var hexString: String {
        func byte(_ value: Double) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}
