import Foundation

// Overlapping-band fitting (M7, D05–D07): a sum of Gaussian, Lorentzian or
// pseudo-Voigt components, optionally on a constant or linear baseline, fitted to
// one x range of one spectrum by bounded least squares.
//
// Locks remove a parameter from the fit and hold it at its value. Bounds limit the
// rest. Uncertainties come from the covariance s²·(JᵀJ)⁻¹ at the solution. The
// FitResult the app stores keeps the components, residual, R², baseline and a
// saved copy of the solver diagnostics (FitDiagnostics: termination, iterations,
// warnings, standard errors); the PeakFitReport holds the live ones.

public enum PeakFitter {
    /// Fits `components` to the points of `spectrum` whose x lies in `range`.
    ///
    /// Each component's `values` are the starting point (or the fixed value when
    /// locked), `locked` holds parameters out of the fit, and `bounds` override the
    /// defaults below for that parameter:
    ///
    /// - center: within `range`
    /// - height: ≥ 0 for maxima, ≤ 0 for minima (see ``PeakFitOptions/direction``)
    /// - fwhm: from the median point spacing up to twice the range width
    /// - mixing: 0 to 1, always (user bounds are intersected with it)
    ///
    /// A tied parameter is not fitted; its source is limited to the values that keep
    /// the tied value inside its domain (FWHM above zero, mixing 0 to 1) and the
    /// tied component's own bound, and a tie no source value satisfies throws
    /// ``PeakFitError/infeasibleTie(componentID:parameter:)``.
    ///
    /// A starting value outside its bounds is moved to the nearest bound. The
    /// returned ``FitResult`` keeps each component's id, model, locks and the
    /// user's own bounds, with fitted values.
    public static func fit(
        _ spectrum: Spectrum,
        range: ClosedRange<Double>,
        components: [FitComponent],
        entryID: UUID,
        historyRevision: Int,
        options: PeakFitOptions = PeakFitOptions()
    ) throws(PeakFitError) -> PeakFitReport {
        guard !components.isEmpty else { throw .noComponents }

        var xs: [Double] = []
        var ys: [Double] = []
        for (x, y) in zip(spectrum.xValues, spectrum.yValues) where range.contains(x) {
            xs.append(x)
            ys.append(y)
        }
        let m = xs.count
        let direction = options.direction ?? .natural(for: spectrum.yUnit)
        if options.baseline == .none, direction == .minima {
            let isPercentDipUnit = spectrum.yUnit == .transmittancePercent || spectrum.yUnit == .reflectancePercent
            let allNonNegativeAboveZero = !ys.isEmpty && ys.allSatisfy { $0 >= 0 } && ys.contains { $0 > 0 }
            let heightsNonPositive = components.allSatisfy { component in
                let upper = component.bounds[.height]?.upperBound ?? 0
                let lockedPositive = component.locked.contains(.height) && (component.values[.height] ?? 0) > 0
                return upper <= 0 && !lockedPositive
            }
            if isPercentDipUnit || (allNonNegativeAboveZero && heightsNonPositive) {
                throw .solver(.baselineRequiredForMinima)
            }
        }
        let spacing = spacingFloor(xs, range: range)
        let defaults = DefaultBounds(range: range, direction: direction, minimumWidth: spacing)

        let ties = try resolveTies(components)
        let tiedParameters = Set(ties.map { TiedKey(index: $0.index, parameter: $0.parameter) })

        // Lay out the free parameters: component slots first, then the baseline.
        var shapes: [PeakShapeParameters] = []
        var slots: [Slot] = []
        var initial: [Double] = []
        var lower: [Double] = []
        var upper: [Double] = []
        // Each parameter's bound as the fit applies it, for the saved bound hits.
        var effectiveBounds: [UUID: [FitParameter: ClosedRange<Double>]] = [:]
        for (index, component) in components.enumerated() {
            var shape = PeakShapeParameters(center: 0, height: 0, fwhm: 1, mixing: 0.5)
            for parameter in component.model.parameters {
                // A tied value is computed from its source below, never fitted.
                if tiedParameters.contains(TiedKey(index: index, parameter: parameter)) { continue }
                guard let value = component.values[parameter] ?? (parameter == .mixing ? 0.5 : nil) else {
                    throw .missingValue(componentID: component.id, parameter: parameter)
                }
                guard value.isFinite else { throw .invalidValue(componentID: component.id, parameter: parameter) }
                shape[parameter] = value
                if component.locked.contains(parameter) {
                    continue
                }
                let bound = component.bounds[parameter] ?? defaults.bound(for: parameter)
                var low = bound.lowerBound
                var high = bound.upperBound
                switch parameter {
                case .mixing:
                    low = max(low, 0)
                    high = min(high, 1)
                case .fwhm:
                    // A zero width would divide by zero in every shape.
                    low = max(low, defaults.minimumWidth * 1e-6)
                default:
                    break
                }
                guard !low.isNaN, !high.isNaN, low <= high else {
                    throw .invalidValue(componentID: component.id, parameter: parameter)
                }
                effectiveBounds[component.id, default: [:]][parameter] = low...high
                slots.append(.component(index, parameter))
                initial.append(min(max(value, low), high))
                lower.append(low)
                upper.append(high)
            }
            shapes.append(shape)
        }
        // A tied value is never fitted, so keep it valid by limiting its source to the
        // values whose image lies in the tied parameter's domain and bound.
        let tiedMinimumWidth = defaults.minimumWidth * Self.tiedWidthFraction
        for tie in ties {
            let component = components[tie.index]
            guard let domain = tiedDomain(of: tie.parameter, in: component, minimumWidth: tiedMinimumWidth),
                  let allowed = tie.tie.sourceValues(keepingTiedValueIn: domain)
            else { throw .infeasibleTie(componentID: component.id, parameter: tie.parameter) }
            effectiveBounds[component.id, default: [:]][tie.parameter] = domain
            guard let k = slots.firstIndex(where: { $0.isComponent(tie.source, tie.parameter) }) else {
                // A locked source: the tied value is fixed, and checked below.
                continue
            }
            lower[k] = max(lower[k], allowed.lowerBound)
            upper[k] = min(upper[k], allowed.upperBound)
            guard lower[k] <= upper[k] else {
                throw .infeasibleTie(componentID: component.id, parameter: tie.parameter)
            }
            initial[k] = min(max(initial[k], lower[k]), upper[k])
            shapes[tie.source][tie.parameter] = initial[k]
        }
        for tie in ties {
            shapes[tie.index][tie.parameter] = tie.tie.value(fromSource: shapes[tie.source][tie.parameter])
        }
        try validate(shapes, components: components, ties: ties, minimumWidth: tiedMinimumWidth)

        let referenceX = m > 0 ? (xs.min()! + xs.max()!) / 2 : 0
        let baselineStart = m > 0 ? baselineGuess(xs, ys, referenceX: referenceX) : (offset: 0, slope: 0)
        if options.baseline != .none {
            slots.append(.baselineOffset)
            initial.append(baselineStart.offset)
            lower.append(-.infinity)
            upper.append(.infinity)
        }
        if options.baseline == .linear {
            slots.append(.baselineSlope)
            initial.append(baselineStart.slope)
            lower.append(-.infinity)
            upper.append(.infinity)
        }

        let n = slots.count
        guard m >= n + 1 else { throw .tooFewPoints(available: m, needed: n + 1) }

        let model = FitModel(components: components, baseShapes: shapes, slots: slots, ties: ties, referenceX: referenceX)
        let solution: LeastSquaresSolution
        if n == 0 {
            // Everything locked: nothing to solve, but still report the residual.
            let r = model.residuals(initial, xs, ys)
            solution = LeastSquaresSolution(parameters: [], residuals: r, cost: 0.5 * sumOfSquares(r), iterations: 0, termination: .gradientConverged)
        } else {
            let problem = LeastSquaresProblem(
                initial: initial,
                lower: lower,
                upper: upper,
                residualCount: m,
                residuals: { model.residuals($0, xs, ys) },
                jacobian: { model.jacobian($0, xs) }
            )
            do {
                solution = try options.fitter.solve(problem, tolerances: options.tolerances)
            } catch {
                throw .solver(error)
            }
        }

        let p = solution.parameters
        var warnings: [PeakFitWarning] = []
        if !solution.termination.isConverged {
            warnings.append(.notConverged)
        }

        // Which slots ended on a bound.
        var onBound = [Bool](repeating: false, count: n)
        for k in 0..<n {
            let tolerance = 1e-9 * max(abs(p[k]), 1)
            onBound[k] = (lower[k].isFinite && p[k] - lower[k] <= tolerance)
                || (upper[k].isFinite && upper[k] - p[k] <= tolerance)
            if onBound[k], case let .component(index, parameter) = slots[k] {
                warnings.append(.parameterAtBound(componentID: components[index].id, parameter: parameter))
            }
        }

        // Uncertainties from the covariance of the slots that are not on a bound.
        let ssr = 2 * solution.cost
        let degreesOfFreedom = m - n
        var residualVariance: Double?
        var standardErrors = [Double?](repeating: nil, count: n)
        if degreesOfFreedom <= 0 {
            warnings.append(.noDegreesOfFreedom)
        } else if n > 0 {
            let s2 = ssr / Double(degreesOfFreedom)
            residualVariance = s2
            let interior = (0..<n).filter { !onBound[$0] }
            if !interior.isEmpty {
                let j = model.jacobian(p, xs)
                let f = interior.count
                var a = [Double](repeating: 0, count: f * f)
                for i in 0..<m {
                    for (row, k) in interior.enumerated() {
                        let jk = j[i * n + k]
                        if jk == 0 { continue }
                        for (col, l) in interior.enumerated() where col >= row {
                            a[row * f + col] += jk * j[i * n + l]
                        }
                    }
                }
                for row in 0..<f {
                    for col in 0..<row { a[row * f + col] = a[col * f + row] }
                }
                if let inverse = SmallMatrix.inverseSPD(a, n: f) {
                    for (row, k) in interior.enumerated() {
                        standardErrors[k] = (s2 * inverse[row * f + row]).squareRoot()
                    }
                } else {
                    warnings.append(.parametersNotDetermined)
                }
            }
        }

        // Write fitted values back into the components.
        var fitted = components
        for index in fitted.indices where fitted[index].model == .pseudoVoigt && fitted[index].values[.mixing] == nil {
            fitted[index].values[.mixing] = 0.5
        }
        var uncertainties: [UUID: [FitParameter: Double]] = [:]
        var baseline: FitBaselineResult?
        if options.baseline != .none {
            baseline = FitBaselineResult(kind: options.baseline, offset: 0, slope: 0, referenceX: referenceX)
        }
        for (k, slot) in slots.enumerated() {
            switch slot {
            case let .component(index, parameter):
                fitted[index].values[parameter] = p[k]
                if let error = standardErrors[k] {
                    uncertainties[components[index].id, default: [:]][parameter] = error
                }
            case .baselineOffset:
                baseline?.offset = p[k]
            case .baselineSlope:
                baseline?.slope = p[k]
            }
        }
        // Tied values follow their source; so does their uncertainty, scaled.
        for tie in ties {
            let source = model.unpack(p).shapes[tie.source][tie.parameter]
            fitted[tie.index].values[tie.parameter] = tie.tie.value(fromSource: source)
            if let error = uncertainties[components[tie.source].id]?[tie.parameter] {
                uncertainties[components[tie.index].id, default: [:]][tie.parameter] = abs(tie.tie.scale) * error
            }
        }

        // Every final shape must be physical, tied ones included.
        try validate(model.unpack(p).shapes, components: components, ties: ties, minimumWidth: tiedMinimumWidth)

        let mean = ys.reduce(0, +) / Double(m)
        let totalSquares = ys.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        let rSquared = totalSquares > 0 ? 1 - ssr / totalSquares : nil

        let result = FitResult(
            entryID: entryID,
            historyRevision: historyRevision,
            range: range,
            components: fitted,
            residual: solution.residuals.map { -$0 },
            rSquared: rSquared,
            baseline: baseline,
            xUnit: spectrum.xUnit,
            yUnit: spectrum.yUnit
        )
        var report = PeakFitReport(
            result: result,
            xValues: xs,
            baseline: baseline,
            uncertainties: uncertainties,
            residualVariance: residualVariance,
            termination: solution.termination,
            iterations: solution.iterations,
            warnings: warnings
        )
        report.result.diagnostics = FitDiagnostics(
            report: report, fitter: options.fitter, tolerances: options.tolerances, pointCount: m, freeParameterCount: n,
            effectiveBounds: effectiveBounds
        )
        return report
    }

