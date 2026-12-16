import Foundation

// Fit stability (automation research opportunity 7, gate A7): is a fit's answer
// determined by the data, or would an equally good fit say something else?
//
// The same fit PeakFitter runs is repeated from deterministic, bounded
// alternative starts, and once for each alternative range, baseline or component
// set the caller declares. Runs that converge to a residual sum of squares within
// a small fraction of the best one count as equally good; where they disagree on
// a component, that component is reported unstable. The total envelope (the sum
// of all components) is reported separately, because it is usually determined
// even when its split into components is not.
//
// This is an explicit job, not something to run on every slider movement: it
// performs `starts` full fits. It checks the caller's cancellation closure before
// each run.
//
// What it does not do yet: profile-likelihood intervals, bootstrap or
// block-residual resampling, and uncertainty budgets that separate noise,
// calibration, preparation and model choice. Nothing here is a confidence
// interval.

public enum FitStability {
    /// Most starts one job accepts.
    public static let maximumStarts = 1000

    /// Repeats the fit of `components` to `spectrum` over `range` from
    /// `options.starts` starts and fits each declared alternative once.
    ///
    /// Start 1 is the caller's own seeds; the others move each fitted parameter
    /// (not locked, not tied) as ``FitStabilityOptions/perturbation`` describes.
    /// `isCancelled` is called before each run; when it returns true the job stops
    /// and throws ``FitStabilityError/cancelled(completedRuns:)``.
    public static func assess(
        _ spectrum: Spectrum,
        range: ClosedRange<Double>,
        components: [FitComponent],
        options: FitStabilityOptions = FitStabilityOptions(),
        isCancelled: () -> Bool = { false }
    ) throws(FitStabilityError) -> FitStabilityReport {
        guard (1...maximumStarts).contains(options.starts),
              [options.perturbation, options.ssrTolerance, options.parameterTolerance].allSatisfy({ $0.isFinite && $0 >= 0 })
        else { throw .invalidOptions }

        let numbers = Dictionary(components.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { first, _ in first })
        var generator = FitStartGenerator(seed: options.seed)
        var runs: [FitStabilityRun] = []
        var reports: [Int: PeakFitReport] = [:]

        for start in 1...options.starts {
            if isCancelled() || Task.isCancelled { throw .cancelled(completedRuns: runs.count) }
            let seeds = start == 1 ? components : perturbed(components, range: range, fraction: options.perturbation, generator: &generator)
            do throws(PeakFitError) {
                let report = try fit(spectrum, range: range, components: seeds, options: options.fit)
                reports[start] = report
                runs.append(run(start: start, seeds: seeds, report: report, numbers: numbers, primaryRange: range,
                                 minimumWidth: PeakFitter.tiedMinimumWidth(spectrum, range: range)))
            } catch .solver(.cancelled) {
                throw .cancelled(completedRuns: runs.count)
            } catch {
                // The caller's own start must be a valid fit; a perturbed one may
                // still fail (an infeasible tie after moving its source, say).
                if start == 1 { throw .fit(error) }
                runs.append(failedRun(start: start, seeds: seeds, failure: String(describing: error)))
            }
        }

        var alternatives: [FitStabilityAlternativeResult] = []
        for alternative in options.alternatives {
            if isCancelled() || Task.isCancelled { throw .cancelled(completedRuns: runs.count + alternatives.count) }
            var fitOptions = options.fit
            fitOptions.baseline = alternative.baseline ?? options.fit.baseline
            let altRange = alternative.range ?? range
            let seeds = alternative.components ?? components
            var result = FitStabilityAlternativeResult(
                label: alternative.label, range: altRange, baseline: fitOptions.baseline, componentCount: seeds.count,
                converged: false, boundHits: [], matchedAreas: [:]
            )
            do throws(PeakFitError) {
                let report = try fit(spectrum, range: altRange, components: seeds, options: fitOptions)
                let altNumbers = Dictionary(seeds.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { first, _ in first })
                result.termination = report.termination
                result.converged = report.termination.isConverged
                result.ssr = sumOfSquares(report.result.residual)
                result.rSquared = report.result.rSquared
                result.boundHits = boundHits(report, numbers: altNumbers,
                                             minimumWidth: PeakFitter.tiedMinimumWidth(spectrum, range: altRange))
                for component in report.result.components {
                    if let number = numbers[component.id], let area = component.area {
                        result.matchedAreas[String(number)] = area
                    }
                }
                result.envelopeArea = envelopeArea(report.result.components, over: range)
            } catch .solver(.cancelled) {
                throw .cancelled(completedRuns: runs.count + alternatives.count)
            } catch {
                result.failure = String(describing: error)
            }
            alternatives.append(result)
        }

        let points = zip(spectrum.xValues, spectrum.yValues).filter { range.contains($0.0) }.count
        return summarize(
            runs: runs, reports: reports, components: components, range: range, pointCount: points,
            options: options, alternatives: alternatives
        )
    }

