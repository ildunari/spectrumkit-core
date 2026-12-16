import Foundation

// FitStability's report: equally good runs, distinct solutions, spreads and
// verdicts (FitStability.swift runs the fits).

extension FitStability {
    static func summarize(
        runs input: [FitStabilityRun],
        reports: [Int: PeakFitReport],
        components: [FitComponent],
        range: ClosedRange<Double>,
        pointCount: Int,
        options: FitStabilityOptions,
        alternatives: [FitStabilityAlternativeResult]
    ) -> FitStabilityReport {
        var runs = input
        let tolerance = options.parameterTolerance
        let converged = runs.indices.filter { runs[$0].converged && runs[$0].ssr != nil }
            .sorted { (runs[$0].ssr!, runs[$0].start) < (runs[$1].ssr!, runs[$1].start) }
        let best = converged.first
        let bestSSR = best.map { runs[$0].ssr! }
        let bestReport = best.flatMap { reports[runs[$0].start] }

        // A floor for "the same SSR" when the best SSR is essentially zero
        // (noise-free data): a millionth of a millionth of the data's own Σy².
        let floor = bestReport.map { report in
            1e-12 * zip(report.xValues, report.result.residual).reduce(0) { sum, pair in
                let y = report.totalValue(at: pair.0) + pair.1
                return sum + y * y
            }
        } ?? 0
        func sameSSR(_ a: Double, _ b: Double) -> Bool {
            abs(a - b) <= options.ssrTolerance * min(a, b) + floor
        }

        // Group converged runs into distinct solutions, lowest SSR first.
        var solutions: [FitStabilitySolution] = []
        var representatives: [Int] = []
        for index in converged {
            let run = runs[index]
            if let group = representatives.firstIndex(where: {
                sameSSR(runs[$0].ssr!, run.ssr!) && agrees(runs[$0], run, components: components, tolerance: tolerance)
            }) {
                solutions[group].starts.append(run.start)
                runs[index].solution = group
            } else {
                runs[index].solution = solutions.count
                representatives.append(index)
                solutions.append(FitStabilitySolution(
                    starts: [run.start], ssr: run.ssr!, relativeSSR: relativeSSR(run.ssr!, best: bestSSR!),
                    nearBest: false, components: run.components
                ))
            }
        }
        for index in converged where sameSSR(bestSSR!, runs[index].ssr!) {
            runs[index].nearBest = true
        }
        for group in solutions.indices {
            solutions[group].nearBest = sameSSR(bestSSR!, solutions[group].ssr)
        }
        let nearBest = converged.filter { runs[$0].nearBest }.map { runs[$0] }

        let singular = bestReport?.warnings.contains(.parametersNotDetermined) ?? false
        var summaries: [FitStabilityComponent] = []
        for (index, component) in components.enumerated() {
            summaries.append(componentSummary(
                index: index, component: component, components: components, nearBest: nearBest,
                singular: singular, bestReport: bestReport, tolerance: tolerance
            ))
        }

        var envelope = FitStabilityEnvelope(verdict: .notDetermined, reason: .tooFewConvergedRuns, area: nil)
        if nearBest.count >= 2, let spread = FitStabilitySpread(nearBest.compactMap(\.envelopeArea)), spread.count >= 2 {
            let unstable = spread.width > tolerance * max(abs(spread.mean), .leastNormalMagnitude)
            envelope = FitStabilityEnvelope(verdict: unstable ? .unstable : .stable, reason: nil, area: spread)
        }

        let bestEnvelope = best.flatMap { runs[$0].envelopeArea }
        let alternativeAreas = (bestEnvelope.map { [$0] } ?? []) + alternatives.filter(\.converged).compactMap(\.envelopeArea)

        return FitStabilityReport(
            version: FitStabilityReport.currentVersion,
            range: range,
            baseline: options.fit.baseline,
            pointCount: pointCount,
            starts: options.starts,
            seed: options.seed,
            perturbation: options.perturbation,
            ssrTolerance: options.ssrTolerance,
            parameterTolerance: tolerance,
            runs: runs,
            convergedRuns: converged.count,
            nearBestRuns: nearBest.count,
            bestStart: best.map { runs[$0].start },
            bestSSR: bestSSR,
            solutions: solutions,
            components: summaries,
            envelope: envelope,
            conditioning: bestReport.map(conditioning),
            residualLag1Autocorrelation: bestReport.flatMap { lag1Autocorrelation($0.result.residual) },
            alternatives: alternatives,
            alternativeEnvelopeArea: alternatives.isEmpty ? nil : FitStabilitySpread(alternativeAreas)
        )
    }

