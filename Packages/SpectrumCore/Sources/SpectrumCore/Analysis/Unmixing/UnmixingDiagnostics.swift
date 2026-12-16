import Foundation

/// The checks that go with an unmixing fit: residual structure, collinearity of the
/// references and the bootstrap coefficient spread.
enum UnmixingDiagnostics {
    // MARK: Residual

    /// A residual no larger than rounding error on `signalScale` (the largest |y| of the
    /// sample) counts as zero, so an exact fit is not reported as structured.
    static func residualStructure(
        _ residual: [Double], x: [Double], limit: Double, signalScale: Double = 0
    ) -> UnmixingResidualStructure {
        func notAssessed(_ reason: String) -> UnmixingResidualStructure {
            UnmixingResidualStructure(state: .notAssessed, notAssessedReason: reason, lag1Autocorrelation: nil,
                                      largestResidualX: nil, largestResidual: nil, isStructured: false)
        }
        guard residual.count >= 3 else { return notAssessed("fewer than three fit points") }
        let mean = residual.reduce(0, +) / Double(residual.count)
        var den = 0.0, num = 0.0
        for i in residual.indices {
            let d = residual[i] - mean
            den += d * d
            if i + 1 < residual.count { num += d * (residual[i + 1] - mean) }
        }
        let scale = residual.map(abs).max() ?? 0
        guard scale > signalScale * 1e-12 else { return notAssessed("the residual is zero: the references reproduce the sample exactly") }
        let peak = residual.indices.max { abs(residual[$0]) < abs(residual[$1]) }!
        guard den > 0 else {
            // A nonzero constant residual has no variance, so no autocorrelation, but it
            // is the plainest structure there is: an offset the model does not explain.
            return UnmixingResidualStructure(
                state: .assessed, notAssessedReason: nil, lag1Autocorrelation: nil,
                largestResidualX: x[peak], largestResidual: residual[peak], isStructured: true,
                structuredReason: "the residual is a constant \(SpectralUnmixing.format(mean)): an offset the references do not explain")
        }
        let r = num / den
        return UnmixingResidualStructure(
            state: .assessed, notAssessedReason: nil, lag1Autocorrelation: r,
            largestResidualX: x[peak], largestResidual: residual[peak], isStructured: r > limit)
    }

    // MARK: Collinearity

    static func collinearity(
        _ columns: [[Double]], names: [String], componentCount: Int, options: UnmixingOptions
    ) -> UnmixingCollinearity {
        var pairs: [UnmixingCollinearity.Pair] = []
        for a in 0..<componentCount {
            for b in (a + 1)..<componentCount {
                pairs.append(.init(first: names[a], second: names[b], correlation: pearson(columns[a], columns[b])))
            }
        }
        let largest = pairs.compactMap { $0.correlation.map(abs) }.max()
        let condition = conditionNumber(columns)
        let singular = condition == nil
        let tooSimilar = singular || (condition ?? 0) > options.maximumConditionNumber
            || (largest ?? 0) > options.maximumCorrelation
        let reason: String? = componentCount < 2 ? "only one reference" : (largest == nil ? "a reference is flat on the fit grid" : nil)
        return UnmixingCollinearity(
            conditionNumber: condition, isSingular: singular,
            pairwiseState: reason == nil ? .assessed : .notAssessed, pairwiseNotAssessedReason: reason,
            pairs: pairs, largestAbsoluteCorrelation: largest, tooSimilarToSeparate: tooSimilar)
    }

    static func pearson(_ a: [Double], _ b: [Double]) -> Double? {
        let n = Double(a.count)
        let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var sab = 0.0, saa = 0.0, sbb = 0.0
        for i in a.indices {
            sab += (a[i] - ma) * (b[i] - mb)
            saa += (a[i] - ma) * (a[i] - ma)
            sbb += (b[i] - mb) * (b[i] - mb)
        }
        guard saa > 0, sbb > 0 else { return nil }
        return max(-1, min(1, sab / (saa * sbb).squareRoot()))
    }

    /// √(λmax/λmin) of the Gram matrix of the unit-length columns, or nil when the
    /// smallest eigenvalue is at rounding level (a singular design).
    static func conditionNumber(_ columns: [[Double]]) -> Double? {
        let n = columns.count
        let unit = columns.map { column -> [Double] in
            let length = NonNegativeLeastSquares.norm(column)
            return length > 0 ? column.map { $0 / length } : column
        }
        var gram = [Double](repeating: 0, count: n * n)
        for i in 0..<n {
            for j in i..<n {
                let value = NonNegativeLeastSquares.dot(unit[i], unit[j])
                gram[i * n + j] = value
                gram[j * n + i] = value
            }
        }
        let eigenvalues = symmetricEigenvalues(gram, n: n)
        guard let high = eigenvalues.max(), let low = eigenvalues.min(), high > 0 else { return nil }
        guard low > 1e-13 * high else { return nil }
        return (high / low).squareRoot()
    }

