// Prominences and widths for many peaks at once. Walking outward from every
// candidate (``PeakFinder/prominence(at:reach:)``) is quadratic when many peaks
// share one height, since the walk only stops at a strictly higher point: on a
// trace alternating 0, 1, 0, 1 every walk crosses the whole window. These give the
// same bases, prominences and crossings from monotonic stacks in O(n log n).

extension PeakFinder {
    /// The prominence of each of `peaks` (sorted indices inside the window,
    /// ascending), identical to ``prominence(at:reach:)`` for each: the walk on each
    /// side ends before the nearest strictly higher point (or where `reach` stops
    /// it), and its base is the lowest point it passed, the one nearest the peak
    /// when several tie.
    func prominences(of peaks: [Int], reach: Double? = nil) -> [Prominence] {
        guard !peaks.isEmpty, !Task.isCancelled else { return [] }
        var left = [Int](repeating: 0, count: peaks.count)
        var right = [Int](repeating: 0, count: peaks.count)
        // Where a reach stops each walk, before any higher point does.
        var limits: [ClosedRange<Int>]?
        if let reach {
            var ranges: [ClosedRange<Int>] = []
            ranges.reserveCapacity(peaks.count)
            for peak in peaks {
                guard !Task.isCancelled else { return [] }
                ranges.append(reachLimits(of: peak, reach: reach))
            }
            limits = ranges
        }

        // Left to right: the nearest strictly higher point before each peak, and the
        // minima of the points since, the latest of equal values kept.
        var higher: [Int] = []
        var lows = MinimumStack()
        var next = 0
        for i in window where next < peaks.count {
            if i.isMultiple(of: 1024), isCancelled(at: .prominenceForward, point: i) { return [] }
            while let last = higher.last, s[last] <= s[i] { higher.removeLast() }
            var start = (higher.last ?? window.lowerBound - 1) + 1
            higher.append(i)
            lows.push(i, s)
            if i == peaks[next] {
                if let limits { start = max(start, limits[next].lowerBound) }
                // The lowest of start...i: the first stack entry at or after start.
                left[next] = lows.entry { $0 >= start }
                next += 1
            }
        }

        // Right to left, the same with the earliest of equal values kept.
        higher.removeAll(keepingCapacity: true)
        lows = MinimumStack()
        next = peaks.count - 1
        for i in window.reversed() where next >= 0 {
            if i.isMultiple(of: 1024), isCancelled(at: .prominenceBackward, point: i) { return [] }
            while let last = higher.last, s[last] <= s[i] { higher.removeLast() }
            var end = (higher.last ?? window.upperBound) - 1
            higher.append(i)
            lows.push(i, s)
            if i == peaks[next] {
                if let limits { end = min(end, limits[next].upperBound) }
                right[next] = lows.entry { $0 <= end }
                next -= 1
            }
        }

        return peaks.indices.map { k in
            let base = max(s[left[k]], s[right[k]])
            return Prominence(value: s[peaks[k]] - base, base: base, left: left[k], right: right[k])
        }
    }

    /// The first and last points the reach-limited walks from `peak` may take in,
    /// ignoring higher points: those within `reach` in x, and always the first
    /// point past the peak's flat top on each side (as ``prominence(at:reach:)``).
    func reachLimits(of peak: Int, reach: Double) -> ClosedRange<Int> {
        let top = s[peak]
        let lowestX = samples.x[peak] - reach
        let highestX = samples.x[peak] + reach
        var plateauLow = peak, plateauHigh = peak
        while plateauLow > window.lowerBound && s[plateauLow - 1] == top {
            if plateauLow.isMultiple(of: 1024), Task.isCancelled { return peak...peak }
            plateauLow -= 1
        }
        while plateauHigh < window.upperBound - 1 && s[plateauHigh + 1] == top {
            if plateauHigh.isMultiple(of: 1024), Task.isCancelled { return peak...peak }
            plateauHigh += 1
        }
        // x ascends, so the points at or past lowestX are a run ending the window
        // (none when the reach is not a number, as in the walk's comparisons).
        var low = window.lowerBound, high = window.upperBound
        while low < high {
            let mid = (low + high) / 2
            if samples.x[mid] >= lowestX { high = mid } else { low = mid + 1 }
        }
        let first = max(window.lowerBound, min(low, plateauLow - 1))
        low = window.lowerBound
        high = window.upperBound
        while low < high {
            let mid = (low + high) / 2
            if samples.x[mid] <= highestX { low = mid + 1 } else { high = mid }
        }
        let last = min(window.upperBound - 1, max(low - 1, plateauHigh + 1))
        return first...last
    }

