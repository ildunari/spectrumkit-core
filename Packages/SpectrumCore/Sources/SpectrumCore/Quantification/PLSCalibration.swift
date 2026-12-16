import Foundation

/// Calibration and cross-validation error for one number of components.
public struct PLSComponentScore: Sendable, Hashable, Codable {
    public var components: Int
    /// Root-mean-square error of calibration, √(SSE/n) on the standards themselves.
    public var rmsec: Double
    /// Root-mean-square error of cross-validation, on standards left out of the fit.
    public var rmsecv: Double
    /// R² of fitted against known concentrations.
    public var rSquared: Double
    /// Cross-validated R² (Q²), 1 − PRESS/SST. Lower than R²; a big gap means overfitting.
    public var qSquared: Double
}

/// A PLS model built from spectra: which x ranges it reads, the grid it samples
/// them on, how it scored in cross-validation, and the fitted model itself.
///
/// The model reads each spectrum by straight-line interpolation onto ``xGrid``, the
/// first standard's points inside ``ranges``. Spectra must share the standards' x and
/// y units; nothing is converted. Processing such as baseline correction or
/// normalization belongs before this step, and must be the same for standards and
/// unknowns.
public struct PLSCalibration: Sendable, Hashable, Codable {
    public var ranges: [ClosedRange<Double>]
    public var xGrid: [Double]
    public var xUnit: XUnit
    public var yUnit: YUnit
    public var sampleNames: [String]
    /// Independent sample identities, one per row. Nil on legacy row-wise methods.
    public var sampleIDs: [String]?
    /// Held-out row indices for each fold, preserved for audit/reproduction.
    public var validationFolds: [[Int]]?
    public var concentrations: [Double]
    public var crossValidation: CrossValidationScheme
    /// One row per component count tried, from 1 up.
    public var componentScores: [PLSComponentScore]
    /// The count Haaland and Thomas's F-test picks: the fewest components whose
    /// cross-validation error is not significantly worse (F probability < 0.75) than
    /// the minimum (Anal. Chem. 1988, 60, 1193).
    public var suggestedComponents: Int
    public var model: PLSModel
    /// Fitted concentrations of the standards with ``model``.
    public var fittedConcentrations: [Double]
    /// Each standard's concentration predicted while it was left out, with ``model``'s component count.
    public var crossValidatedConcentrations: [Double]

    public var concentrationRange: ClosedRange<Double> { concentrations.min()!...concentrations.max()! }
    /// The scores row for the model's component count.
    public var score: PLSComponentScore { componentScores[model.componentCount - 1] }