    /// Eigenvalues of a small symmetric matrix by cyclic Jacobi rotations (Golub &
    /// Van Loan, *Matrix Computations*, 4th ed., §8.5).
    static func symmetricEigenvalues(_ matrix: [Double], n: Int) -> [Double] {
        var a = matrix
        for _ in 0..<100 {
            var off = 0.0
            for p in 0..<n { for q in 0..<n where p != q { off += a[p * n + q] * a[p * n + q] } }
            if off < 1e-30 { break }
            for p in 0..<n {
                for q in (p + 1)..<n {
                    let apq = a[p * n + q]
                    guard abs(apq) > 1e-300 else { continue }
                    let theta = (a[q * n + q] - a[p * n + p]) / (2 * apq)
                    let t = (theta >= 0 ? 1.0 : -1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
                    let c = 1 / (t * t + 1).squareRoot(), s = t * c
                    for k in 0..<n {
                        let akp = a[k * n + p], akq = a[k * n + q]
                        a[k * n + p] = c * akp - s * akq
                        a[k * n + q] = s * akp + c * akq
                    }
                    for k in 0..<n {
                        let apk = a[p * n + k], aqk = a[q * n + k]
                        a[p * n + k] = c * apk - s * aqk
                        a[q * n + k] = s * apk + c * aqk
                    }
                }
            }
        }
        return (0..<n).map { a[$0 * n + $0] }
    }

    // MARK: Spread

    static func spread(
        columns: [[Double]], fitted: [Double], residual: [Double], free: Set<Int>, names: [String],
        options: UnmixingOptions
    ) -> UnmixingSpread {
        let replicates = options.bootstrapReplicates
        let block = min(options.bootstrapBlockLength, residual.count)
        var spread = UnmixingSpread(
            state: .notAssessed, notAssessedReason: nil, replicates: replicates, blockLength: block,
            seed: options.bootstrapSeed, components: [])
        guard replicates > 0 else {
            spread.notAssessedReason = "no bootstrap replicates were requested"
            return spread
        }
        guard residual.contains(where: { $0 != 0 }) else {
            spread.notAssessedReason = "the residual is zero, so there is no noise to resample"
            return spread
        }
        var generator = SplitMix64(seed: options.bootstrapSeed)
        let m = residual.count
        // Without an offset column the residual need not average zero; resampling it
        // raw would push every replicate's target off the fit by that mean. Circular
        // blocks draw each point equally often, so centring the whole pool suffices.
        let residualMean = residual.reduce(0, +) / Double(m)
        let pool = residual.map { $0 - residualMean }
        var draws = [[Double]](repeating: [], count: names.count)
        var target = [Double](repeating: 0, count: m)
        for _ in 0..<replicates {
            // Circular moving blocks: start anywhere, wrap past the end.
            var i = 0
            while i < m {
                let start = Int(generator.next() % UInt64(m))
                for k in 0..<block where i < m {
                    target[i] = fitted[i] + pool[(start + k) % m]
                    i += 1
                }
            }
            let refit = NonNegativeLeastSquares.solve(columns: columns, target: target, free: free)
            for j in names.indices { draws[j].append(refit.x[j]) }
        }
        spread.state = .assessed
        spread.components = names.indices.map { j in
            let values = draws[j].sorted()
            let mean = values.reduce(0, +) / Double(values.count)
            let variance = values.count > 1
                ? values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count - 1) : 0
            return .init(
                name: names[j], standardDeviation: variance.squareRoot(),
                lowerPercentile: percentile(values, 0.025), upperPercentile: percentile(values, 0.975),
                fractionAtZero: Double(values.filter { $0 == 0 }.count) / Double(values.count))
        }
        return spread
    }

    /// Linear interpolation between order statistics (numpy's default `linear`).
    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard sorted.count > 1 else { return sorted.first ?? 0 }
        let position = p * Double(sorted.count - 1)
        let below = Int(position.rounded(.down)), above = min(below + 1, sorted.count - 1)
        return sorted[below] + (position - Double(below)) * (sorted[above] - sorted[below])
    }
}
