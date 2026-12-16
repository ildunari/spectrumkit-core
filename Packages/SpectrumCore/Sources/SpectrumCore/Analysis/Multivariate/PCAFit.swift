import Foundation

/// The numerical core of PCA: centre (and optionally scale) the rows, take a thin
/// SVD Z = U·diag(σ)·Vᵀ (``ThinSVD``, no channels × channels matrix), and fix each
/// component's sign.
struct PCAFit {
    let means: [Double]
    let scales: [Double]
    let singularValues: [Double]
    /// Right singular vectors, sign-fixed, for every supported component.
    let loadings: [[Double]]
    /// ‖Z‖², the total sum of squares of the scaled rows.
    let totalSquares: Double
    let n: Int
    /// Components the data support: at most n − 1 after centring, and only singular
    /// values above numpy's `matrix_rank` tolerance, σ_max·max(n, p)·ε.
    let maximumComponents: Int

    init(rows x: [[Double]], scaling: PLSScaling) throws(PCAError) {
        let n = x.count
        let p = x[0].count
        let count = Double(n)
        var means = [Double](repeating: 0, count: p)
        for row in x { for j in 0..<p { means[j] += row[j] } }
        for j in 0..<p { means[j] /= count }
        var scales = [Double](repeating: 1, count: p)
        if scaling == .autoscale {
            var squares = [Double](repeating: 0, count: p)
            for row in x { for j in 0..<p { squares[j] += (row[j] - means[j]) * (row[j] - means[j]) } }
            for j in 0..<p {
                let sd = (squares[j] / (count - 1)).squareRoot()
                // A constant channel carries nothing; leave it unscaled (all zeros after centring).
                scales[j] = sd > 0 ? sd : 1
            }
        }
        let z = x.map { row in (0..<p).map { (row[$0] - means[$0]) / scales[$0] } }
        let total = z.reduce(0) { $0 + $1.reduce(0) { $0 + $1 * $1 } }
        guard total > 0, total.isFinite else { throw .noVariance }

        let svd = try ThinSVD(rows: z)
        let largest = svd.singularValues.first ?? 0
        let tolerance = largest * Double(max(n, p)) * Double.ulpOfOne
        let rank = svd.singularValues.prefix { $0 > tolerance }.count
        let maximum = min(rank, n - 1)
        guard maximum >= 1 else { throw .noVariance }

        self.loadings = (0..<maximum).map { Self.signFixed(svd.right[$0]) }
        self.singularValues = Array(svd.singularValues.prefix(maximum))
        self.means = means
        self.scales = scales
        self.totalSquares = total
        self.n = n
        self.maximumComponents = maximum
    }

    /// The vector with its largest-magnitude entry (the first, on an exact tie) positive.
    static func signFixed(_ v: [Double]) -> [Double] {
        var best = 0
        for j in v.indices where abs(v[j]) > abs(v[best]) { best = j }
        return v[best] < 0 ? v.map { -$0 } : v
    }

    func eigenvalue(_ a: Int) -> Double { singularValues[a] * singularValues[a] / Double(n - 1) }
    func explainedRatio(_ a: Int) -> Double { singularValues[a] * singularValues[a] / totalSquares }

    func model(
        components k: Int, grid: [Double], range: ClosedRange<Double>, excluded: [ClosedRange<Double>],
        pretreatment: PCARowPretreatment, scaling: PLSScaling, xUnit: XUnit, yUnit: YUnit
    ) -> PCAModel {
        PCAModel(
            formatVersion: PCAModel.currentFormatVersion, xUnit: xUnit, yUnit: yUnit, range: range,
            excludedRanges: excluded, xGrid: grid, rowPretreatment: pretreatment, scaling: scaling,
            means: means, scales: scales, loadings: Array(loadings.prefix(k)),
            eigenvalues: (0..<k).map(eigenvalue), explainedVarianceRatio: (0..<k).map(explainedRatio),
            totalVariance: totalSquares / Double(n - 1), trainingSampleCount: n,
            hotellingLimit: PLSFit.hotellingLimit(components: k, samples: n, confidence: 0.99),
            residualLimit: nil, limitConfidence: 0.99, signConvention: PCAModel.signConventionName)
    }

    /// Box's approximation to the training residuals, as for PLS; nil when the
    /// residuals are rounding noise against the data (nothing is left to describe).
    static func residualLimit(_ q: [Double], total: Double) -> Double? {
        let mean = q.reduce(0, +) / Double(q.count)
        guard mean > total * 1e-20 else { return nil }
        return PLSFit.residualLimit(q, confidence: 0.99)
    }
}