    /// Builds the model.
    ///
    /// Cross-validation refits the model once per fold, so a cancelled task stops
    /// between folds (and between components inside each fit) with
    /// ``QuantificationError/cancelled``; the numbers are the same either way.
    ///
    /// - Parameters:
    ///   - components: how many to keep; nil keeps ``suggestedComponents``.
    ///   - maxComponents: the most cross-validation tries (capped by the data).
    public init(
        standards: [PLSStandard],
        ranges: [ClosedRange<Double>],
        scaling: PLSScaling = .meanCenter,
        components: Int? = nil,
        maxComponents: Int = 10,
        crossValidation: CrossValidationScheme? = nil
    ) throws(QuantificationError) {
        guard standards.count >= 4 else { throw .tooFewStandards(count: standards.count, needed: 4) }
        let first = standards[0].spectrum
        for standard in standards {
            guard standard.concentration.isFinite else { throw .nonFiniteValue("Concentration of \"\(standard.name)\"") }
            let s = standard.spectrum
            guard s.xUnit == first.xUnit, s.yUnit == first.yUnit else {
                throw .unitMismatch(
                    expected: "\(first.xUnit.symbol), \(first.yUnit.label)", found: "\(s.xUnit.symbol), \(s.yUnit.label)")
            }
        }
        let ranges = ranges.isEmpty ? [first.xRange] : ranges
        // A range only partly inside a standard would silently shrink the model
        // to the overlap, so every standard must cover every range in full.
        for standard in standards {
            let available = standard.spectrum.xRange
            for range in ranges where range.lowerBound < available.lowerBound || range.upperBound > available.upperBound {
                throw .spectrumDoesNotCoverModel(name: standard.name, needed: range, available: available)
            }
        }
        let grid = Self.grid(from: first, ranges: ranges)
        guard !grid.isEmpty else { throw .noPointsInRanges }
        let x = try standards.map { standard throws(QuantificationError) in
            try Self.sample(standard.spectrum, on: grid, name: standard.name, xUnit: first.xUnit, yUnit: first.yUnit)
        }
        let y = standards.map(\.concentration)
        let sampleIDs = standards.map(\.sampleID)
        let scheme = crossValidation ?? .automatic(sampleCount: Set(sampleIDs).count)
        let groups = try scheme.groups(sampleIDs: sampleIDs)

        // Every training set must keep at least two more standards than components.
        let smallestTraining = standards.count - groups.map(\.count).max()!
        let cap = min(maxComponents, smallestTraining - 1, grid.count)
        guard cap >= 1 else { throw .tooFewStandards(count: standards.count, needed: 4) }
        let full = try PLSFit(x: x, y: y, maxComponents: cap, scaling: scaling)
        var limit = full.availableComponents

        var press = [Double](repeating: 0, count: limit)
        var cvPredictions = [[Double]](repeating: [Double](repeating: 0, count: standards.count), count: limit)
        var cvResiduals = [[Double]](repeating: [Double](repeating: 0, count: standards.count), count: limit)
        for group in groups {
            if Task.isCancelled { throw .cancelled }
            let held = Set(group)
            let trainX = x.indices.filter { !held.contains($0) }.map { x[$0] }
            let trainY = y.indices.filter { !held.contains($0) }.map { y[$0] }
            // A training set with one concentration has nothing to fit; the whole
            // set must then be too small or too uniform for cross-validation.
            guard trainY.contains(where: { $0 != trainY[0] }) else { throw .noConcentrationSpread }
            let fold = try PLSFit(x: trainX, y: trainY, maxComponents: limit, scaling: scaling)
            limit = min(limit, fold.availableComponents)
            for a in 1...limit {
                let b = fold.coefficients(components: a)
                for i in group {
                    cvPredictions[a - 1][i] = fold.predict(x[i], components: a, coefficients: b)
                }
            }
            for i in group {
                for (a, q) in fold.residuals(x[i], upTo: limit).enumerated() { cvResiduals[a][i] = q }
            }
        }
        // A fold can support fewer components than the full set; only components
        // every fold fitted have a complete PRESS.
        press.removeLast(press.count - limit)
        let n = Double(standards.count)
        let yMean = y.reduce(0, +) / n
        let sst = y.reduce(0) { $0 + ($1 - yMean) * ($1 - yMean) }
        var scores: [PLSComponentScore] = []
        for a in 1...limit {
            let b = full.coefficients(components: a)
            let fitted = x.map { full.predict($0, components: a, coefficients: b) }
            let sse = zip(fitted, y).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }
            press[a - 1] = zip(cvPredictions[a - 1], y).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }
            scores.append(PLSComponentScore(
                components: a, rmsec: (sse / n).squareRoot(), rmsecv: (press[a - 1] / n).squareRoot(),
                rSquared: 1 - sse / sst, qSquared: 1 - press[a - 1] / sst))
        }
        let best = press.indices.min { press[$0] < press[$1] }!
        var suggested = best + 1
        for a in 0..<best {
            let ratio = press[best] > 0 ? press[a] / press[best] : .infinity
            if QuantStatistics.fCDF(ratio, d1: n, d2: n) < 0.75 { suggested = a + 1; break }
        }
        let chosen = components ?? suggested
        guard chosen >= 1, chosen <= limit else { throw .tooManyComponents(requested: chosen, maximum: limit) }

        let model = full.model(components: chosen, heldOutResiduals: cvResiduals[chosen - 1])
        self.ranges = ranges
        self.xGrid = grid
        self.xUnit = first.xUnit
        self.yUnit = first.yUnit
        self.sampleNames = standards.map(\.name)
        self.sampleIDs = sampleIDs
        self.validationFolds = groups
        self.concentrations = y
        self.crossValidation = scheme
        self.componentScores = scores
        self.suggestedComponents = suggested
        self.model = model
        self.fittedConcentrations = try x.map { row throws(QuantificationError) in try model.predict(row).value }
        self.crossValidatedConcentrations = cvPredictions[chosen - 1]
    }

    /// Predicts the concentration in one spectrum.
    public func predict(_ spectrum: Spectrum) throws(QuantificationError) -> PLSPrediction {
        let row = try Self.sample(spectrum, on: xGrid, name: spectrum.name, xUnit: xUnit, yUnit: yUnit)
        let result = try model.predict(row)
        var warnings: [QuantWarning] = yUnit == .transmittancePercent ? [.transmittance] : []
        if sampleIDs == nil { warnings.append(.unverifiedSampleGrouping) }
        if !concentrationRange.containsAllowingRounding(result.value) { warnings.append(.outsideCalibrationRange) }
        if result.hotellingT2 > model.hotellingLimit ?? .infinity || result.residualQ > model.residualLimit ?? .infinity {
            warnings.append(.unlikeCalibrationSpectra)
        }
        return PLSPrediction(
            concentration: result.value, hotellingT2: result.hotellingT2, residualQ: result.residualQ, warnings: warnings)
    }

    /// The first spectrum's x values inside any range, ascending and without repeats.
    static func grid(from spectrum: Spectrum, ranges: [ClosedRange<Double>]) -> [Double] {
        let inside = spectrum.xValues.filter { x in ranges.contains { $0.contains(x) } }
        return Array(Set(inside)).sorted()
    }

    static func sample(
        _ spectrum: Spectrum, on grid: [Double], name: String, xUnit: XUnit, yUnit: YUnit
    ) throws(QuantificationError) -> [Double] {
        guard spectrum.xUnit == xUnit, spectrum.yUnit == yUnit else {
            throw .unitMismatch(
                expected: "\(xUnit.symbol), \(yUnit.label)", found: "\(spectrum.xUnit.symbol), \(spectrum.yUnit.label)")
        }
        let samples = SortedSamples(spectrum)
        var row: [Double] = []
        row.reserveCapacity(grid.count)
        for x in grid {
            guard let y = samples.interpolate(at: x) else {
                throw .spectrumDoesNotCoverModel(
                    name: name, needed: grid[0]...grid[grid.count - 1], available: samples.lowerX...samples.upperX)
            }
            row.append(y)
        }
        return row
    }
}

/// A concentration predicted by a PLS model.
public struct PLSPrediction: Sendable, Hashable, Codable {
    public var concentration: Double
    /// Hotelling's T²: how far the spectrum sits from the standards inside the model's plane.
    public var hotellingT2: Double
    /// Q residual: how much of the spectrum the model's components cannot describe.
    public var residualQ: Double
    public var warnings: [QuantWarning]
}
