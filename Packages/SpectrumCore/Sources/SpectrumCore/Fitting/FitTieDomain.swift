import Foundation

// Keeps tied parameters inside their valid domain during a fit (PeakFitter.swift).
// A tied value is `scale · source + offset` and is never fitted itself, so the
// fitter limits the source instead: to the values whose image stays valid.

extension FitTie {
    /// The source values whose tied value lies in `domain`, or nil when there are
    /// none. A zero scale holds the tied value at `offset` whatever the source.
    func sourceValues(keepingTiedValueIn domain: ClosedRange<Double>) -> ClosedRange<Double>? {
        if scale == 0 {
            return domain.contains(offset) ? -Double.infinity...Double.infinity : nil
        }
        let a = (domain.lowerBound - offset) / scale
        let b = (domain.upperBound - offset) / scale
        let low = min(a, b), high = max(a, b)
        guard !low.isNaN, !high.isNaN, low <= high else { return nil }
        return low...high
    }
}

extension PeakFitter {
    /// Where a parameter of `component` may lie when it is tied: its physical
    /// domain (a width above zero, a Lorentz fraction from 0 to 1) intersected with
    /// the component's own bound for it, if any. Nil when the two do not overlap.
    static func tiedDomain(
        of parameter: FitParameter,
        in component: FitComponent,
        minimumWidth: Double
    ) -> ClosedRange<Double>? {
        var low = -Double.infinity
        var high = Double.infinity
        switch parameter {
        case .fwhm: low = minimumWidth
        case .mixing: low = 0; high = 1
        case .center, .height: break
        }
        if let bound = component.bounds[parameter] {
            low = max(low, bound.lowerBound)
            high = min(high, bound.upperBound)
        }
        guard !low.isNaN, !high.isNaN, low <= high else { return nil }
        return low...high
    }
}
