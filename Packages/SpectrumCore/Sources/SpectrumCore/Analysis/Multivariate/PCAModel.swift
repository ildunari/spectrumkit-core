import Foundation

/// A frozen principal component model: the grid and preprocessing it was fitted
/// with (channel means and scales included) and its loadings. ``project(_:grid:)``
/// places new spectra in it without refitting, so adding an unknown never moves the
/// training samples' scores.
///
/// For a preprocessed row x (after the row pretreatment) the scaled row is
/// zⱼ = (xⱼ − meanⱼ)/scaleⱼ, the scores are tₐ = z·pₐ, Hotelling's T² is
/// Σₐ tₐ²/λₐ and the Q residual is ‖z − Σₐ tₐpₐ‖², both in scaled units.
///
/// Sign convention: each loading pₐ is flipped so that its entry of largest
/// magnitude is positive (the first such entry on an exact tie). A singular vector's
/// sign is otherwise arbitrary, so this keeps scores and loadings the same from run
/// to run and across platforms. Two near-equal largest entries can still swap with
/// rounding; compare loadings up to sign when that matters.
///
/// What the model does not say: principal components describe variance in the
/// training spectra, whatever caused it — baseline, water vapour, detector drift and
/// sample presentation included. A cluster in the scores does not establish a
/// chemical class, and a loading is a direction of variation, not the spectrum of a
/// pure component.
public struct PCAModel: Sendable, Hashable, Codable {
    public static let currentFormatVersion = 1
    public static let signConventionName = "largest-absolute-loading-positive"

    public var formatVersion: Int
    public var xUnit: XUnit
    public var yUnit: YUnit
    /// The x range read, resolved (the first spectrum's range when none was given).
    public var range: ClosedRange<Double>
    public var excludedRanges: [ClosedRange<Double>]
    /// The model's channels, ascending.
    public var xGrid: [Double]
    public var rowPretreatment: PCARowPretreatment
    public var scaling: PLSScaling
    /// Channel means of the training rows (after the row pretreatment).
    public var means: [Double]
    /// Channel divisors: standard deviations (n − 1) when autoscaling, else 1. A
    /// channel with no spread keeps 1.
    public var scales: [Double]
    /// Unit-length loadings pₐ, one row per component, each the length of ``xGrid``.
    public var loadings: [[Double]]
    /// Variance of each component's training scores, σₐ²/(n − 1).
    public var eigenvalues: [Double]
    /// σₐ² over the total sum of squares of the scaled training rows.
    public var explainedVarianceRatio: [Double]
    /// Total variance of the scaled training rows, ‖Z‖²/(n − 1).
    public var totalVariance: Double
    public var trainingSampleCount: Int
    /// Approximate limits a new spectrum's T² and Q are compared with, at
    /// ``limitConfidence``: T² by the F distribution for a new observation, Q by
    /// Box's χ² approximation to the training residuals (the same formulas as
    /// ``PLSModel``). They assume roughly normal scores and residuals and are not a
    /// probability of class membership. nil when they cannot be estimated.
    public var hotellingLimit: Double?
    public var residualLimit: Double?
    public var limitConfidence: Double
    public var signConvention: String

    public var componentCount: Int { loadings.count }

    var selection: SpectralMatrix.Selection { .init(range: range, excluded: excludedRanges) }

    public func validate() throws(PCAError) {
        guard formatVersion == Self.currentFormatVersion else {
            throw .invalidModel("unsupported format version \(formatVersion)")
        }
        guard signConvention == Self.signConventionName else {
            throw .invalidModel("unknown sign convention \"\(signConvention)\"")
        }
        let p = xGrid.count
        let k = loadings.count
        guard p > 0, k > 0, means.count == p, scales.count == p, loadings.allSatisfy({ $0.count == p }),
              eigenvalues.count == k, explainedVarianceRatio.count == k
        else { throw .invalidModel("array lengths do not match the grid and component count") }
        guard zip(xGrid, xGrid.dropFirst()).allSatisfy({ $0 < $1 }) else {
            throw .invalidModel("grid x values are not strictly ascending")
        }
        guard (means + scales + xGrid + loadings.flatMap { $0 }).allSatisfy(\.isFinite),
              scales.allSatisfy({ $0 > 0 }), eigenvalues.allSatisfy({ $0 > 0 && $0.isFinite }),
              trainingSampleCount > k
        else { throw .invalidModel("non-finite values, non-positive scales or eigenvalues, or too few samples") }
        // Projection treats the loadings as an orthonormal basis.
        guard k <= p else { throw .invalidModel("\(k) components on a grid of \(p) channels") }
        for a in 0..<k {
            for b in a..<k {
                let expected = a == b ? 1.0 : 0.0
                guard abs(PLSFit.dot(loadings[a], loadings[b]) - expected) <= 1e-6 else {
                    throw .invalidModel("the loadings are not orthonormal (PC\(a + 1) · PC\(b + 1))")
                }
            }
        }
        guard limitConfidence.isFinite, limitConfidence > 0, limitConfidence < 1 else {
            throw .invalidModel("limit confidence \(limitConfidence) is not between 0 and 1")
        }
        for (name, limit) in [("T²", hotellingLimit), ("Q", residualLimit)] {
            if let limit, !(limit.isFinite && limit >= 0) {
                throw .invalidModel("the \(name) limit \(limit) is not a finite, non-negative number")
            }
        }
    }

