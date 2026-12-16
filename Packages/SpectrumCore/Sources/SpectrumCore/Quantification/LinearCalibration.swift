import Foundation

/// One calibration standard: a sample of known concentration and the response
/// measured on its spectrum (a band area, height or ratio).
public struct CalibrationStandard: Sendable, Hashable, Codable {
    public var name: String
    public var concentration: Double
    public var response: Double

    public init(name: String = "", concentration: Double, response: Double) {
        self.name = name
        self.concentration = concentration
        self.response = response
    }
}

/// A straight-line calibration, response = intercept + slope × concentration, fitted
/// by ordinary least squares, with the statistics a method report needs.
///
/// Conventions (matched to `statsmodels` OLS and `numpy.polyfit` in the tests):
/// - The residual standard deviation s is √(SSE / df), df = n − 2 with an intercept
///   and n − 1 through the origin.
/// - R² is 1 − SSE/SST about the mean response with an intercept. Through the origin
///   it is the uncentered 1 − SSE/Σy², as statsmodels, Excel's LINEST and R report it;
///   it runs higher, so do not compare the two kinds directly.
/// - Detection and quantitation limits follow ICH Q2(R2) from the calibration line:
///   LOD = 3.3·s/|slope|, LOQ = 10·s/|slope|, in concentration units. They are
///   estimates from the standards' scatter, not measured from blanks.
/// - Concentrations predicted from a response carry the classical inverse-prediction
///   interval (Miller & Miller, Statistics and Chemometrics for Analytical Chemistry,
///   §5.6): s_x0 = (s/|b|)·√(1/m + 1/n + (y0 − ȳ)²/(b²·Sxx)).
public struct LinearCalibration: Sendable, Hashable, Codable {
    public var standards: [CalibrationStandard]
    public var throughOrigin: Bool
    /// Two-sided confidence level for intervals, such as 0.95.
    public var confidenceLevel: Double
    /// The x and y units of the standard spectra when the line was built from
    /// spectra (``init(feature:standards:throughOrigin:confidenceLevel:)``); `nil`
    /// for a line fitted to plain numbers. A method checks unknowns against them.
    public var xUnit: XUnit?
    public var yUnit: YUnit?

    public var slope: Double
    public var intercept: Double
    public var slopeStandardError: Double
    /// nil through the origin, where the intercept is fixed at 0.
    public var interceptStandardError: Double?
    /// Confidence interval for the slope at ``confidenceLevel``.
    public var slopeInterval: ClosedRange<Double>
    /// Confidence interval for the intercept, nil through the origin.
    public var interceptInterval: ClosedRange<Double>?
    public var rSquared: Double
    /// R² penalized for the number of fitted parameters.
    public var adjustedRSquared: Double
    /// s, the scatter of responses about the line (also called s_y/x or the standard error of the estimate).
    public var residualStandardDeviation: Double
    public var degreesOfFreedom: Int
    public var limitOfDetection: Double
    public var limitOfQuantitation: Double
    /// Measured minus fitted response for each standard, in ``standards`` order.
    public var residuals: [Double]
    /// Mean of the standards' responses (ȳ).
    public var meanResponse: Double
    /// Mean of the standards' concentrations (x̄).
    public var meanConcentration: Double
    /// Σ(x − x̄)² with an intercept, Σx² through the origin.
    public var concentrationSumOfSquares: Double
    /// Lowest to highest standard concentration.
    public var concentrationRange: ClosedRange<Double>