    private static func fit(
        _ spectrum: Spectrum, range: ClosedRange<Double>, components: [FitComponent], options: PeakFitOptions
    ) throws(PeakFitError) -> PeakFitReport {
        try PeakFitter.fit(spectrum, range: range, components: components, entryID: UUID(), historyRevision: 0, options: options)
    }

    /// The caller's components with every fitted parameter moved to a new start.
    /// Draws one number per fitted parameter in a fixed order, so the sequence of
    /// starts depends only on the seed and the component layout.
    static func perturbed(
        _ components: [FitComponent], range: ClosedRange<Double>, fraction: Double, generator: inout FitStartGenerator
    ) -> [FitComponent] {
        var result = components
        let defaultWidth = (range.upperBound - range.lowerBound) / 10
        for index in result.indices {
            let component = components[index]
            let width = abs(component.values[.fwhm] ?? defaultWidth)
            for parameter in component.model.parameters
            where !component.locked.contains(parameter) && component.ties[parameter] == nil {
                let draw = generator.symmetric()
                guard let value = component.values[parameter] ?? (parameter == .mixing ? 0.5 : nil) else { continue }
                let bound = samplingBound(of: parameter, in: index, components)
                var moved: Double
                if let bound, isFinite(bound) {
                    moved = bound.lowerBound + (draw + 1) / 2 * (bound.upperBound - bound.lowerBound)
                } else {
                    switch parameter {
                    case .center:
                        moved = min(max(value + draw * fraction * width, range.lowerBound), range.upperBound)
                    case .height, .fwhm:
                        moved = value * (1 + draw * fraction)
                    case .mixing:
                        moved = (draw + 1) / 2
                    }
                    if let bound { moved = min(max(moved, bound.lowerBound), bound.upperBound) }
                }
                result[index].values[parameter] = moved
            }
        }
        return result
    }

    /// The values a fitted parameter may take: its own bound, narrowed (as
    /// PeakFitter narrows the source's slot) to the source values that keep every
    /// parameter tied to it inside its domain and bound (a tie with zero scale is a
    /// constant and does not limit it). Nil when nothing limits
    /// it, or when the limits do not overlap (PeakFitter refuses that fit).
    static func samplingBound(
        of parameter: FitParameter, in index: Int, _ components: [FitComponent]
    ) -> ClosedRange<Double>? {
        let source = components[index]
        // A Lorentz fraction lives in 0...1 whatever its bound says (PeakFitter
        // clamps it there), so a wider bound must not spread starts outside it.
        var own = source.bounds[parameter]
        if parameter == .mixing, let wide = own {
            let low = max(wide.lowerBound, 0), high = min(wide.upperBound, 1)
            own = low <= high ? low...high : nil
        }
        var bound = own
        for component in components
        where follows(component, parameter, source: source.id) {
            guard let tie = component.ties[parameter],
                  let domain = PeakFitter.tiedDomain(of: parameter, in: component, minimumWidth: 0),
                  let allowed = tie.sourceValues(keepingTiedValueIn: domain)
            else { return own }
            let low = max(bound?.lowerBound ?? -.infinity, allowed.lowerBound)
            let high = min(bound?.upperBound ?? .infinity, allowed.upperBound)
            guard low <= high else { return own }
            bound = low...high
        }
        return bound
    }

    /// True when `component`'s `parameter` is tied to `source` and moves with it: a
    /// tie with zero scale holds the value at its offset whatever the source does.
    private static func follows(_ component: FitComponent, _ parameter: FitParameter, source: UUID) -> Bool {
        guard let tie = component.ties[parameter], component.model.parameters.contains(parameter) else { return false }
        return tie.sourceID == source && tie.scale != 0
    }

