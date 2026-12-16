import Foundation

// The constrained-fitting stage of a recipe (roadmap "Batch processing": fitting
// stages): one overlapping-band fit per named x range, run on every processed
// spectrum after peaks and integrations. Components start either from the peak
// picker or from a saved template with its locks, bounds and ties.

/// One fit a recipe runs on each processed spectrum.
public struct RecipeFit: Sendable, Hashable, Codable, Identifiable {
    public let id: UUID
    public var name: String
    /// x range fitted, in ``xUnit`` when set or in each processed spectrum's x unit otherwise.
    public var range: ClosedRange<Double>
    /// Shape of automatically seeded components. A template's components keep
    /// their own models.
    public var model: PeakModel
    public var baseline: FitBaseline
    /// Which way the bands point; nil chooses from the y unit.
    public var direction: PeakDirection?
    public var seeding: RecipeFitSeeding
    /// The x unit ``range`` (and any template components' x positions/widths) are
    /// expressed in, or nil for legacy fits whose range is read directly in each
    /// processed spectrum's x unit (schema 10).
    public var xUnit: XUnit?
    /// The y unit the fit expects (primarily a `.template` fit's starting heights
    /// and bounds), or nil when unspecified (schema 10).
    public var yUnit: YUnit?

    public init(
        id: UUID = UUID(),
        name: String,
        range: ClosedRange<Double>,
        model: PeakModel = .gaussian,
        baseline: FitBaseline = .none,
        direction: PeakDirection? = nil,
        seeding: RecipeFitSeeding = .automatic(),
        xUnit: XUnit? = nil,
        yUnit: YUnit? = nil
    ) {
        self.id = id
        self.name = name
        self.range = range
        self.model = model
        self.baseline = baseline
        self.direction = direction
        self.seeding = seeding
        self.xUnit = xUnit
        self.yUnit = yUnit
    }

    /// The most components automatic seeding looks for, whatever a recipe file
    /// says: each one adds fitted parameters and two export columns.
    public static let maximumAutomaticComponents = 12

    /// How many components the fit can report: the template's count, or the
    /// automatic maximum (at most ``maximumAutomaticComponents``). The batch
    /// export has this many component columns.
    public var componentCapacity: Int {
        switch seeding {
        case let .automatic(maximumCount, _): min(max(maximumCount, 0), Self.maximumAutomaticComponents)
        case let .template(components): components.count
        }
    }
}

/// Where a recipe fit's starting components come from.
public enum RecipeFitSeeding: Sendable, Hashable, Codable {
    /// One component per picked peak in the range (``PeakFitter/suggestComponents(for:in:options:)``),
    /// the most prominent `maximumCount`. `prominencePercent` is the smallest
    /// prominence as a percent of the y span inside the range; nil uses the
    /// suggester's default (5 %).
    case automatic(maximumCount: Int = 8, prominencePercent: Double? = nil)
    /// The same components every time, as saved: starting values, locks, bounds
    /// and ties (tie sources refer to ids within the template).
    case template([FitComponent])

    private enum CodingKeys: String, CodingKey {
        case kind, maximumCount, prominencePercent, components
    }

    // Stored as {"kind": "automatic", "maximumCount": 8, "prominencePercent": 5}
    // or {"kind": "template", "components": [...]}, readable by hand and by scripts.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "automatic":
            self = .automatic(
                maximumCount: try c.decodeIfPresent(Int.self, forKey: .maximumCount) ?? 8,
                prominencePercent: try c.decodeIfPresent(Double.self, forKey: .prominencePercent)
            )
        case "template":
            self = .template(try c.decode([FitComponent].self, forKey: .components))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown fit seeding \"\(other)\".")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .automatic(maximumCount, prominencePercent):
            try c.encode("automatic", forKey: .kind)
            try c.encode(maximumCount, forKey: .maximumCount)
            try c.encodeIfPresent(prominencePercent, forKey: .prominencePercent)
        case let .template(components):
            try c.encode("template", forKey: .kind)
            try c.encode(components, forKey: .components)
        }
    }
}

/// A compact summary of one fitted component.
public struct RecipeFitComponentSummary: Sendable, Hashable, Codable {
    public var model: PeakModel
    public var center: Double
    public var height: Double
    public var fwhm: Double
    /// Lorentzian fraction; pseudo-Voigt only.
    public var mixing: Double?
    /// Area of the whole band.
    public var area: Double?

