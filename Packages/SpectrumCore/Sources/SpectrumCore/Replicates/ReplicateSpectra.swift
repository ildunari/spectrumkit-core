import Foundation

// Replicate statistics (D20, roadmap "Replicate statistics"): the mean spectrum of a
// replicate group with how much the replicates spread around it, point by point.
// The mean is the Average tool's own result; this adds the spread.

/// What the shaded band around a mean spectrum shows.
public enum ReplicateBand: Sendable, Hashable, Codable {
    /// Mean ± one sample standard deviation: how far a single replicate tends to
    /// sit from the mean. Does not shrink with more replicates.
    case standardDeviation
    /// The confidence interval of the mean at `level` (0.95 for 95 %), from
    /// Student's t: where the true mean likely lies. Narrows with more replicates.
    case confidence(level: Double)

    public static let confidence95 = ReplicateBand.confidence(level: 0.95)

    /// "± SD" or "95% CI", for legends and column headers.
    public var label: String {
        switch self {
        case .standardDeviation: "± SD"
        case let .confidence(level): String(format: "%g%% CI", level * 100)
        }
    }

    /// The label in ASCII, for exported column titles ("+/- SD").
    public var asciiLabel: String {
        self == .standardDeviation ? "SD band" : label
    }
}

/// The mean of a group of replicate spectra and their spread at every point.
public struct ReplicateSpectrumStatistics: Sendable, Hashable {
    /// The point-by-point mean, on the first spectrum's grid over the x range all
    /// replicates cover. Identical to ``Spectrum/average(of:)`` of the same spectra.
    public var mean: Spectrum
    /// How many spectra went into each point.
    public var count: Int
    /// Sample standard deviation at each x of ``mean``.
    public var standardDeviation: [Double]
    /// Half-width of the confidence interval of the mean at each x, at ``confidenceLevel``.
    public var confidenceHalfWidth: [Double]
    public var confidenceLevel: Double

    /// Statistics of `spectra`, which must share x and y units. Spectra on other x
    /// grids are interpolated onto the first one's, as Average does.
    /// - Throws: ``ProcessingError/invalidParameter(_:)`` for fewer than two spectra
    ///   (one spectrum has no spread), and Average's errors.
    public init(_ spectra: [Spectrum], confidenceLevel: Double = 0.95) throws(ProcessingError) {
        guard spectra.count >= 2 else {
            throw .invalidParameter("replicate statistics need at least two spectra")
        }
        guard StudentT.isValidConfidenceLevel(confidenceLevel) else {
            throw .invalidParameter("confidence level must be between 0 and 1")
        }
        let n = Double(spectra.count)
        let t = StudentT.critical(level: confidenceLevel, degreesOfFreedom: n - 1)
        var mean = [Double]()
        var sd = [Double]()
        // Two passes over each point's row (the mean, then squared deviations from
        // it), in spectrum order, so the mean is exactly Average's.
        let x = try Spectrum.forEachAlignedPoint(spectra) { row in
            var sum = row[0]
            for value in row.dropFirst() { sum += value }
            let m = sum / n
            mean.append(m)
            sd.append((row.reduce(0) { $0 + ($1 - m) * ($1 - m) } / (n - 1)).squareRoot())
        }
        self.mean = try spectra[0].derived(xValues: x, yValues: mean)
        self.count = spectra.count
        self.standardDeviation = sd
        self.confidenceHalfWidth = sd.map { t * $0 / n.squareRoot() }
        self.confidenceLevel = confidenceLevel
    }

