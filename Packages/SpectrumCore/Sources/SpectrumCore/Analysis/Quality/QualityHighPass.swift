import Foundation

extension QualitySignal {
    /// The spectrum minus a cubic Savitzky–Golay smooth about `width` cm⁻¹ wide (at
    /// least 7 points). Features narrower than about a third of the width (vapour
    /// lines, noise) stay; condensed-phase bands, tens of cm⁻¹ wide, mostly cancel.
    /// Not finite near the ends and next to saturated points. Nil when the task is
    /// cancelled part way.
    ///
    /// The window is sized from the point spacing around each point, not one spacing
    /// for the whole spectrum: a wavelength axis that is even in nm is uneven in cm⁻¹
    /// (the spacing grows with the wavenumber squared), and a fixed number of points
    /// would then span very different widths in the two water regions.
    func highPass(width: Double) -> [Double]? {
        highPassCounted(width: width)?.values
    }

    /// Windows up to this many points are convolved point by point with the
    /// Savitzky–Golay weights, exactly as before. Wider windows (spacing finer than
    /// about 0.15 cm⁻¹ for the 15 cm⁻¹ high-pass) use running moments, so the cost
    /// stays linear in the number of points instead of growing with points × window.
    static let directHighPassWindow = 101

    /// ``highPass(width:)`` with the number of multiply-adds and moment updates it
    /// took, which the scaling test checks.
    func highPassCounted(width: Double) -> (values: [Double], operations: Int)? {
        guard let wavenumber, a.count >= 30 else { return nil }
        let steps = zip(wavenumber.dropFirst(), wavenumber).map { abs($0 - $1) }
        guard Self.median(steps) > 0 else { return nil }
        let windows = Self.highPassWindows(steps: steps, width: width, count: a.count)
        var weightsByWindow: [Int: [Double]] = [:]
        var moments = RunningMoments()
        var result = [Double](repeating: .nan, count: a.count)
        var operations = 0
        for i in a.indices {
            if i % 4096 == 0, Task.isCancelled { return nil }
            let window = windows[i]
            guard window > 0 else { continue }
            let half = window / 2
            if window > Self.directHighPassWindow {
                operations += moments.move(over: a, from: i - half, through: i + half, center: i)
                if let smooth = moments.smoothed(center: i, half: half) { result[i] = a[i] - smooth }
                continue
            }
            if weightsByWindow[window] == nil {
                weightsByWindow[window] = try? SavitzkyGolay.coefficients(window: window, polynomialOrder: 3)
            }
            guard let weights = weightsByWindow[window] else { continue }
            var smooth = 0.0
            var usable = true
            for (k, weight) in weights.enumerated() {
                let value = a[i - half + k]
                guard value.isFinite else { usable = false; break }
                smooth += weight * value
            }
            operations += window
            if usable { result[i] = a[i] - smooth }
        }
        return (result, operations)
    }

    /// The odd window, in points, centred on each point (0 where none fits): `width`
    /// over the median of the steps within 5 points either side, at least 7.
    static func highPassWindows(steps: [Double], width: Double, count: Int) -> [Int] {
        // An evenly spaced axis (any wavenumber export from an FTIR) has one spacing;
        // the median of equal steps is that step, so skip the per-point sort.
        let uniform = steps.allSatisfy { $0 == steps[0] }
        var scratch = [Double](repeating: 0, count: 10)
        var windows = [Int](repeating: 0, count: count)
        for i in 0..<count {
            let spacing: Double
            if uniform {
                spacing = steps[0]
            } else {
                // Local spacing: the median of the steps within 5 points either side,
                // sorted in a reused buffer (insertion sort on at most 10 values).
                let lower = max(0, i - 5), upper = min(steps.count, i + 5)
                var n = 0
                for step in steps[lower..<upper] {
                    var j = n
                    while j > 0, scratch[j - 1] > step {
                        scratch[j] = scratch[j - 1]
                        j -= 1
                    }
                    scratch[j] = step
                    n += 1
                }
                let mid = n / 2
                spacing = n.isMultiple(of: 2) ? (scratch[mid - 1] + scratch[mid]) / 2 : scratch[mid]
            }
            guard spacing > 0 else { continue }
            // A window wider than the spectrum is skipped below; check before Int()
            // so a tiny spacing cannot overflow it.
            let points = (width / spacing).rounded()
            guard points.isFinite, points < Double(count) else { continue }
            var window = max(7, Int(points))
            if window.isMultiple(of: 2) { window += 1 }
            let half = window / 2
            guard window < count, i >= half, i + half < count else { continue }
            windows[i] = window
        }
        return windows
    }
}