    public init(model: PeakModel, center: Double, height: Double, fwhm: Double, mixing: Double? = nil, area: Double? = nil) {
        self.model = model
        self.center = center
        self.height = height
        self.fwhm = fwhm
        self.mixing = mixing
        self.area = area
    }
}

/// Something to know about a finished recipe fit. Components are numbered from 1
/// in the order of ``RecipeFitSummary/components``.
public enum RecipeFitWarning: Sendable, Hashable, Codable {
    case notConverged
    case parameterAtBound(component: Int, parameter: FitParameter)
    case parametersNotDetermined
    case noDegreesOfFreedom
}

/// One spectrum's result for one ``RecipeFit``.
public struct RecipeFitSummary: Sendable, Hashable, Codable {
    /// In fit order: by position for automatic seeding, template order otherwise.
    public var components: [RecipeFitComponentSummary]
    public var rSquared: Double?
    public var warnings: [RecipeFitWarning]

    public init(components: [RecipeFitComponentSummary], rSquared: Double?, warnings: [RecipeFitWarning]) {
        self.components = components
        self.rSquared = rSquared
        self.warnings = warnings
    }

    /// The summary of a fitter report.
    public init(_ report: PeakFitReport) {
        let fitted = report.result.components
        let numbers = Dictionary(fitted.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { first, _ in first })
        components = fitted.map { component in
            RecipeFitComponentSummary(
                model: component.model,
                center: component.values[.center] ?? .nan,
                height: component.values[.height] ?? .nan,
                fwhm: component.values[.fwhm] ?? .nan,
                mixing: component.model == .pseudoVoigt ? component.values[.mixing] : nil,
                area: component.area
            )
        }
        rSquared = report.result.rSquared
        warnings = report.warnings.map { warning in
            switch warning {
            case .notConverged: .notConverged
            case let .parameterAtBound(id, parameter): .parameterAtBound(component: numbers[id] ?? 0, parameter: parameter)
            case .parametersNotDetermined: .parametersNotDetermined
            case .noDegreesOfFreedom: .noDegreesOfFreedom
            }
        }
    }
}