    /// Scores, T² and Q of one row already on ``xGrid`` and pretreated.
    func analyze(_ row: [Double]) -> (scores: [Double], hotellingT2: Double, residualQ: Double) {
        var z = (0..<row.count).map { (row[$0] - means[$0]) / scales[$0] }
        var scores: [Double] = []
        var t2 = 0.0
        for a in 0..<componentCount {
            let t = PLSFit.dot(z, loadings[a])
            scores.append(t)
            t2 += t * t / eigenvalues[a]
        }
        // Subtract every component after all scores are taken: loadings are
        // orthonormal, so this equals successive deflation to rounding.
        for a in 0..<componentCount {
            let t = scores[a]
            for j in z.indices { z[j] -= t * loadings[a][j] }
        }
        return (scores, t2, z.reduce(0) { $0 + $1 * $1 })
    }

    /// The row the given scores reconstruct, in the units of the pretreated input:
    /// meanⱼ + scaleⱼ·Σₐ tₐpₐⱼ.
    public func reconstruct(scores: [Double]) -> [Double] {
        (0..<xGrid.count).map { j in
            var sum = 0.0
            for a in 0..<min(scores.count, componentCount) { sum += scores[a] * loadings[a][j] }
            return means[j] + scales[j] * sum
        }
    }

    /// Places spectra in the model without refitting it. Each spectrum must share the
    /// model's units and cover its grid; with ``PCAGridPolicy/requireCommon`` it must
    /// also have exactly the grid's x values inside the model's channels.
    public func project(
        _ spectra: [(name: String, spectrum: Spectrum)], grid policy: PCAGridPolicy = .requireCommon
    ) throws(PCAError) -> [PCAProjection] {
        try validate()
        var results: [PCAProjection] = []
        for item in spectra {
            if Task.isCancelled { throw .cancelled }
            let read = try SpectralMatrix.row(
                item.spectrum, name: item.name, grid: xGrid, selection: selection, policy: policy,
                xUnit: xUnit, yUnit: yUnit, pretreatment: rowPretreatment)
            let analysis = analyze(read.row)
            results.append(PCAProjection(
                name: item.name, scores: analysis.scores, hotellingT2: analysis.hotellingT2,
                residualQ: analysis.residualQ,
                hotellingCheck: .init(value: analysis.hotellingT2, limit: hotellingLimit),
                residualCheck: .init(value: analysis.residualQ, limit: residualLimit),
                interpolated: read.interpolated))
        }
        return results
    }
}

/// A projected spectrum's T² or Q against the model's approximate limit.
public enum PCALimitCheck: String, Sendable, Hashable, Codable {
    case withinLimit
    case exceedsLimit
    /// The model has no limit to compare with (too few samples, or no residual left).
    case notAssessed

    init(value: Double, limit: Double?) {
        guard let limit else { self = .notAssessed; return }
        self = value > limit ? .exceedsLimit : .withinLimit
    }
}

/// One spectrum placed in a frozen ``PCAModel``.
public struct PCAProjection: Sendable, Hashable, Codable {
    public var name: String
    public var scores: [Double]
    /// Distance inside the model's component plane, in units of the training spread.
    public var hotellingT2: Double
    /// What the model's components cannot describe, in scaled units.
    public var residualQ: Double
    public var hotellingCheck: PCALimitCheck
    public var residualCheck: PCALimitCheck
    /// Whether the spectrum was interpolated onto the model's grid.
    public var interpolated: Bool
}
