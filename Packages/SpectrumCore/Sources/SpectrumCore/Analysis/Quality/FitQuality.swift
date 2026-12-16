import Foundation

/// Checks whether a peak fit can be trusted (docs/roadmap.md, "Spectrum quality panel").
///
/// Works from what a project stores (`FitResult`: residual, R², components), plus the
/// solver's report when the fit was just run, which adds convergence, bounds and
/// standard errors. The spectrum is the one the fit was made on, for its noise level.
///
/// `measured` is that spectrum before its processing, when it has any. Smoothing
/// takes the point-to-point roughness out of a spectrum, so the noise estimated on
/// a smoothed spectrum is far too small and a good fit's residual looks like many
/// times the noise. With `measured`, the residual is judged against the larger of
/// the two estimates (``noiseFloor(fitted:measured:range:options:)``).
public enum FitQuality {
    public static func check(
        _ fit: FitResult,
        spectrum: Spectrum,
        report: PeakFitReport? = nil,
        options: QualityOptions = QualityOptions(),
        measured: Spectrum? = nil
    ) -> [QualityIndicator] {
        var found: [QualityIndicator] = []
        func flag(_ severity: QualitySeverity, _ text: String, regions: [ClosedRange<Double>] = [], value: Double? = nil) {
            found.append(QualityIndicator(kind: .poorFit, severity: severity, explanation: text, regions: regions, value: value))
        }

        // Residual against the noise: a good model leaves only noise behind.
        // In the spectrum's own y unit, like the residual (%T stays %T).
        // Skip when the fit's recorded units do not match the spectrum's, so an
        // absorbance residual is never judged against %T noise or a mismatched x axis.
        let xUnitsMatch = (fit.xUnit ?? spectrum.xUnit) == spectrum.xUnit
        let yUnitsMatch = (fit.yUnit ?? spectrum.yUnit) == spectrum.yUnit
        let signal = QualitySignal(spectrum)
        let span = signal.ownSpan
        if xUnitsMatch, yUnitsMatch, !fit.residual.isEmpty,
           let noise = noiseFloor(fitted: spectrum, measured: measured, range: fit.range, options: options) {
            // Noise-free data would make any residual look large.
            let floor = max(noise, 1e-4 * span)
            let rms = (fit.residual.reduce(0) { $0 + $1 * $1 } / Double(fit.residual.count)).squareRoot()
            let ratio = floor > 0 ? rms / floor : 0
            if ratio > options.fitResidualNoiseMultiple {
                flag(ratio > 3 * options.fitResidualNoiseMultiple ? .warning : .notice,
                     "The residual (rms \(Spectrum.number(rms))) is \(String(format: "%.1f", ratio))× the spectrum's noise (\(Spectrum.number(noise))), so the model leaves real structure behind: a component may be missing, or the band shape or baseline may be wrong. The highlighted stretches are where it misses most.",
                     regions: misfitRegions(fit, spectrum: spectrum, limit: options.fitResidualNoiseMultiple * floor),
                     value: ratio)
            }
        }
        if let r2 = fit.rSquared, r2 < options.minimumFitRSquared {
            flag(.warning, "R² is \(String(format: "%.3f", r2)), below \(String(format: "%.2f", options.minimumFitRSquared)): the fit explains too little of the band's shape to trust its areas.",
                 regions: xUnitsMatch ? [fit.range] : [], value: r2)
        }

        let names = componentNames(fit)
        for component in fit.components {
            if let center = component.values[.center], !fit.range.contains(center) {
                flag(.warning, "\(names[component.id] ?? "A component")'s centre (\(Spectrum.number(center))) lies outside the fitted range \(Spectrum.number(fit.range.lowerBound))–\(Spectrum.number(fit.range.upperBound)), so the data do not show its top.",
                     regions: xUnitsMatch ? [fit.range] : [])
            }
        }

        if let report {
            for warning in report.warnings {
                switch warning {
                case .notConverged:
                    flag(.warning, "The solver stopped at its iteration limit, so the result may not be the best fit. Refit from better starting values or with fewer free parameters.")
                case .parametersNotDetermined:
                    flag(.warning, "Some parameters are redundant (two components on top of each other, or a width the data cannot pin down), so no uncertainties could be computed. Lock or tie one of them.")
                case let .parameterAtBound(id, parameter):
                    flag(.notice, "\(names[id] ?? "A component")'s \(label(parameter)) ended on its bound, so its value is set by the bound rather than the data.")
                case .noDegreesOfFreedom:
                    flag(.warning, "The range has no more points than free parameters, so the fit is not constrained by the data.")
                }
            }
            for component in fit.components {
                guard let errors = report.uncertainties[component.id] else { continue }
                for parameter in [FitParameter.height, .fwhm] {
                    guard let value = component.values[parameter], value != 0, let error = errors[parameter] else { continue }
                    let relative = error / abs(value)
                    if relative > options.maximumRelativeUncertainty {
                        flag(.notice, "\(names[component.id] ?? "A component")'s \(label(parameter)) is ±\(Spectrum.round(100 * relative))% of its value, so the data barely determine it.",
                             value: relative)
                    }
                }
            }
        }
        return found.sorted { $0.severity > $1.severity }
    }

