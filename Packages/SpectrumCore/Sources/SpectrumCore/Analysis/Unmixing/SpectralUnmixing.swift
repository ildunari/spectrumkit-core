import Foundation

/// Known-component unmixing: explain a spectrum as a non-negative sum of reference
/// spectra the user supplies, `min ‖y − S·a‖²` subject to `a ≥ 0`, with an optional
/// baseline (docs/research/automation-opportunities.md, §8–9; first slice).
///
/// The fit runs on the sample's own x values inside the region, where every
/// reference has data; references are interpolated there (``Spectrum/resampled(onto:method:)``)
/// after converting their x unit to the sample's and their y values to the fit scale.
/// Mixtures add in absorbance, so a %T sample and %T references are fitted in
/// absorbance; the sample is only cut to the region, never interpolated. Nothing aligns the
/// references: shift them first (`process align`) if band positions differ.
///
/// This does not discover unknown components or resolve pure spectra from a series
/// (MCR-ALS); both are deferred. ATR contact, scattering, interactions between
/// components and changing path length all break the linear model this assumes.
public enum SpectralUnmixing {
    public static let coefficientMeaning =
        "Coefficients scale the supplied reference spectra on the fitted y scale; they are not concentrations or fractions unless the references are response-calibrated and linearity is validated."

    public static func unmix(
        _ sample: Spectrum, components: [Spectrum], options: UnmixingOptions = .init()
    ) throws(UnmixingError) -> UnmixingResult {
        guard !components.isEmpty else { throw .noComponents }
        guard components.count <= UnmixingOptions.maximumComponents else { throw .tooManyComponents(components.count) }
        if let problem = options.problem() { throw .invalidOption(problem) }
        var warnings: [UnmixingWarning] = []

        // y scale.
        let fitYUnit: YUnit = sample.yUnit == .transmittancePercent ? .absorbance : sample.yUnit
        if sample.yUnit == .transmittancePercent {
            warnings.append(.init(kind: .convertedToAbsorbance, severity: .notice,
                                  message: "The sample is in %T; the fit ran in absorbance, where mixtures add."))
        }
        if fitYUnit == .reflectancePercent || fitYUnit == .kubelkaMunk || fitYUnit == .arbitrary {
            warnings.append(.init(kind: .additivityUnverified, severity: .notice,
                                  message: "The fit assumes \(fitYUnit.label) values add linearly between components; that is not established for this scale."))
        }

        // x: references in the sample's unit, and the range every spectrum covers.
        var references: [Spectrum] = []
        for component in components {
            guard let converted = component.convertingX(to: sample.xUnit) else {
                throw .incompatibleUnits("reference \"\(component.name)\" in \(component.xUnit.symbol) has no conversion to \(sample.xUnit.symbol)")
            }
            guard YAxisConversion.canConvert(from: component.yUnit, to: fitYUnit) else {
                throw .incompatibleUnits("reference \"\(component.name)\" is in \(component.yUnit.label), the fit in \(fitYUnit.label)")
            }
            // y goes onto the fit scale before any interpolation: −log₁₀ does not
            // commute with interpolation, so a %T reference read between its points
            // and then converted would not match the absorbance there.
            references.append(try Self.onFitScale(converted, fitYUnit))
        }
        let requested = options.region ?? sample.xRange
        let sampleLow = max(requested.lowerBound, sample.xRange.lowerBound)
        let sampleHigh = min(requested.upperBound, sample.xRange.upperBound)
        var low = sampleLow, high = sampleHigh
        for reference in references {
            low = max(low, reference.xRange.lowerBound)
            high = min(high, reference.xRange.upperBound)
        }
        guard low <= high else { throw .noOverlap }
        let trimmed: Spectrum
        do { trimmed = try sample.cut(to: low...high) } catch { throw .noOverlap }
        let grid = trimmed.xValues
        let columnCount = references.count + options.baselineColumnCount
        guard grid.count > columnCount + 1 else { throw .tooFewPoints(needed: columnCount + 1, available: grid.count) }
        let fitted = grid.min()!...grid.max()!
        if low > requested.lowerBound || high < requested.upperBound, options.region != nil || low > sampleLow || high < sampleHigh {
            warnings.append(.init(kind: .regionNarrowed, severity: .notice, message:
                "Fitted \(Self.format(fitted.lowerBound))–\(Self.format(fitted.upperBound)) \(sample.xUnit.symbol), where the sample and every reference have data."))
        }

        // Columns on the grid.
        // Only the fitted points of the sample need an absorbance; %T at or below
        // zero elsewhere does not stop the fit.
        let y = try Self.onFitScale(trimmed, fitYUnit).yValues
        var columns: [[Double]] = []
        var divisors: [Double] = []
        for (reference, original) in zip(references, components) {
            let read: Spectrum
            do { read = try reference.resampled(onto: grid, method: options.interpolation) } catch { throw .processing(error) }
            guard read.pointCount == grid.count else { throw .processing(.gridMismatch) }
            var values = read.yValues
            let largest = values.map(abs).max() ?? 0
            guard largest > 0 else { throw .flatComponent(original.name) }
            let divisor = options.normalizesComponents ? largest : 1
            if divisor != 1 { values = values.map { $0 / divisor } }
            columns.append(values)
            divisors.append(divisor)
        }
        let centre = (fitted.lowerBound + fitted.upperBound) / 2
        let half = max((fitted.upperBound - fitted.lowerBound) / 2, .leastNormalMagnitude)
        if options.baseline != .none { columns.append([Double](repeating: 1, count: grid.count)) }
        if options.baseline == .linear { columns.append(grid.map { ($0 - centre) / half }) }
        let free = Set(references.count..<columns.count)

        let solution = NonNegativeLeastSquares.solve(columns: columns, target: y, free: free)
        let model = Self.evaluate(columns, solution.x)
        let residual = zip(y, model).map { $0 - $1 }
        let ssResidual = residual.reduce(0) { $0 + $1 * $1 }
        let mean = y.reduce(0, +) / Double(y.count)
        let ssTotal = y.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }

        let names = components.map(\.name)
        let signal = (0..<references.count).map { solution.x[$0] * columns[$0].reduce(0) { $0 + abs($1) } }
        let totalSignal = signal.reduce(0, +)
        let dependent = Set(solution.dependentColumns)
        let parts = (0..<references.count).map { j in
            UnmixingComponent(
                name: names[j], coefficient: solution.x[j],
                shareOfFittedSignal: totalSignal > 0 ? signal[j] / totalSignal : nil,
                status: solution.x[j] > 0 ? .contributes : (dependent.contains(j) ? .notSeparable : .notDetectedAtThisFit),
                scaleDivisor: divisors[j])
        }
        let baseline: UnmixingBaseline? = switch options.baseline {
        case .none: nil
        case .offset: UnmixingBaseline(offset: solution.x[references.count], slopePerHalfRange: nil)
        case .linear: UnmixingBaseline(offset: solution.x[references.count], slopePerHalfRange: solution.x[references.count + 1])
        }

        let structure = UnmixingDiagnostics.residualStructure(
            residual, x: grid, limit: options.maximumResidualAutocorrelation, signalScale: y.map(abs).max() ?? 0)
        let collinearity = UnmixingDiagnostics.collinearity(
            columns, names: names, componentCount: references.count, options: options)
        let spread = UnmixingDiagnostics.spread(
            columns: columns, fitted: model, residual: residual, free: free, names: names, options: options)