    /// The ties that apply, checked: each names another component that has the
    /// parameter, whose own value is not tied.
    private static func resolveTies(_ components: [FitComponent]) throws(PeakFitError) -> [ResolvedTie] {
        let indexByID = Dictionary(components.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [ResolvedTie] = []
        for (index, component) in components.enumerated() {
            for parameter in FitParameter.allCases {
                guard let tie = component.ties[parameter], component.model.parameters.contains(parameter) else { continue }
                guard let source = indexByID[tie.sourceID], source != index,
                      components[source].model.parameters.contains(parameter),
                      components[source].ties[parameter] == nil,
                      tie.scale.isFinite, tie.offset.isFinite
                else { throw .invalidTie(componentID: component.id, parameter: parameter) }
                result.append(ResolvedTie(index: index, parameter: parameter, source: source, tie: tie))
            }
        }
        return result
    }

    /// Throws when a shape has a width at or below zero or a Lorentz fraction
    /// outside 0 to 1, or a tied value left its domain or bound. Allows rounding
    /// at the edge of a domain, since a tied value is computed, not clamped.
    private static func validate(
        _ shapes: [PeakShapeParameters],
        components: [FitComponent],
        ties: [ResolvedTie],
        minimumWidth: Double
    ) throws(PeakFitError) {
        for tie in ties {
            let component = components[tie.index]
            let value = shapes[tie.index][tie.parameter]
            guard let domain = tiedDomain(of: tie.parameter, in: component, minimumWidth: minimumWidth) else {
                throw .infeasibleTie(componentID: component.id, parameter: tie.parameter)
            }
            let slack = 1e-9 * max(abs(value), 1)
            guard value.isFinite, value >= domain.lowerBound - slack, value <= domain.upperBound + slack else {
                throw .infeasibleTie(componentID: component.id, parameter: tie.parameter)
            }
        }
        for (index, shape) in shapes.enumerated() {
            let parameters = components[index].model.parameters
            if !(shape.fwhm > 0) {
                throw .invalidValue(componentID: components[index].id, parameter: .fwhm)
            }
            if parameters.contains(.mixing), !(shape.mixing >= -1e-9 && shape.mixing <= 1 + 1e-9) {
                throw .invalidValue(componentID: components[index].id, parameter: .mixing)
            }
        }
    }

    /// Median gap between neighbouring x values, or nil for fewer than two points.
    /// The median x spacing in `range`, or its width (at least 1) without one.
    static func spacingFloor(_ xs: [Double], range: ClosedRange<Double>) -> Double {
        medianSpacing(xs) ?? max(range.upperBound - range.lowerBound, 1)
    }

    /// The smallest width a tied FWHM may take in a fit of `spectrum` over `range`
    /// (`fit` uses the same value).
    static func tiedMinimumWidth(_ spectrum: Spectrum, range: ClosedRange<Double>) -> Double {
        spacingFloor(spectrum.xValues.filter { range.contains($0) }, range: range) * tiedWidthFraction
    }

    /// A tied width's floor, as a fraction of the median spacing.
    static let tiedWidthFraction = 1e-6

    static func medianSpacing(_ xs: [Double]) -> Double? {
        guard xs.count >= 2 else { return nil }
        let sorted = xs.sorted()
        var gaps = zip(sorted.dropFirst(), sorted).map { $0 - $1 }.filter { $0 > 0 }
        guard !gaps.isEmpty else { return nil }
        gaps.sort()
        return gaps[gaps.count / 2]
    }

    /// A straight line through the two ends of the range, as a baseline start.
    private static func baselineGuess(_ xs: [Double], _ ys: [Double], referenceX: Double) -> (offset: Double, slope: Double) {
        guard let first = xs.indices.min(by: { xs[$0] < xs[$1] }),
              let last = xs.indices.max(by: { xs[$0] < xs[$1] }),
              xs[last] > xs[first]
        else { return (ys.first ?? 0, 0) }
        let slope = (ys[last] - ys[first]) / (xs[last] - xs[first])
        return (ys[first] + slope * (referenceX - xs[first]), slope)
    }
}

/// Default bounds for parameters the user left unbounded.
private struct DefaultBounds {
    let range: ClosedRange<Double>
    let direction: PeakDirection
    let minimumWidth: Double