    /// The noise a fit's residual on `fitted` is judged against, in its y unit: the
    /// roughness of `fitted`, or of `measured` scaled to it when that is larger.
    ///
    /// Processing may have rescaled y (normalization, a scale step), so the measured
    /// noise is multiplied by how much taller or shorter the band in `range` became:
    /// the y span of `fitted` over the y span of `measured` inside the range. That is
    /// an estimate, good when the band dominates the range. The measured spectrum is
    /// left out when it is in another x or y unit (a unit conversion is not a plain
    /// rescaling), has too few points in the range, or is flat there.
    public static func noiseFloor(
        fitted: Spectrum, measured: Spectrum?, range: ClosedRange<Double>, options: QualityOptions = QualityOptions()
    ) -> Double? {
        let own = QualitySignal(fitted).noise(saturationAbsorbance: options.saturationAbsorbance, inOwnUnits: true)
        guard let measured, measured.xUnit == fitted.xUnit, measured.yUnit == fitted.yUnit,
              let raw = QualitySignal(measured).noise(saturationAbsorbance: options.saturationAbsorbance, inOwnUnits: true),
              let fittedSpan = span(of: fitted, in: range), let measuredSpan = span(of: measured, in: range),
              measuredSpan > 0 else { return own }
        let scaled = raw * fittedSpan / measuredSpan
        guard scaled.isFinite else { return own }
        return max(own ?? 0, scaled)
    }

    /// The y span of the points inside `range`; nil with fewer than three of them.
    private static func span(of spectrum: Spectrum, in range: ClosedRange<Double>) -> Double? {
        var low = Double.infinity, high = -Double.infinity, count = 0
        for (x, y) in zip(spectrum.xValues, spectrum.yValues) where range.contains(x) && y.isFinite {
            low = min(low, y); high = max(high, y); count += 1
        }
        return count >= 3 ? high - low : nil
    }

    /// "Component 2 (1652)", by order in the fit.
    static func componentNames(_ fit: FitResult) -> [UUID: String] {
        var names: [UUID: String] = [:]
        for (index, component) in fit.components.enumerated() {
            let center = component.values[.center].map { " (\(String(format: "%.0f", $0)))" } ?? ""
            names[component.id] = "Component \(index + 1)\(center)"
        }
        return names
    }

    static func label(_ parameter: FitParameter) -> String {
        switch parameter {
        case .center: "centre"
        case .height: "height"
        case .fwhm: "width"
        case .mixing: "Lorentzian fraction"
        }
    }

    /// The x stretches where |residual| stays above `limit` for 3 points or more
    /// (gaps of one point joined), at most the three largest.
    static func misfitRegions(_ fit: FitResult, spectrum: Spectrum, limit: Double) -> [ClosedRange<Double>] {
        guard (fit.xUnit ?? spectrum.xUnit) == spectrum.xUnit,
              (fit.yUnit ?? spectrum.yUnit) == spectrum.yUnit else { return [] }
        let x = spectrum.xValues.filter { fit.range.contains($0) }
        guard x.count == fit.residual.count else { return [fit.range] }
        // Ascending x for runs.
        let order = x.indices.sorted { x[$0] < x[$1] }
        let over = order.map { abs(fit.residual[$0]) > limit }
        let runs = QualitySignal.runs(over, joiningGaps: 1).filter { $0.count >= 3 }
        let ranked = runs.sorted { a, b in
            a.map { abs(fit.residual[order[$0]]) }.reduce(0, +) > b.map { abs(fit.residual[order[$0]]) }.reduce(0, +)
        }
        return ranked.prefix(3).map { x[order[$0.lowerBound]]...x[order[$0.upperBound]] }.sorted { $0.lowerBound < $1.lowerBound }
    }
}