        warnings += Self.findingWarnings(parts, structure: structure, collinearity: collinearity, solution: solution)
        return UnmixingResult(
            formatVersion: UnmixingResult.currentFormatVersion, sampleName: sample.name, options: options,
            xUnit: sample.xUnit, fitYUnit: fitYUnit, fittedRange: fitted, pointCount: grid.count, calibration: .uncalibrated,
            weighting: .uniform, coefficientMeaning: coefficientMeaning, components: parts, baseline: baseline,
            x: grid, observed: y, fitted: model, residual: residual,
            residualRMS: (ssResidual / Double(y.count)).squareRoot(),
            fractionOfVarianceExplained: ssTotal > 0 ? 1 - ssResidual / ssTotal : nil,
            residualStructure: structure, collinearity: collinearity, spread: spread,
            solverConverged: solution.converged, solverIterations: solution.iterations, warnings: warnings)
    }

    /// The spectrum on the fit's y scale. %T at or below zero refuses, naming the
    /// spectrum, instead of being clipped to a floor that would distort the fit.
    private static func onFitScale(_ spectrum: Spectrum, _ unit: YUnit) throws(UnmixingError) -> Spectrum {
        guard spectrum.yUnit != unit else { return spectrum }
        do {
            return try spectrum.converted(to: unit)
        } catch {
            if case let .nonPositiveTransmittance(x) = error { throw .nonPositiveTransmittance(spectrum: spectrum.name, x: x) }
            throw .processing(error)
        }
    }

    static func evaluate(_ columns: [[Double]], _ x: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: columns.first?.count ?? 0)
        for (j, column) in columns.enumerated() where x[j] != 0 {
            for i in out.indices { out[i] += x[j] * column[i] }
        }
        return out
    }

    private static func findingWarnings(
        _ parts: [UnmixingComponent], structure: UnmixingResidualStructure,
        collinearity: UnmixingCollinearity, solution: NonNegativeLeastSquares.Solution
    ) -> [UnmixingWarning] {
        var warnings: [UnmixingWarning] = []
        if collinearity.tooSimilarToSeparate {
            let detail = if collinearity.isSingular {
                "the design matrix is singular"
            } else {
                [collinearity.conditionNumber.map { "condition number \(format($0))" },
                 collinearity.largestAbsoluteCorrelation.map { "largest |r| \(format($0))" }]
                    .compactMap { $0 }.joined(separator: ", ")
            }
            warnings.append(.init(kind: .collinearComponents, severity: .warning, message:
                "References are too similar to separate reliably (\(detail)); their coefficients can trade off against each other."))
        }
        if structure.isStructured, let reason = structure.structuredReason {
            warnings.append(.init(kind: .structuredResidual, severity: .warning, message:
                "The residual is structured (\(reason)); a baseline offset would take it up."))
        } else if structure.isStructured, let r = structure.lag1Autocorrelation {
            let at = structure.largestResidualX.map { ", largest near \(format($0))" } ?? ""
            warnings.append(.init(kind: .structuredResidual, severity: .warning, message:
                "The residual is structured (lag-1 autocorrelation \(format(r))\(at)): something the references do not explain, such as a missing component, a shift or a baseline."))
        }
        let absent = parts.filter { $0.status == .notDetectedAtThisFit }.map(\.name)
        if !absent.isEmpty {
            warnings.append(.init(kind: .componentsNotDetected, severity: .notice, message:
                "Not detected at this fit (coefficient on the zero bound, not shown absent): \(absent.joined(separator: ", "))."))
        }
        let inseparable = parts.filter { $0.status == .notSeparable }.map(\.name)
        if !inseparable.isEmpty {
            warnings.append(.init(kind: .componentsNotSeparable, severity: .warning, message:
                "Linear combinations of other references, left at zero: \(inseparable.joined(separator: ", "))."))
        }
        if !solution.converged {
            warnings.append(.init(kind: .solverNotConverged, severity: .warning, message:
                "The solver stopped at its iteration limit after \(solution.iterations) solves; the coefficients may not be optimal."))
        }
        return warnings
    }

    static func format(_ value: Double) -> String {
        String(format: "%.4g", value)
    }
}
