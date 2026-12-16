import Foundation

/// Moves the plot's keyboard cursor between samples.
public enum PlotKeyboardStep {
    /// The sample `steps` samples from `index` towards the right of the screen
    /// (positive `steps`) or the left (negative). The direction along the array comes
    /// from the sample order and the axis orientation, never from where a clamped
    /// candidate landed, so a step past either end stops on the end sample.
    ///
    /// Samples with the same x count as one stop, so a step always moves the cursor
    /// on screen unless it is already at the end. Unordered x is walked in order of
    /// x value; the returned index is then the first sample with the chosen x.
    public static func index(from index: Int, steps: Int, x: [Double], order: SampleOrder, xReversed: Bool) -> Int {
        guard !x.isEmpty else { return 0 }
        let index = min(max(index, 0), x.count - 1)
        guard steps != 0 else { return index }
        // On screen, right means higher x unless the axis is reversed.
        let wantsHigherX = (steps > 0) != xReversed
        let count = abs(steps)

        switch order {
        case .ascending, .descending:
            let delta = (order == .ascending) == wantsHigherX ? 1 : -1
            var current = index
            for _ in 0..<count {
                var next = current + delta
                // Skip samples that share the current x.
                while x.indices.contains(next), x[next] == x[current] { next += delta }
                guard x.indices.contains(next) else { break }
                current = next
            }
            return current
        case .unordered:
            let values = Array(Set(x)).sorted()
            guard let rank = values.firstIndex(of: x[index]) else { return index }
            let target = min(max(rank + (wantsHigherX ? count : -count), 0), values.count - 1)
            return x.firstIndex(of: values[target]) ?? index
        }
    }
}