/// Sums Σ (t − p)ᵏ (y_t − r) for k = 0, 1, 2 over a sliding index range, for the
/// wide-window high-pass. A cubic Savitzky–Golay smooth at the centre of a
/// symmetric window of 2m + 1 points is A·Σ y − B·Σ j² y with
/// A = 3(3m² + 3m − 1)/D, B = 15/D and D = (2m − 1)(2m + 1)(2m + 3), so only these
/// moments are needed.
///
/// Precision: the anchor p and reference level r are reset, and the sums rebuilt
/// from scratch, whenever the centre moves more than half a window from p, so the
/// offsets stay within a window and at most about two windows of updates pile up.
/// The sums are compensated (Neumaier). Against direct convolution the high-pass
/// agrees to within 6e-15 of the trace's size for windows of up to about 1500
/// points, the order of the direct sum's own rounding; the tests hold it to 1e-12.
struct RunningMoments {
    private var lower = 0, upper = -1
    private var anchor = 0
    private var level = 0.0
    private var valid = false
    private var s0 = CompensatedSum(), s1 = CompensatedSum(), s2 = CompensatedSum()
    /// Points in the range that are not finite; the smooth there is unusable.
    private var unusable = 0

    /// Moves the summed range to `lower...upper`, returning the number of points
    /// added or removed.
    mutating func move(over values: [Double], from newLower: Int, through newUpper: Int, center: Int) -> Int {
        let half = (newUpper - newLower) / 2
        if !valid || abs(center - anchor) > half || newLower > upper || newUpper < lower {
            anchor = center
            level = values[center].isFinite ? values[center] : 0
            s0 = CompensatedSum(); s1 = CompensatedSum(); s2 = CompensatedSum()
            unusable = 0
            for t in newLower...newUpper { add(values, t, sign: 1) }
            (lower, upper, valid) = (newLower, newUpper, true)
            return newUpper - newLower + 1
        }
        var changes = 0
        while lower < newLower { add(values, lower, sign: -1); lower += 1; changes += 1 }
        while lower > newLower { lower -= 1; add(values, lower, sign: 1); changes += 1 }
        while upper < newUpper { upper += 1; add(values, upper, sign: 1); changes += 1 }
        while upper > newUpper { add(values, upper, sign: -1); upper -= 1; changes += 1 }
        return changes
    }

    private mutating func add(_ values: [Double], _ t: Int, sign: Double) {
        let value = values[t]
        guard value.isFinite else {
            unusable += sign > 0 ? 1 : -1
            return
        }
        let offset = Double(t - anchor)
        let term = sign * (value - level)
        s0.add(term)
        s1.add(offset * term)
        s2.add(offset * offset * term)
    }

    /// The cubic smooth at `center` for the current range (`center` ± `half`), or nil
    /// when a point in it is not finite.
    func smoothed(center: Int, half: Int) -> Double? {
        guard unusable == 0 else { return nil }
        let m = Double(half)
        let d = Double(center - anchor)
        let denominator = (2 * m - 1) * (2 * m + 1) * (2 * m + 3)
        let a = 3 * (3 * m * m + 3 * m - 1) / denominator
        let b = 15 / denominator
        let t0 = s0.value, t1 = s1.value, t2 = s2.value
        // Σ j² y about the centre, from the moments about the anchor.
        let squares = t2 - 2 * d * t1 + d * d * t0
        return level + (a * t0 - b * squares)
    }
}

/// Neumaier's compensated sum: the running error of each addition is kept and added
/// back, so long runs of additions and removals do not drift.
struct CompensatedSum {
    private var sum = 0.0
    private var compensation = 0.0

    mutating func add(_ term: Double) {
        let total = sum + term
        if abs(sum) >= abs(term) {
            compensation += (sum - total) + term
        } else {
            compensation += (term - total) + sum
        }
        sum = total
    }

    var value: Double { sum + compensation }
}
