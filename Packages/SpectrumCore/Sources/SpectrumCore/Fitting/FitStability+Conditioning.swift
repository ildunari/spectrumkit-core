import Foundation

// Parameter correlations and conditioning at the best run of a FitStability job.
// Rebuilds the analytic Jacobian of the fitted model from the result's components
// (the same layout PeakFitter fits: free component parameters, then the baseline;
// ties by the chain rule; parameters on a bound left out) without changing
// PeakFitter itself.

extension FitStability {
    static func conditioning(_ report: PeakFitReport) -> FitStabilityConditioning {
        let components = report.result.components
        let indexByID = Dictionary(components.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        var onBound = Set<String>()
        for case let .parameterAtBound(id, parameter) in report.warnings {
            if let index = indexByID[id] { onBound.insert("\(index + 1).\(parameter.rawValue)") }
        }

        // Columns: one per free (not locked, not tied, not on a bound) parameter.
        var labels: [String] = []
        var column: [[FitParameter: Int]] = components.map { _ in [:] }
        for (index, component) in components.enumerated() {
            for parameter in component.model.parameters
            where !component.locked.contains(parameter) && component.ties[parameter] == nil {
                let label = "\(index + 1).\(parameter.rawValue)"
                if onBound.contains(label) { continue }
                column[index][parameter] = labels.count
                labels.append(label)
            }
        }
        var offsetColumn: Int?
        var slopeColumn: Int?
        if let baseline = report.baseline, baseline.kind != .none {
            offsetColumn = labels.count
            labels.append("baseline.offset")
            if baseline.kind == .linear {
                slopeColumn = labels.count
                labels.append("baseline.slope")
            }
        }
        let n = labels.count
        var result = FitStabilityConditioning(parameters: labels)
        guard n > 0 else { return result }

        // JᵀJ, accumulated row by row.
        var a = [Double](repeating: 0, count: n * n)
        var row = [Double](repeating: 0, count: n)
        for x in report.xValues {
            for k in 0..<n { row[k] = 0 }
            for (index, component) in components.enumerated() {
                guard let shape = component.shapeParameters else { continue }
                let gradient = component.model.valueAndGradient(at: x, shape).gradient
                for (position, parameter) in component.model.parameters.enumerated() {
                    if let k = column[index][parameter] {
                        row[k] += gradient[position]
                    } else if let tie = component.ties[parameter], let source = indexByID[tie.sourceID],
                              let k = column[source][parameter] {
                        row[k] += tie.scale * gradient[position]
                    }
                }
            }
            if let offsetColumn { row[offsetColumn] = 1 }
            if let slopeColumn, let baseline = report.baseline { row[slopeColumn] = x - baseline.referenceX }
            for i in 0..<n where row[i] != 0 {
                for j in i..<n { a[i * n + j] += row[i] * row[j] }
            }
        }
        for i in 0..<n {
            for j in 0..<i { a[i * n + j] = a[j * n + i] }
        }

        // Scale to unit diagonal so units do not enter the condition number.
        var d = [Double](repeating: 0, count: n)
        for i in 0..<n {
            guard a[i * n + i] > 0 else { return result }
            d[i] = 1 / a[i * n + i].squareRoot()
        }
        for i in 0..<n {
            for j in 0..<n { a[i * n + j] *= d[i] * d[j] }
        }
        let eigenvalues = symmetricEigenvalues(a, n: n)
        guard let largest = eigenvalues.max(), let smallest = eigenvalues.min() else { return result }
        let condition = smallest > 0 ? largest / smallest : nil
        result.conditionNumber = condition
        // Same threshold the fitter uses before it reports standard errors.
        guard let condition, condition < 1e12, let l = SmallMatrix.cholesky(a, n: n) else { return result }

        var inverse = [Double](repeating: 0, count: n * n)
        for j in 0..<n {
            var e = [Double](repeating: 0, count: n)
            e[j] = 1
            let x = SmallMatrix.solve(factor: l, e, n: n)
            for i in 0..<n { inverse[i * n + j] = x[i] }
        }
        var correlations = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        var largestPair: (Double, Int, Int)?
        for i in 0..<n {
            for j in 0..<n {
                let r = inverse[i * n + j] / (inverse[i * n + i] * inverse[j * n + j]).squareRoot()
                correlations[i][j] = i == j ? 1 : r
                if i < j, largestPair == nil || abs(r) > largestPair!.0 { largestPair = (abs(r), i, j) }
            }
        }
        result.correlations = correlations
        if let largestPair {
            result.largestCorrelation = largestPair.0
            result.largestCorrelationPair = [labels[largestPair.1], labels[largestPair.2]]
        }
        return result
    }

    /// Eigenvalues of a small symmetric matrix by cyclic Jacobi rotations.
    static func symmetricEigenvalues(_ matrix: [Double], n: Int) -> [Double] {
        var a = matrix
        for _ in 0..<100 {
            var off = 0.0
            for i in 0..<n {
                for j in (i + 1)..<n { off += a[i * n + j] * a[i * n + j] }
            }
            if off < 1e-30 { break }
            for p in 0..<n {
                for q in (p + 1)..<n where a[p * n + q] != 0 {
                    let theta = (a[q * n + q] - a[p * n + p]) / (2 * a[p * n + q])
                    let t = (theta >= 0 ? 1 : -1) / (abs(theta) + (theta * theta + 1).squareRoot())
                    let c = 1 / (t * t + 1).squareRoot()
                    let s = t * c
                    for k in 0..<n {
                        let akp = a[k * n + p]
                        let akq = a[k * n + q]
                        a[k * n + p] = c * akp - s * akq
                        a[k * n + q] = s * akp + c * akq
                    }
                    for k in 0..<n {
                        let apk = a[p * n + k]
                        let aqk = a[q * n + k]
                        a[p * n + k] = c * apk - s * aqk
                        a[q * n + k] = s * apk + c * aqk
                    }
                }
            }
        }
        return (0..<n).map { a[$0 * n + $0] }
    }
}