    /// `ssr / best`; with a zero best, 1 for a zero SSR and nil for any other.
    static func relativeSSR(_ ssr: Double, best: Double) -> Double? {
        if best > 0 { return ssr / best }
        return ssr == 0 ? 1 : nil
    }

    /// The parameters a run can change for this component. A tie wins over a lock
    /// in PeakFitter, so a tied value varies when it follows a fitted source (nonzero
    /// scale, source parameter not locked); a constant tie does not. An untied one
    /// varies when it is not locked.
    private static func varying(_ component: FitComponent, in components: [FitComponent]) -> [FitParameter] {
        component.model.parameters.filter { parameter in
            guard let tie = component.ties[parameter] else { return !component.locked.contains(parameter) }
            guard tie.scale != 0, let source = components.first(where: { $0.id == tie.sourceID }) else { return false }
            return !source.locked.contains(parameter)
        }
    }

    /// The scale a parameter's difference is measured against.
    private static func scale(_ parameter: FitParameter, _ values: [FitParameter: Double]) -> Double {
        let tiny = Double.leastNormalMagnitude
        switch parameter {
        case .center: return max(abs(values[.fwhm] ?? 0), tiny)
        case .height, .fwhm: return max(abs(values[parameter] ?? 0), tiny)
        case .mixing: return 1
        }
    }

    /// True when every varying parameter of every component agrees within tolerance.
    private static func agrees(
        _ a: FitStabilityRun, _ b: FitStabilityRun, components: [FitComponent], tolerance: Double
    ) -> Bool {
        guard a.components.count == components.count, b.components.count == components.count else { return false }
        for (index, component) in components.enumerated() {
            let left = a.components[index].values
            let right = b.components[index].values
            for parameter in varying(component, in: components) {
                guard let x = left[parameter], let y = right[parameter] else { return false }
                if abs(x - y) > tolerance * scale(parameter, left) { return false }
            }
        }
        return true
    }

    private static func componentSummary(
        index: Int,
        component: FitComponent,
        components: [FitComponent],
        nearBest: [FitStabilityRun],
        singular: Bool,
        bestReport: PeakFitReport?,
        tolerance: Double
    ) -> FitStabilityComponent {
        var summary = FitStabilityComponent(
            number: index + 1, id: component.id, model: component.model, verdict: .notDetermined, reason: nil,
            disagreeing: [], areaDisagrees: false, parameters: [:], area: nil, bestRunStandardErrors: [:]
        )
        let fitted = varying(component, in: components)
        if fitted.isEmpty {
            summary.reason = .nothingFitted
            return summary
        }
        if nearBest.count < 2 {
            summary.reason = .tooFewConvergedRuns
            return summary
        }
        if nearBest.contains(where: { $0.boundHits.contains { $0.component == index + 1 } }) {
            summary.reason = .parameterAtBound
            return summary
        }
        if singular {
            summary.reason = .singular
            return summary
        }

        let bestValues = nearBest.first?.components[index].values ?? [:]
        for parameter in fitted {
            guard let spread = FitStabilitySpread(nearBest.compactMap { $0.components[index].values[parameter] }) else { continue }
            summary.parameters[parameter] = spread
            if spread.width > tolerance * scale(parameter, bestValues) {
                summary.disagreeing.append(parameter)
            }
        }
        if let spread = FitStabilitySpread(nearBest.compactMap { $0.components[index].area }) {
            summary.area = spread
            summary.areaDisagrees = spread.width > tolerance * max(abs(spread.mean), .leastNormalMagnitude)
        }
        let unstable = !summary.disagreeing.isEmpty || summary.areaDisagrees
        summary.verdict = unstable ? .unstable : .stable
        if !unstable, let errors = bestReport?.uncertainties[component.id] {
            summary.bestRunStandardErrors = errors
        }
        return summary
    }

    /// r₁ = Σ eᵢeᵢ₊₁ / Σ eᵢ², or nil for fewer than three residuals or all zero.
    static func lag1Autocorrelation(_ residual: [Double]) -> Double? {
        guard residual.count >= 3 else { return nil }
        let mean = residual.reduce(0, +) / Double(residual.count)
        let e = residual.map { $0 - mean }
        let denominator = e.reduce(0) { $0 + $1 * $1 }
        guard denominator > 0 else { return nil }
        let numerator = zip(e, e.dropFirst()).reduce(0) { $0 + $1.0 * $1.1 }
        return numerator / denominator
    }
}