    func bound(for parameter: FitParameter) -> ClosedRange<Double> {
        switch parameter {
        case .center:
            return range
        case .height:
            return direction == .maxima ? 0...Double.infinity : -Double.infinity...0
        case .fwhm:
            return minimumWidth...max(2 * (range.upperBound - range.lowerBound), minimumWidth)
        case .mixing:
            return 0...1
        }
    }
}

/// A tie with its components found: `index`'s `parameter` follows `source`'s.
private struct ResolvedTie {
    let index: Int
    let parameter: FitParameter
    let source: Int
    let tie: FitTie
}

private struct TiedKey: Hashable {
    let index: Int
    let parameter: FitParameter
}

/// Where a free parameter lives.
private enum Slot {
    case component(Int, FitParameter)
    case baselineOffset
    case baselineSlope

    func isComponent(_ index: Int, _ parameter: FitParameter) -> Bool {
        if case let .component(i, p) = self { return i == index && p == parameter }
        return false
    }
}

/// Evaluates the sum of components plus baseline for a vector of free parameters.
private struct FitModel {
    let components: [FitComponent]
    let baseShapes: [PeakShapeParameters]
    let slots: [Slot]
    let ties: [ResolvedTie]
    let referenceX: Double

    func unpack(_ p: [Double]) -> (shapes: [PeakShapeParameters], offset: Double, slope: Double) {
        var shapes = baseShapes
        var offset = 0.0
        var slope = 0.0
        for (k, slot) in slots.enumerated() {
            switch slot {
            case let .component(index, parameter): shapes[index][parameter] = p[k]
            case .baselineOffset: offset = p[k]
            case .baselineSlope: slope = p[k]
            }
        }
        for tie in ties {
            shapes[tie.index][tie.parameter] = tie.tie.value(fromSource: shapes[tie.source][tie.parameter])
        }
        return (shapes, offset, slope)
    }

