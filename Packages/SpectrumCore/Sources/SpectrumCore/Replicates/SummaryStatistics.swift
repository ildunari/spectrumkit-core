import Foundation

/// Mean and spread of one measured value over a group of replicates.
///
/// The standard deviation is the sample one (divides by n − 1). The confidence
/// interval is for the mean, from Student's t with n − 1 degrees of freedom, so it
/// widens properly for the 3 to 5 replicates a lab usually runs. With one value
/// there is no spread: the SD, RSD and interval are nil, never zero.
public struct SummaryStatistics: Sendable, Hashable, Codable {
    public var count: Int
    public var mean: Double
    /// Sample standard deviation; nil below two values.
    public var standardDeviation: Double?
    /// SD / √n; nil below two values.
    public var standardError: Double?
    /// 100 · SD / |mean|, also called the coefficient of variation (CV). Nil below
    /// two values or when the mean is zero, where the ratio means nothing.
    public var relativeStandardDeviationPercent: Double?
    /// The confidence level of ``confidenceInterval`` (0.95 for 95 %).
    public var confidenceLevel: Double
    /// The interval for the mean at ``confidenceLevel``; nil below two values.
    public var confidenceInterval: ClosedRange<Double>?
    public var minimum: Double
    public var maximum: Double

    /// Statistics of the finite values in `values`; nil when there are none.
    public init?(_ values: [Double], confidenceLevel: Double = 0.95) {
        let finite = values.filter(\.isFinite)
        guard let minimum = finite.min(), let maximum = finite.max() else { return nil }
        let n = Double(finite.count)
        let mean = finite.reduce(0, +) / n
        self.count = finite.count
        self.mean = mean
        self.minimum = minimum
        self.maximum = maximum
        self.confidenceLevel = confidenceLevel
        guard finite.count >= 2 else { return }
        // Two-pass variance: subtracting the mean first keeps precision when the
        // values sit far from zero (absorbances of 0.8 ± 0.001, wavenumbers).
        let sd = (finite.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / (n - 1)).squareRoot()
        let se = sd / n.squareRoot()
        standardDeviation = sd
        standardError = se
        relativeStandardDeviationPercent = mean == 0 ? nil : 100 * sd / abs(mean)
        if StudentT.isValidConfidenceLevel(confidenceLevel) {
            let half = StudentT.critical(level: confidenceLevel, degreesOfFreedom: n - 1) * se
            let low = mean - half, high = mean + half
            if half.isFinite, half >= 0, low.isFinite, high.isFinite, low <= high {
                confidenceInterval = low...high
            }
        }
    }

    /// Half the width of ``confidenceInterval``.
    public var confidenceHalfWidth: Double? {
        confidenceInterval.map { ($0.upperBound - $0.lowerBound) / 2 }
    }
}