    /// Statistics already computed: the mean, how many replicates, and the SD at each
    /// x of `mean`, as a saved file carries them. The confidence half-width follows.
    /// - Throws: ``ProcessingError/invalidParameter(_:)`` when the SD does not have one
    ///   value per point of `mean`, or for fewer than two replicates.
    public init(mean: Spectrum, count: Int, standardDeviation: [Double], confidenceLevel: Double = 0.95) throws(ProcessingError) {
        guard count >= 2 else { throw .invalidParameter("replicate statistics need at least two spectra") }
        guard standardDeviation.count == mean.pointCount else {
            throw .invalidParameter("the standard deviation needs one value per point of the mean")
        }
        guard standardDeviation.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw .invalidParameter("standard deviations must be finite and not negative")
        }
        // Also below 1 once halved and shifted, as the t quantile takes 0.5 + level / 2.
        guard StudentT.isValidConfidenceLevel(confidenceLevel) else {
            throw .invalidParameter("confidence level must be between 0 and 1")
        }
        let n = Double(count)
        let t = StudentT.critical(level: confidenceLevel, degreesOfFreedom: n - 1)
        self.mean = mean
        self.count = count
        self.standardDeviation = standardDeviation
        self.confidenceHalfWidth = standardDeviation.map { t * $0 / n.squareRoot() }
        self.confidenceLevel = confidenceLevel
        // A huge saved SD can overflow the half-width, the band's edges, or the band's
        // full height, which plots subtract to fit and offset traces.
        let edges = [bounds(.standardDeviation), bounds(.confidence(level: confidenceLevel))]
        guard edges.allSatisfy({ edge in
            guard let low = edge.lower.min(), let high = edge.upper.max() else { return true }
            return edge.lower.allSatisfy(\.isFinite) && edge.upper.allSatisfy(\.isFinite) && (high - low).isFinite
        }) else {
            throw .invalidParameter("the replicate band is too wide to draw")
        }
    }

    /// The half-width of `band` at each x of ``mean``. A confidence band at a level
    /// other than ``confidenceLevel`` is computed from the stored SD.
    public func halfWidth(_ band: ReplicateBand) -> [Double] {
        switch band {
        case .standardDeviation:
            return standardDeviation
        case let .confidence(level):
            if level == confidenceLevel { return confidenceHalfWidth }
            guard StudentT.isValidConfidenceLevel(level) else {
                return [Double](repeating: .nan, count: standardDeviation.count)
            }
            let n = Double(count)
            let t = StudentT.critical(level: level, degreesOfFreedom: n - 1)
            return standardDeviation.map { t * $0 / n.squareRoot() }
        }
    }

    /// Lower and upper edges of `band` at each x of ``mean``.
    public func bounds(_ band: ReplicateBand) -> (lower: [Double], upper: [Double]) {
        let half = halfWidth(band)
        let y = mean.yValues
        return (zip(y, half).map { $0 - $1 }, zip(y, half).map { $0 + $1 })
    }

    /// The largest standard deviation and where it is: the region the replicates
    /// agree on least.
    public var largestSpread: (x: Double, standardDeviation: Double)? {
        guard let index = standardDeviation.indices.max(by: { standardDeviation[$0] < standardDeviation[$1] }) else { return nil }
        return (mean.xValues[index], standardDeviation[index])
    }
}

// MARK: - The band of an averaged spectrum on the plot

extension ReplicateSpectrumStatistics {
    /// The step that makes a spectrum the mean of replicates: its last enabled step,
    /// when that step averages it with other spectra. Nil when a later step changes
    /// the spectrum (a baseline after the average), since the band would no longer
    /// surround what is drawn. The replicates are the spectrum as it was before that
    /// step and the step's operands, in that order, as Average combines them.
    public static func averageStep(in history: [ProcessingStep]) -> (index: Int, parameters: ArithmeticParameters)? {
        guard let index = history.lastIndex(where: \.isEnabled),
              case let .arithmetic(parameters) = history[index].parameters,
              parameters.operation == .average, !parameters.operandEntryIDs.isEmpty else { return nil }
        return (index, parameters)
    }

    /// The band's edges as a plot trace draws them: x converted to the plot's `axis`
    /// like the trace (`PlotXDisplay`), y converted to the trace's display unit
    /// (`PlotYDisplay`). Nil when the band does not convert exactly as the trace does,
    /// so a band is never drawn in a unit its trace is not in. A conversion that runs
    /// downhill (absorbance to %T) swaps the edges back into lower and upper.
    public func displayedBand(_ band: ReplicateBand, axis: XUnit, yUnit: YUnit) -> PlotFigureBuilder.TraceBand? {
        let edges = bounds(band)
        guard edges.lower.allSatisfy(\.isFinite), edges.upper.allSatisfy(\.isFinite) else { return nil }
        let x = mean.xValues
        guard let lower = PlotXDisplay.resolve(x: x, y: edges.lower, from: mean.xUnit, to: axis),
              let upper = PlotXDisplay.resolve(x: x, y: edges.upper, from: mean.xUnit, to: axis) else { return nil }
        // A = 2 − log₁₀(%T) is undefined at or below 0 %T; letting YAxisConversion floor
        // non-positive band edges to A = 6 would spike the shaded band and distort auto-fit.
        if mean.yUnit == .transmittancePercent, yUnit == .absorbance {
            guard lower.y.allSatisfy({ $0 > 0 }), upper.y.allSatisfy({ $0 > 0 }) else { return nil }
        }
        let low = PlotYDisplay.resolve(lower.y, from: mean.yUnit, requested: yUnit)
        let high = PlotYDisplay.resolve(upper.y, from: mean.yUnit, requested: yUnit)
        guard low.issue == nil, high.issue == nil, low.unit == yUnit, high.unit == yUnit,
              low.values.count == high.values.count,
              low.values.allSatisfy(\.isFinite), high.values.allSatisfy(\.isFinite) else { return nil }
        return PlotFigureBuilder.TraceBand(
            lower: zip(low.values, high.values).map { Swift.min($0, $1) },
            upper: zip(low.values, high.values).map { Swift.max($0, $1) }
        )
    }
}