extension RecipeRunner {
    /// Runs one recipe fit on a processed spectrum: the summary when it ran (its
    /// warnings become flags as well), or nil with a flag saying why it did not.
    static func runFit(_ fit: RecipeFit, on spectrum: Spectrum, measured: Spectrum? = nil) -> (summary: RecipeFitSummary?, flags: [BatchFlag]) {
        let effectiveRange: ClosedRange<Double>
        switch fit.seeding {
        case .automatic:
            guard let converted = convertRange(fit.range, from: fit.xUnit, to: spectrum.xUnit) else {
                let from = fit.xUnit ?? spectrum.xUnit
                return (nil, [.fitFailed(
                    name: fit.name,
                    reason: rangeConversionFailureReason(from: from, to: spectrum.xUnit)
                )])
            }
            if let expectedY = fit.yUnit, expectedY != spectrum.yUnit {
                return (nil, [.fitFailed(
                    name: fit.name,
                    reason: "fit y unit is \(expectedY.label), spectrum is in \(spectrum.yUnit.label)"
                )])
            }
            effectiveRange = converted
        case .template:
            if let expectedX = fit.xUnit, expectedX != spectrum.xUnit,
               let expectedY = fit.yUnit, expectedY != spectrum.yUnit {
                return (nil, [.fitFailed(
                    name: fit.name,
                    reason: "template units (\(unitLabel(expectedX, distinctFrom: spectrum.xUnit)), \(expectedY.label)) do not match spectrum (\(unitLabel(spectrum.xUnit, distinctFrom: expectedX)), \(spectrum.yUnit.label))"
                )])
            }
            if let expectedX = fit.xUnit, expectedX != spectrum.xUnit {
                return (nil, [.fitFailed(
                    name: fit.name,
                    reason: "template x unit is \(unitLabel(expectedX, distinctFrom: spectrum.xUnit)), spectrum is in \(unitLabel(spectrum.xUnit, distinctFrom: expectedX))"
                )])
            }
            if let expectedY = fit.yUnit, expectedY != spectrum.yUnit {
                return (nil, [.fitFailed(
                    name: fit.name,
                    reason: "template y unit is \(expectedY.label), spectrum is in \(spectrum.yUnit.label)"
                )])
            }
            effectiveRange = fit.range
        }

        let pointsInRange = spectrum.xValues.filter { effectiveRange.contains($0) }.count
        guard pointsInRange > 0 else { return (nil, [.fitRangeOutsideData(name: fit.name)]) }

        let components: [FitComponent]
        switch fit.seeding {
        case let .automatic(_, prominencePercent):
            let ys = zip(spectrum.xValues, spectrum.yValues).filter { effectiveRange.contains($0.0) }.map(\.1)
            let span = (ys.max() ?? 0) - (ys.min() ?? 0)
            components = PeakFitter.suggestComponents(for: spectrum, in: effectiveRange, options: FitSeedOptions(
                model: fit.model,
                maximumCount: fit.componentCapacity,
                // A hand-edited recipe can carry a negative or non-finite percentage,
                // which would let every wiggle of noise seed a component.
                minimumProminence: prominencePercent.map { span * ($0.isFinite ? Swift.max($0, 0) : 0) / 100 },
                direction: fit.direction,
                baseline: fit.baseline
            ))
            if components.isEmpty {
                return (nil, [.fitFailed(name: fit.name, reason: "no peaks in the range to start from")])
            }
        case let .template(template):
            components = template
        }

        let report: PeakFitReport
        do {
            report = try PeakFitter.fit(
                spectrum, range: effectiveRange, components: components, entryID: spectrum.id, historyRevision: 0,
                options: PeakFitOptions(baseline: fit.baseline, direction: fit.direction)
            )
        } catch {
            return (nil, [.fitFailed(name: fit.name, reason: describe(error, components: components))])
        }
        let summary = RecipeFitSummary(report)
        // The data cover only part of the range: the fit used what is there, which
        // does not compare with fits over the whole range.
        let data = spectrum.xRange
        let covered = max(effectiveRange.lowerBound, data.lowerBound)...min(effectiveRange.upperBound, data.upperBound)
        let partial: [BatchFlag] = covered == effectiveRange ? [] : [.partialRange(name: "Fit \(fit.name)", requested: effectiveRange, actual: covered)]
        // A fit can converge and still describe the data badly (low R², a residual
        // far above the noise); those warnings go in the row like the spectrum's.
        // Solver warnings are already flags above, so the report is not passed.
        // The residual is judged against the noise of the spectrum as measured too:
        // a smoothing step would otherwise make every fit look far above the noise.
        let quality = FitQuality.check(report.result, spectrum: spectrum, measured: measured)
            .filter { $0.severity == .warning }.map(BatchFlag.quality)
        return (summary, partial + summary.warnings.map { .fitWarning(name: fit.name, warning: $0) } + quality)
    }

    static func describe(_ error: PeakFitError, components: [FitComponent]) -> String {
        func peak(_ id: UUID) -> String {
            components.firstIndex(where: { $0.id == id }).map { "peak \($0 + 1)" } ?? "a peak"
        }
        switch error {
        case .noComponents: return "the template has no components"
        case let .tooFewPoints(available, needed): return "needs \(needed) points in the range, has \(available)"
        case let .missingValue(id, parameter): return "\(peak(id)) has no starting \(parameter.rawValue)"
        case let .invalidValue(id, parameter): return "\(peak(id)) has an invalid \(parameter.rawValue) value or bound"
        case let .invalidTie(id, parameter): return "\(peak(id)) ties its \(parameter.rawValue) to a missing or tied component"
        case let .infeasibleTie(id, parameter): return "no value satisfies the \(parameter.rawValue) tie of \(peak(id))"
        case let .solver(error):
            switch error {
            case .nonFiniteResidual: return "the model is not a finite number at the starting values"
            case .dimensionMismatch, .invalidBounds: return "the solver rejected the problem (\(error))"
            case .cancelled: return "the fit was cancelled"
            case .baselineRequiredForMinima: return error.description
            }
        }
    }
}

extension RecipeFitWarning {
    /// The warning as part of a flag sentence about fit `name`.
    func message(fit name: String) -> String {
        switch self {
        case .notConverged:
            "Fit \(name) did not converge: the solver stopped at its iteration limit, so the result may not be the best fit"
        case let .parameterAtBound(component, parameter):
            "Fit \(name): peak \(component) \(parameter.rawValue) ended on its bound" + (parameter == .height ? " (a height at 0 usually means the data do not support that peak)" : "")
        case .parametersNotDetermined:
            "Fit \(name): parameters are not determined (peaks on top of each other, or a width the data cannot pin down)"
        case .noDegreesOfFreedom:
            "Fit \(name) has no points to spare beyond its free parameters, so its quality cannot be judged"
        }
    }
}