    /// One width to measure: the arguments of ``width(atSorted:top:reference:reach:)``
    /// with the prominence it would look up already given as `bases`.
    struct WidthRequest {
        var index: Int
        var top: Double
        var reference: HalfHeightReference
        var bases: Prominence
    }

    /// ``width(atSorted:top:reference:reach:)`` for each request, `requests` in
    /// ascending index. The outward walk to half height becomes a lookup of the
    /// nearest point at or below the level, which a stack of minima holds.
    func widths(_ requests: [WidthRequest]) -> [PeakWidth?] {
        guard !Task.isCancelled else { return [] }
        // Level, or nil when the peak does not stand above its reference.
        let levels: [Double?] = requests.map { request in
            let referenceS: Double = switch request.reference {
            case .baseline(let y): y * direction.sign
            case .prominenceBase: request.bases.base
            }
            guard request.top > referenceS else { return nil }
            return (request.top + referenceS) / 2
        }
        var leftCrossing = [Int?](repeating: nil, count: requests.count)
        var rightCrossing = [Int?](repeating: nil, count: requests.count)

        // The last point before i at or below the level is on the stack of the
        // points before i: a later, lower point would otherwise have removed it.
        var lows = MinimumStack()
        var next = 0
        for i in window where next < requests.count {
            if i.isMultiple(of: 1024), isCancelled(at: .widthForward, point: i) { return [] }
            while next < requests.count && requests[next].index == i {
                if let level = levels[next], s[i] > level,
                   let j = lows.lastEntry(atMost: level, s), j >= requests[next].bases.left {
                    leftCrossing[next] = j
                }
                next += 1
            }
            lows.push(i, s)
        }
        lows = MinimumStack()
        next = requests.count - 1
        for i in window.reversed() where next >= 0 {
            if i.isMultiple(of: 1024), isCancelled(at: .widthBackward, point: i) { return [] }
            while next >= 0 && requests[next].index == i {
                if let level = levels[next], s[i] > level,
                   let j = lows.lastEntry(atMost: level, s), j <= requests[next].bases.right {
                    rightCrossing[next] = j
                }
                next -= 1
            }
            lows.push(i, s)
        }

        return requests.indices.map { k in
            guard let level = levels[k], let j = leftCrossing[k], let l = rightCrossing[k] else { return nil }
            let left = crossing(from: j, to: j + 1, level: level)
            let right = crossing(from: l - 1, to: l, level: level)
            return PeakWidth(level: level * direction.sign, left: left, right: right)
        }
    }
}

/// Indices pushed in one direction, keeping only those lower than every point
/// pushed after them (an equal later point replaces an earlier one). Values rise
/// from the bottom of the stack to the top, and indices run in push order.
struct MinimumStack {
    private(set) var entries: [Int] = []

    mutating func push(_ i: Int, _ s: [Double]) {
        while let last = entries.last, s[last] >= s[i] { entries.removeLast() }
        entries.append(i)
    }

    /// The bottom-most entry satisfying `condition`, which must hold for a top part
    /// of the stack (here: indices on the near side of a bound). The stack is never
    /// empty when this is asked, and the top entry always qualifies.
    func entry(where condition: (Int) -> Bool) -> Int {
        var low = 0, high = entries.count - 1
        while low < high {
            let mid = (low + high) / 2
            if condition(entries[mid]) { high = mid } else { low = mid + 1 }
        }
        return entries[low]
    }

    /// The top-most entry whose value is at most `level`: the most recently pushed
    /// point at or below it. Nil when none is.
    func lastEntry(atMost level: Double, _ s: [Double]) -> Int? {
        // Entries at or below the level form a bottom part of the stack.
        var low = 0, high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if s[entries[mid]] <= level { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? entries[low - 1] : nil
    }
}