    /// Fits the line. Needs at least three standards with an intercept and two
    /// through the origin, so at least one degree of freedom is left for s.
    public init(
        standards: [CalibrationStandard],
        throughOrigin: Bool = false,
        confidenceLevel: Double = 0.95
    ) throws(QuantificationError) {
        let needed = throughOrigin ? 2 : 3
        guard standards.count >= needed else { throw .tooFewStandards(count: standards.count, needed: needed) }
        // 0.5 + level/2 must stay below 1 in floating point, or the t quantile is undefined.
        guard confidenceLevel > 0, confidenceLevel < 1, 0.5 + confidenceLevel / 2 < 1 else {
            throw .nonFiniteValue("The confidence level (between 0 and 1)")
        }
        for standard in standards {
            guard standard.concentration.isFinite else { throw .nonFiniteValue("Concentration of \"\(standard.name)\"") }
            guard standard.response.isFinite else { throw .nonFiniteValue("Response of \"\(standard.name)\"") }
        }
        let x = standards.map(\.concentration)
        let y = standards.map(\.response)
        let n = Double(x.count)
        let xMean = x.reduce(0, +) / n
        let yMean = y.reduce(0, +) / n

        let slope: Double
        let intercept: Double
        let sxx: Double
        if throughOrigin {
            sxx = x.reduce(0) { $0 + $1 * $1 }
            guard sxx > 0 else { throw .noConcentrationSpread }
            slope = zip(x, y).reduce(0) { $0 + $1.0 * $1.1 } / sxx
            intercept = 0
        } else {
            sxx = x.reduce(0) { $0 + ($1 - xMean) * ($1 - xMean) }
            guard sxx > 1e-300, x.contains(where: { $0 != x[0] }) else { throw .noConcentrationSpread }
            let sxy = zip(x, y).reduce(0) { $0 + ($1.0 - xMean) * ($1.1 - yMean) }
            slope = sxy / sxx
            intercept = yMean - slope * xMean
        }
        guard y.contains(where: { $0 != y[0] }) else { throw .noResponseSpread }
        // Sums of huge responses can overflow; NaN would also slip past the zero check.
        guard slope.isFinite, intercept.isFinite else { throw .nonFiniteValue("The fitted slope and intercept") }
        guard slope != 0 else { throw .zeroSlope }

        let residuals = zip(x, y).map { $1 - (intercept + slope * $0) }
        let sse = residuals.reduce(0) { $0 + $1 * $1 }
        let parameters = throughOrigin ? 1 : 2
        let df = x.count - parameters
        let s = (sse / Double(df)).squareRoot()
        let sst = throughOrigin
            ? y.reduce(0) { $0 + $1 * $1 }
            : y.reduce(0) { $0 + ($1 - yMean) * ($1 - yMean) }
        let rSquared = 1 - sse / sst
        // statsmodels: 1 − (n − k_const)/(n − p)·(1 − R²), k_const = 0 through the origin.
        let constant = throughOrigin ? 0.0 : 1.0
        let adjusted = 1 - (n - constant) / Double(df) * (1 - rSquared)

        guard s.isFinite, rSquared.isFinite else { throw .nonFiniteValue("The scatter about the line") }
        let t = QuantStatistics.studentTQuantile(0.5 + confidenceLevel / 2, df: Double(df))
        let slopeSE = s / sxx.squareRoot()
        let interceptSE: Double? = throughOrigin ? nil : s * (1 / n + xMean * xMean / sxx).squareRoot()

        self.standards = standards
        self.throughOrigin = throughOrigin
        self.confidenceLevel = confidenceLevel
        self.slope = slope
        self.intercept = intercept
        self.slopeStandardError = slopeSE
        self.interceptStandardError = interceptSE
        self.slopeInterval = (slope - t * slopeSE)...(slope + t * slopeSE)
        self.interceptInterval = interceptSE.map { (intercept - t * $0)...(intercept + t * $0) }
        self.rSquared = rSquared
        self.adjustedRSquared = adjusted
        self.residualStandardDeviation = s
        self.degreesOfFreedom = df
        self.limitOfDetection = 3.3 * s / abs(slope)
        self.limitOfQuantitation = 10 * s / abs(slope)
        self.residuals = residuals
        self.meanResponse = yMean
        self.meanConcentration = xMean
        self.concentrationSumOfSquares = sxx
        self.concentrationRange = x.min()!...x.max()!
    }

    /// The fitted response at a concentration.
    public func response(at concentration: Double) -> Double {
        intercept + slope * concentration
    }

    /// Turns a measured response into a concentration with its confidence interval.
    ///
    /// - Parameter replicates: how many spectra of the unknown were averaged into
    ///   `response` (m in the formula). More replicates narrow the interval.
    public func predict(response: Double, replicates: Int = 1) -> CalibrationPrediction {
        guard response.isFinite else {
            return CalibrationPrediction(
                response: response,
                concentration: .nan,
                standardError: .nan,
                interval: 0...0,
                belowDetectionLimit: false,
                belowQuantitationLimit: false,
                warnings: [.outsideCalibrationRange]
            )
        }
        let m = Double(max(replicates, 1))
        let n = Double(standards.count)
        let b = slope
        let x0 = (response - intercept) / b
        let s = residualStandardDeviation
        let spread: Double = throughOrigin
            ? 1 / m + response * response / (b * b * concentrationSumOfSquares)
            : 1 / m + 1 / n + (response - meanResponse) * (response - meanResponse) / (b * b * concentrationSumOfSquares)
        let standardError = s / abs(b) * spread.squareRoot()
        let t = QuantStatistics.studentTQuantile(0.5 + confidenceLevel / 2, df: Double(degreesOfFreedom))
        let halfWidth = t * standardError
        let low = x0 - halfWidth
        let high = x0 + halfWidth
        let interval: ClosedRange<Double> = (low.isFinite && high.isFinite && low <= high)
            ? low...high
            : (x0.isFinite ? x0...x0 : 0...0)
        var warnings: [QuantWarning] = []
        if !x0.isFinite || !concentrationRange.containsAllowingRounding(x0) { warnings.append(.outsideCalibrationRange) }
        return CalibrationPrediction(
            response: response,
            concentration: x0,
            standardError: standardError,
            interval: interval,
            belowDetectionLimit: x0.isFinite && x0 < limitOfDetection,
            belowQuantitationLimit: x0.isFinite && x0 < limitOfQuantitation,
            warnings: warnings
        )
    }
}

/// A concentration read off a calibration line.
public struct CalibrationPrediction: Sendable, Hashable, Codable {
    public var response: Double
    public var concentration: Double
    /// s_x0, the standard error of the predicted concentration.
    public var standardError: Double
    /// Confidence interval at the calibration's confidence level.
    public var interval: ClosedRange<Double>
    /// True when the concentration is under the LOD: report "not detected", not the number.
    public var belowDetectionLimit: Bool
    /// True when it is under the LOQ: detected, but too imprecise to report as a number.
    public var belowQuantitationLimit: Bool
    public var warnings: [QuantWarning]
}
