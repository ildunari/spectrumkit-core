/// A deterministic work bound for the exact, pass-per-shift alignment search.
/// The bound includes interpolation, not just grid size × number of shifts: a
/// short comparison window can otherwise walk millions of source points per lag.
/// One-time input validation and target preparation are outside this bound.
struct AlignmentSearchPlan {
    /// Loop visits, not milliseconds: the same request is accepted on every host.
    /// Six visits per grid point cover sampling, mean, covariance, residual/norm,
    /// normalization and correlation. Interpolation search visits are additional.
    static let maximumWork = 64_000_000
    static let tooMuchWork = ProcessingError.invalidParameter(
        "the cross-correlation search is too large (over 64 million sample or interpolation visits); narrow the compared range or lower the largest shift"
    )

    let usesBinaryInterpolation: Bool
    let workPerShift: Int
    let totalWork: Int

    init(gridPointCount: Int, reach: Int, sourcePointCount: Int) throws(ProcessingError) {
        // These are also the existing grid and lag caps. Validate before doing
        // integer arithmetic so even nonsensical plans cannot overflow.
        guard (1...20_001).contains(gridPointCount), (0...20_000).contains(reach), sourcePointCount > 0 else {
            throw Self.tooMuchWork
        }
        // ceil(log2(sourcePointCount)), with no floating-point rounding or count+1
        // overflow. Each binary lookup makes at most this many search iterations.
        let depth = max(1, Int.bitWidth - (sourcePointCount - 1).leadingZeroBitCount)
        let binaryVisits = gridPointCount * depth
        // Walking is cheaper for similar-size grids. Binary lookup is bounded even
        // when the source is much denser than the requested comparison grid.
        usesBinaryInterpolation = sourcePointCount > binaryVisits - depth
        let interpolationVisits = usesBinaryInterpolation ? binaryVisits : sourcePointCount + depth
        workPerShift = 6 * gridPointCount + interpolationVisits
        let shiftCount = 2 * reach + 1
        guard workPerShift <= Self.maximumWork / shiftCount else { throw Self.tooMuchWork }
        totalWork = workPerShift * shiftCount
    }
}

extension LinearInterpolator {
    /// First stored x at or above q (clamped to the last point). Starting each
    /// ascending lag pass here avoids walking the unused source prefix from zero.
    /// This is the same lower-bound search used by `value(at:)`.
    func alignmentStartingBracket(at q: Double) -> Int {
        var low = 0
        var high = x.count - 1
        while low < high {
            let mid = low + (high - low) / 2
            if x[mid] < q { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
