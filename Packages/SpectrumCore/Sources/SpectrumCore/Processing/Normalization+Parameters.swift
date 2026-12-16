import Foundation

extension NormalizeParameters {
    /// The normalization these settings describe on a spectrum whose x unit is
    /// `spectrumUnit`. Positions stored in another unit (`xUnit`) are converted;
    /// a picked peak's window is converted as the interval x ± window, which stays
    /// around the same band although it is no longer symmetric in the new unit.
    public func method(on spectrumUnit: XUnit) throws(ProcessingError) -> NormalizationMethod {
        let from = xUnit ?? spectrumUnit
        func converted(_ value: Double) throws(ProcessingError) -> Double {
            guard let result = XAxisConversion.convert(value, from: from, to: spectrumUnit) else {
                throw Self.unitError(from: from, to: spectrumUnit)
            }
            return result
        }
        func converted(_ range: ClosedRange<Double>) throws(ProcessingError) -> ClosedRange<Double> {
            guard let result = XAxisConversion.convert(range, from: from, to: spectrumUnit) else {
                throw Self.unitError(from: from, to: spectrumUnit)
            }
            return result
        }
        switch mode {
        case .peak:
            guard let x = referenceX else { return .peak(range: try range.map(converted), target: target) }
            guard x.isFinite else { throw .invalidParameter("the peak position must be a finite number") }
            let halfWidth = peakWindow ?? 0
            guard halfWidth.isFinite, halfWidth >= 0 else {
                throw .invalidParameter("the peak window must be zero or more")
            }
            return .peakNear(x: try converted(x), window: try converted((x - halfWidth)...(x + halfWidth)), target: target)
        case .area:
            return .area(range: try range.map(converted), baseline: areaBaseline ?? .zero, target: target)
        case .value:
            guard let x = referenceX else { throw .invalidParameter("value normalization needs a reference x") }
            return .value(x: try converted(x), target: target)
        }
    }

    private static func unitError(from: XUnit, to: XUnit) -> ProcessingError {
        .incompatibleUnits("the normalization was set in \(from.symbol), which does not convert to this spectrum's \(to.symbol)")
    }
}
