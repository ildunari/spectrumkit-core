/// How integration handles intervals not included in explicitly supplied coverage.
public enum IntegrationGapPolicy: String, Sendable, Hashable, Codable, CaseIterable {
    /// Refuse a partial measurement rather than presenting it as a whole-band area.
    case requireComplete
    /// Sum only measured intervals. Area is not scaled to fill the missing width.
    case measuredOnly
}

/// Coverage is an acquisition declaration, never a guess based on sample spacing.
/// Each interval must contain at least two distinct measured x positions to
/// contribute area. Overlapping/touching intervals are merged, never double counted.
public struct IntegrationCoverage: Sendable, Hashable, Codable {
    public var requestedRange: ClosedRange<Double>
    public var measuredRanges: [ClosedRange<Double>]
    public var policy: IntegrationGapPolicy
    public var measuredWidth: Double { measuredRanges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) } }
    /// Fraction of the requested width actually integrated (including outer clipping).
    public var fraction: Double { measuredWidth / (requestedRange.upperBound - requestedRange.lowerBound) }
}

extension PreparedIntegration {
    /// Clips declared windows to their actual sampled support, then intersects the
    /// requested range. Interpolation never takes its other endpoint from a gap.
    func integrationWindows(
        _ coverage: [ClosedRange<Double>], requested: ClosedRange<Double>, samples: SortedSamples
    ) throws(AnalysisError) -> [ClosedRange<Double>] {
        guard coverage.allSatisfy({ $0.lowerBound.isFinite && $0.upperBound.isFinite && $0.lowerBound < $0.upperBound }) else {
            throw .invalidCoverage
        }
        var merged: [ClosedRange<Double>] = []
        for window in coverage.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, window.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, window.upperBound)
            } else { merged.append(window) }
        }
        return merged.compactMap { window in
            let first = samples.lowerBound(window.lowerBound)
            let end = samples.lowerBound(window.upperBound)
            let last = end < samples.count && samples.x[end] == window.upperBound ? end : end - 1
            guard first < samples.count, last > first else { return nil }
            let low = max(requested.lowerBound, samples.x[first])
            let high = min(requested.upperBound, samples.x[last])
            return low < high ? low...high : nil
        }
    }
}