    /// Whether `component`'s fitted `parameter` lies on an edge of the tied domain
    /// the fit used (`minimumWidth` is PeakFitter's floor for a tied width), with
    /// PeakFitter's own tolerance.
    static func atEdge(_ component: FitComponent, _ parameter: FitParameter, minimumWidth: Double) -> Bool {
        guard let value = component.values[parameter],
              let domain = PeakFitter.tiedDomain(of: parameter, in: component, minimumWidth: minimumWidth) else { return false }
        let tolerance = 1e-9 * max(abs(value), 1)
        return (domain.lowerBound.isFinite && value - domain.lowerBound <= tolerance)
            || (domain.upperBound.isFinite && domain.upperBound - value <= tolerance)
    }

    /// Both edges are real numbers (the CLI stores an open edge as ±greatestFiniteMagnitude).
    private static func isFinite(_ bound: ClosedRange<Double>) -> Bool {
        abs(bound.lowerBound) < 1e300 && abs(bound.upperBound) < 1e300
    }

    private static func run(
        start: Int, seeds: [FitComponent], report: PeakFitReport, numbers: [UUID: Int], primaryRange: ClosedRange<Double>,
        minimumWidth: Double
    ) -> FitStabilityRun {
        FitStabilityRun(
            start: start,
            startValues: seeds.map(\.values),
            termination: report.termination,
            converged: report.termination.isConverged,
            iterations: report.iterations,
            ssr: sumOfSquares(report.result.residual),
            rSquared: report.result.rSquared,
            boundHits: boundHits(report, numbers: numbers, minimumWidth: minimumWidth),
            parametersNotDetermined: report.warnings.contains(.parametersNotDetermined),
            failure: nil,
            solution: nil,
            nearBest: false,
            components: report.result.components.map { runComponent($0) },
            envelopeArea: envelopeArea(report.result.components, over: primaryRange)
        )
    }

    private static func failedRun(start: Int, seeds: [FitComponent], failure: String) -> FitStabilityRun {
        FitStabilityRun(
            start: start, startValues: seeds.map(\.values), termination: nil, converged: false, iterations: 0,
            ssr: nil, rSquared: nil, boundHits: [], parametersNotDetermined: false, failure: failure,
            solution: nil, nearBest: false, components: [], envelopeArea: nil
        )
    }

    static func runComponent(_ component: FitComponent) -> FitStabilityRunComponent {
        let values = component.values.filter { component.model.parameters.contains($0.key) }
        return FitStabilityRunComponent(values: values, area: component.area)
    }

    /// The parameters that ended on a bound. PeakFitter warns only for the fitted
    /// source of a tie (a tied parameter's own bound narrows its source), so a
    /// parameter tied to a source on a bound counts as on a bound too when its own
    /// fitted value sits at an edge of its own domain. A tied value away from its
    /// edges (the source hit its own cap, or another dependent's) is not a hit.
    private static func boundHits(
        _ report: PeakFitReport, numbers: [UUID: Int], minimumWidth: Double
    ) -> [FitStabilityBoundHit] {
        var hits: [FitStabilityBoundHit] = []
        for case let .parameterAtBound(id, parameter) in report.warnings {
            if let number = numbers[id] { hits.append(FitStabilityBoundHit(component: number, parameter: parameter)) }
            for component in report.result.components
            where follows(component, parameter, source: id) && atEdge(component, parameter, minimumWidth: minimumWidth) {
                guard let number = numbers[component.id] else { continue }
                let hit = FitStabilityBoundHit(component: number, parameter: parameter)
                if !hits.contains(hit) { hits.append(hit) }
            }
        }
        return hits
    }

    /// Area under the sum of `components` (no baseline) over `range`, by the
    /// trapezoid rule on 2000 equal steps. Unlike each component's full-band area,
    /// this counts only what lies inside the range.
    static func envelopeArea(_ components: [FitComponent], over range: ClosedRange<Double>) -> Double? {
        let steps = 2000
        let width = range.upperBound - range.lowerBound
        guard width > 0 else { return nil }
        let h = width / Double(steps)
        var sum = 0.0
        for i in 0...steps {
            let x = range.lowerBound + Double(i) * h
            let y = components.reduce(0) { $0 + ($1.value(at: x) ?? 0) }
            sum += (i == 0 || i == steps) ? y / 2 : y
        }
        return sum * h
    }
}
