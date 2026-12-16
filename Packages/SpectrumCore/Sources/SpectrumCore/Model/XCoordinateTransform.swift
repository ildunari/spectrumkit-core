import Foundation

/// The ordered x-coordinate changes made by a successfully replayed history.
/// Translations belong to the unit at that step: converting cm⁻¹ to nm and then
/// shifting by 10 nm is not equivalent to shifting by 10 cm⁻¹ before conversion.
/// This value keeps only coordinate operations, never whole intermediate spectra.
public struct XCoordinateTransform: Sendable, Hashable {
    public let sourceUnit: XUnit
    public private(set) var outputUnit: XUnit
    private var operations: [Operation] = []
    private var isSupported = true

    private enum Operation: Sendable, Hashable {
        case convert(XUnit, XUnit)
        case translate(Double)
        /// x × scale + offset: a Scale/Shift step that stretches x.
        case affine(scale: Double, offset: Double)
    }

    public init(sourceUnit: XUnit) {
        self.sourceUnit = sourceUnit
        outputUnit = sourceUnit
    }

    /// Record a step only after it has successfully run, with its actual input and
    /// output. Disabled or skipped steps must not be recorded. A prefix replay can
    /// copy this value and append the remaining successful steps.
    public mutating func record(_ parameters: ProcessingParameters, before: Spectrum, after: Spectrum) {
        guard before.xUnit == outputUnit else { isSupported = false; return }
        switch parameters {
        case .pixelCalibration, .ramanShift:
            // These need a calibration-specific inverse, not an ordinary unit
            // conversion. Refuse a misleading note position, even when a pixel
            // calibration happens to retain the same unit.
            isSupported = false
        case let .scaleShift(p) where p.stretchesX:
            guard before.xUnit == after.xUnit, p.xScale > 0, let pivot = try? p.pivot(in: before.xUnit) else {
                isSupported = false
                break
            }
            operations.append(.affine(scale: p.xScale, offset: pivot * (1 - p.xScale) + p.xShift))
        default:
            if before.xUnit != after.xUnit {
                operations.append(.convert(before.xUnit, after.xUnit))
            }
            let shift = parameters.xShift(before: before, after: after)
            if shift != 0 { operations.append(.translate(shift)) }
        }
        outputUnit = after.xUnit
    }

    /// A coordinate on the imported spectrum, expressed in `unit`, moved through
    /// the history and then converted to the requested display `axis`.
    public func forward(_ x: Double, from unit: XUnit, to axis: XUnit) -> Double? {
        guard isSupported, x.isFinite,
              var value = XAxisConversion.convert(x, from: unit, to: sourceUnit), value.isFinite else { return nil }
        for operation in operations {
            switch operation {
            case let .convert(from, to):
                guard let converted = XAxisConversion.convert(value, from: from, to: to) else { return nil }
                value = converted
            case let .translate(shift): value += shift
            case let .affine(scale, offset): value = value * scale + offset
            }
            guard value.isFinite else { return nil }
        }
        guard let result = XAxisConversion.convert(value, from: outputUnit, to: axis), result.isFinite else { return nil }
        return result
    }

    /// The inverse of `forward`, in the imported spectrum's `sourceUnit`. Reverse
    /// both the order of operations and each operation itself before storing a note.
    public func inverse(_ x: Double, from axis: XUnit) -> Double? {
        guard isSupported, x.isFinite,
              var value = XAxisConversion.convert(x, from: axis, to: outputUnit), value.isFinite else { return nil }
        for operation in operations.reversed() {
            switch operation {
            case let .convert(from, to):
                guard let converted = XAxisConversion.convert(value, from: to, to: from) else { return nil }
                value = converted
            case let .translate(shift): value -= shift
            case let .affine(scale, offset): value = (value - offset) / scale
            }
            guard value.isFinite else { return nil }
        }
        return value
    }
}