    /// model − data at each point.
    func residuals(_ p: [Double], _ xs: [Double], _ ys: [Double]) -> [Double] {
        let (shapes, offset, slope) = unpack(p)
        var r = [Double](repeating: 0, count: xs.count)
        for i in xs.indices {
            let x = xs[i]
            var total = offset + slope * (x - referenceX)
            for (index, component) in components.enumerated() {
                total += component.model.value(at: x, shapes[index])
            }
            r[i] = total - ys[i]
        }
        return r
    }

    /// ∂(model − data)/∂p, row-major.
    func jacobian(_ p: [Double], _ xs: [Double]) -> [Double] {
        let (shapes, _, _) = unpack(p)
        let n = slots.count
        // Column of each (component, parameter) in the free vector, or nil when locked.
        var column: [[Int?]] = components.map { $0.model.parameters.map { _ in nil } }
        var offsetColumn: Int?
        var slopeColumn: Int?
        for (k, slot) in slots.enumerated() {
            switch slot {
            case let .component(index, parameter):
                let position = components[index].model.parameters.firstIndex(of: parameter)!
                column[index][position] = k
            case .baselineOffset: offsetColumn = k
            case .baselineSlope: slopeColumn = k
            }
        }
        var j = [Double](repeating: 0, count: xs.count * n)
        for i in xs.indices {
            let x = xs[i]
            let row = i * n
            var gradients: [[Double]] = []
            for (index, component) in components.enumerated() {
                let gradient = component.model.valueAndGradient(at: x, shapes[index]).gradient
                gradients.append(gradient)
                for (position, k) in column[index].enumerated() {
                    if let k { j[row + k] = gradient[position] }
                }
            }
            // A tied value moves with its source: chain rule, scaled by the tie.
            for tie in ties {
                let position = components[tie.index].model.parameters.firstIndex(of: tie.parameter)!
                let sourcePosition = components[tie.source].model.parameters.firstIndex(of: tie.parameter)!
                if let k = column[tie.source][sourcePosition] {
                    j[row + k] += tie.tie.scale * gradients[tie.index][position]
                }
            }
            if let offsetColumn { j[row + offsetColumn] = 1 }
            if let slopeColumn { j[row + slopeColumn] = x - referenceX }
        }
        return j
    }
}
