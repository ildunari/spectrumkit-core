import Foundation

/// One principal component's share of the variance (one row of a scree table).
public struct PCAComponentSummary: Sendable, Hashable, Codable {
    /// 1-based component number.
    public var component: Int
    public var singularValue: Double
    /// Variance of the component's scores, σ²/(n − 1).
    public var eigenvalue: Double
    /// σ² over the total sum of squares of the scaled rows.
    public var explainedVarianceRatio: Double
    public var cumulativeExplainedVarianceRatio: Double
    /// Whether the component is kept in the model.
    public var retained: Bool
}

/// One training spectrum's place in the model, with its metadata.
public struct PCASampleScore: Sendable, Hashable, Codable {
    public var name: String
    /// Values in ``PCAResult/groupColumns`` order; nil where the sample has no value.
    public var groups: [String?]
    public var scores: [Double]
    public var hotellingT2: Double
    /// Reconstruction residual with the retained components, in scaled units.
    public var residualQ: Double
    /// Whether the spectrum was interpolated onto the grid (only with ``PCAGridPolicy/interpolate``).
    public var interpolated: Bool
}

/// A principal component analysis of a set of spectra: the frozen model, the
/// variance each component explains, and every training spectrum's scores.
///
/// Read ``notes`` before reading meaning into the scores.
public struct PCAResult: Sendable, Hashable, Codable {
    public static let currentFormatVersion = 1
    /// What the numbers do and do not show; carried in every result so a saved or
    /// printed analysis keeps them.
    public static let interpretationNotes = [
        "Principal components describe variance in these spectra after the declared preprocessing, whatever caused it: baseline, water vapour, detector drift and sample presentation included.",
        "A cluster or separation in the scores does not establish a chemical class; colour the scores by preparation batch and instrument to look for confounding.",
        "Loadings are directions of variation, not spectra of pure components.",
        "T² and Q limits are approximate (normal-theory) reference lines, not probabilities of class membership.",
    ]

    public var formatVersion: Int
    public var options: PCAOptions
    public var model: PCAModel
    /// Every component the data support, retained or not, for a scree plot.
    public var components: [PCAComponentSummary]
    public var groupColumns: [String]
    public var samples: [PCASampleScore]
    public var notes: [String]

    /// Fits the model. The first spectrum sets the grid and the units; see
    /// ``PCAOptions`` and ``PCAGridPolicy`` for what the others must match.
    ///
    /// - Parameter groupColumns: the metadata columns copied into the scores table, in
    ///   order. Default: every key any sample has, sorted.
    public init(samples: [PCASample], options: PCAOptions, groupColumns: [String]? = nil) throws(PCAError) {
        guard samples.count >= 3 else { throw .tooFewSpectra(count: samples.count, needed: 3) }
        let first = samples[0].spectrum
        let range = options.range ?? first.xRange
        guard range.lowerBound.isFinite, range.upperBound.isFinite,
              options.excludedRanges.allSatisfy({ $0.lowerBound.isFinite && $0.upperBound.isFinite })
        else { throw .invalidRange("range ends must be finite numbers") }
        let selection = SpectralMatrix.Selection(range: range, excluded: options.excludedRanges)
        let matrix = try SpectralMatrix(
            samples.map { ($0.name, $0.spectrum) }, selection: selection, policy: options.grid,
            pretreatment: options.rowPretreatment)
        let fit = try PCAFit(rows: matrix.rows, scaling: options.scaling)
        guard options.components >= 1, options.components <= fit.maximumComponents else {
            throw .tooManyComponents(requested: options.components, maximum: fit.maximumComponents)
        }
        let k = options.components
        let n = samples.count
        let model = fit.model(
            components: k, grid: matrix.grid, range: range, excluded: options.excludedRanges,
            pretreatment: options.rowPretreatment, scaling: options.scaling, xUnit: first.xUnit, yUnit: first.yUnit)

        var cumulative = 0.0
        components = (0..<fit.maximumComponents).map { a in
            let ratio = fit.explainedRatio(a)
            cumulative += ratio
            return PCAComponentSummary(
                component: a + 1, singularValue: fit.singularValues[a], eigenvalue: fit.eigenvalue(a),
                explainedVarianceRatio: ratio, cumulativeExplainedVarianceRatio: cumulative, retained: a < k)
        }
        let columns = groupColumns ?? Array(Set(samples.flatMap(\.groups.keys))).sorted()
        self.samples = (0..<n).map { i in
            let analysis = model.analyze(matrix.rows[i])
            return PCASampleScore(
                name: samples[i].name, groups: columns.map { samples[i].groups[$0] }, scores: analysis.scores,
                hotellingT2: analysis.hotellingT2, residualQ: analysis.residualQ, interpolated: matrix.interpolated[i])
        }
        var limited = model
        limited.residualLimit = k < fit.maximumComponents
            ? PCAFit.residualLimit(self.samples.map(\.residualQ), total: fit.totalSquares) : nil
        self.formatVersion = Self.currentFormatVersion
        self.options = options
        self.model = limited
        self.groupColumns = columns
        self.notes = Self.interpretationNotes
    }
}
