import Foundation

/// Tick positions for one axis, on round numbers (multiples of 1, 2 or 5 × 10ⁿ).
public struct AxisTicks: Sendable, Hashable {
    /// Tick values inside the range, in increasing order.
    public let values: [Double]
    /// Distance between neighbouring ticks.
    public let step: Double
    /// Decimal places needed to print every tick without trailing noise.
    public let fractionDigits: Int

    public init(values: [Double], step: Double, fractionDigits: Int) {
        self.values = values
        self.step = step
        self.fractionDigits = fractionDigits
    }
}

/// "Nice numbers" tick placement (Heckbert, Graphics Gems, 1990): pick a step of
/// 1, 2 or 5 × 10ⁿ so roughly `targetCount` ticks fit the range.
public enum NiceTicks {
    /// With `minimumCount`, a step that leaves fewer ticks than that in the range is
    /// replaced by the next smaller nice step (5 → 2 → 1 × 10ⁿ), up to three times,
    /// as long as that leaves no more than `maximumCount` ticks.
    /// Rounding the step up can otherwise leave a narrow plot (a journal-column
    /// export) with two ticks where the window shows five.
    public static func ticks(in range: ClosedRange<Double>, targetCount: Int, minimumCount: Int, maximumCount: Int = .max) -> AxisTicks {
        var result = ticks(in: range, targetCount: targetCount)
        // A smaller step is kept only while its labels still fit (`maximumCount`),
        // so a short panel does not get more labels than it has room for.
        for _ in 0..<3 where result.values.count < minimumCount && result.step > 0 {
            let smaller = ticks(in: range, step: smallerStep(than: result.step))
            guard smaller.values.count <= maximumCount else { break }
            result = smaller
        }
        return result
    }

    public static func ticks(in range: ClosedRange<Double>, targetCount: Int) -> AxisTicks {
        let span = range.upperBound - range.lowerBound
        guard span > 0, span.isFinite, targetCount > 0 else {
            return AxisTicks(values: [range.lowerBound], step: 0, fractionDigits: 0)
        }
        return ticks(in: range, step: niceStep(span / Double(targetCount)))
    }

    /// The nice step below `step` (which is 1, 2 or 5 × 10ⁿ).
    static func smallerStep(than step: Double) -> Double {
        let magnitude = pow(10, (log10(step)).rounded(.down))
        let fraction = (step / magnitude).rounded()
        if fraction >= 5 { return 2 * magnitude }
        if fraction >= 2 { return magnitude }
        return magnitude / 2
    }

    private static func ticks(in range: ClosedRange<Double>, step: Double) -> AxisTicks {
        let first = (range.lowerBound / step).rounded(.up)
        let last = (range.upperBound / step).rounded(.down)
        var values: [Double] = []
        if last >= first {
            values.reserveCapacity(Int(last - first) + 1)
            var k = first
            while k <= last {
                // Multiplying the integer index avoids drift such as 0.30000000000000004.
                values.append(k * step)
                k += 1
            }
        }
        let digits = max(0, -Int((log10(step)).rounded(.down)))
        return AxisTicks(values: values, step: step, fractionDigits: digits)
    }

    /// The smallest step of the form 1, 2 or 5 × 10ⁿ that is at least `rough`.
    public static func niceStep(_ rough: Double) -> Double {
        guard rough > 0, rough.isFinite else { return 1 }
        let magnitude = pow(10, (log10(rough)).rounded(.down))
        let fraction = rough / magnitude
        let nice: Double
        if fraction <= 1 { nice = 1 }
        else if fraction <= 2 { nice = 2 }
        else if fraction <= 5 { nice = 5 }
        else { nice = 10 }
        return nice * magnitude
    }
}
