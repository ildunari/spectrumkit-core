import Foundation

extension QuantErrorMetrics {
    /// Metrics of `predicted` against `reference`, pairwise; nil for no values.
    init?(predicted: [Double], reference: [Double]) {
        precondition(predicted.count == reference.count)
        guard !predicted.isEmpty else { return nil }
        let errors = zip(predicted, reference).map { $0 - $1 }
        let n = Double(errors.count)
        let stats = SummaryStatistics(errors)
        count = errors.count
        rmse = (errors.reduce(0) { $0 + $1 * $1 } / n).squareRoot()
        bias = errors.reduce(0, +) / n
        sep = stats?.standardDeviation
        let meanReference = reference.reduce(0, +) / n
        let sst = reference.reduce(0) { $0 + ($1 - meanReference) * ($1 - meanReference) }
        let sse = errors.reduce(0) { $0 + $1 * $1 }
        rSquared = errors.count >= 2 && sst > 0 ? 1 - sse / sst : nil
    }
}

/// Groupings and sample-level averaging shared by the external test, the
/// baselines and cross-validation.
enum QuantValidationMath {
    /// The sample each row belongs to: its declared ID, else its own row (so an
    /// undeclared row is never merged with another).
    static func sampleKeys(_ ids: [String?]) -> [String] {
        ids.enumerated().map { index, id in id.map { "id:" + $0 } ?? "row:\(index)" }
    }

    /// Mean prediction and the shared reference per sample, in first-appearance order.
    /// Replicates of one sample must share one reference value.
    static func sampleMeans(
        predicted: [Double], reference: [Double], keys: [String]
    ) throws(QuantificationError) -> (predicted: [Double], reference: [Double]) {
        var order: [String] = []
        var sums: [String: (sum: Double, count: Int, reference: Double)] = [:]
        for i in keys.indices {
            let key = keys[i]
            if let existing = sums[key] {
                let scale = Swift.max(1, abs(existing.reference), abs(reference[i]))
                guard abs(existing.reference - reference[i]) <= 1e-12 * scale else {
                    throw .invalidValidationInput(
                        "replicates of sample \"\(key.dropFirst(3))\" have different reference values (\(existing.reference) and \(reference[i]))")
                }
                sums[key] = (existing.sum + predicted[i], existing.count + 1, existing.reference)
            } else {
                order.append(key)
                sums[key] = (predicted[i], 1, reference[i])
            }
        }
        return (order.map { sums[$0]!.sum / Double(sums[$0]!.count) }, order.map { sums[$0]!.reference })
    }

    /// Observation-weighted error per label, in first-appearance order.
    static func groups(
        labels: [String], predicted: [Double], reference: [Double], keys: [String]
    ) -> [QuantGroupError] {
        var order: [String] = []
        var members: [String: [Int]] = [:]
        for (i, label) in labels.enumerated() {
            if members[label] == nil { order.append(label) }
            members[label, default: []].append(i)
        }
        return order.compactMap { label in
            let rows = members[label]!
            guard let metrics = QuantErrorMetrics(predicted: rows.map { predicted[$0] }, reference: rows.map { reference[$0] })
            else { return nil }
            return QuantGroupError(
                label: label, observations: rows.count, samples: Set(rows.map { keys[$0] }).count, metrics: metrics)
        }
    }

    /// Equal-width bins over the calibration range, plus below/above-range groups,
    /// by reference value. Empty bins are left out.
    static func concentrationBins(
        range: ClosedRange<Double>, bins: Int, predicted: [Double], reference: [Double], keys: [String]
    ) -> [QuantGroupError] {
        let k = Swift.max(1, bins)
        let width = (range.upperBound - range.lowerBound) / Double(k)
        var assignment: [Int] = []  // -1 below, k above
        for r in reference {
            if r < range.lowerBound && !range.containsAllowingRounding(r) { assignment.append(-1) }
            else if r > range.upperBound && !range.containsAllowingRounding(r) { assignment.append(k) }
            else if width <= 0 { assignment.append(0) }
            else { assignment.append(Swift.min(k - 1, Swift.max(0, Int(((r - range.lowerBound) / width).rounded(.down))))) }
        }
        return (-1...k).compactMap { bin in
            let rows = assignment.indices.filter { assignment[$0] == bin }
            guard let metrics = QuantErrorMetrics(predicted: rows.map { predicted[$0] }, reference: rows.map { reference[$0] })
            else { return nil }
            let label: String
            var lower: Double?
            var upper: Double?
            switch bin {
            case -1: label = "below calibration range"; upper = range.lowerBound
            case k: label = "above calibration range"; lower = range.upperBound
            default:
                label = "bin \(bin + 1) of \(k)"
                lower = range.lowerBound + Double(bin) * width
                upper = bin == k - 1 ? range.upperBound : range.lowerBound + Double(bin + 1) * width
            }
            return QuantGroupError(
                label: label, observations: rows.count, samples: Set(rows.map { keys[$0] }).count, metrics: metrics,
                lowerBound: lower, upperBound: upper)
        }
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }
}
