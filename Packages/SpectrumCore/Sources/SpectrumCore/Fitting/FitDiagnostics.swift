import Foundation

// The solver evidence saved with a fit (FitResult.diagnostics): which solver ran
// and why it stopped, how many iterations, the warnings, and each parameter's
// standard error or the reason it was not reported. PeakFitter records it with
// every new fit. A fit saved before this existed has none, and reports
// `FitResult.diagnosticsUnavailableMessage`; nothing regenerates it, because a
// refit today is not the run that produced the saved numbers.
//
// The enum-like fields are stored as strings and read leniently, so a value a
// later SpectrumKit adds still opens here (as an unrecognized name) instead of
// making the whole project unreadable. A later change to the layout itself must
// use a new key rather than reshape this one.

/// What the solver did for one saved fit.
public struct FitDiagnostics: Sendable, Hashable, Codable {
    /// Bump when the meaning of a field changes.
    public static let currentVersion = 1

    public var formatVersion: Int
    /// ``CurveFitter/solverName``, or "none" when every parameter was locked and
    /// nothing was solved.
    public var solver: String
    public var solverVersion: Int
    /// ``LeastSquaresTermination`` as a name: costConverged, stepConverged,
    /// gradientConverged, iterationLimit, stalled, noImprovement, or notSolved when nothing
    /// was free to fit.
    public var termination: String
    public var iterations: Int
    public var tolerances: CurveFitterTolerances
    /// Points inside the fit range.
    public var pointCount: Int
    /// Fitted parameters (components and baseline); locked and tied ones excluded.
    public var freeParameterCount: Int
    /// s², the residual variance per degree of freedom; nil without degrees of freedom.
    public var residualVariance: Double?
    public var warnings: [Warning]
    /// One row per component parameter, in component order.
    public var parameters: [Parameter]

    /// A ``PeakFitWarning`` as saved. `kind` is notConverged, parameterAtBound,
    /// parametersNotDetermined or noDegreesOfFreedom.
    public struct Warning: Sendable, Hashable, Codable {
        public var kind: String
        public var componentID: UUID?
        public var parameter: FitParameter?

        public init(kind: String, componentID: UUID? = nil, parameter: FitParameter? = nil) {
            self.kind = kind
            self.componentID = componentID
            self.parameter = parameter
        }

        public init(_ warning: PeakFitWarning) {
            switch warning {
            case .notConverged: self.init(kind: "notConverged")
            case let .parameterAtBound(id, parameter): self.init(kind: "parameterAtBound", componentID: id, parameter: parameter)
            case .parametersNotDetermined: self.init(kind: "parametersNotDetermined")
            case .noDegreesOfFreedom: self.init(kind: "noDegreesOfFreedom")
            }
        }

        /// The live warning, or nil for a kind this version does not know.
        public var peakFitWarning: PeakFitWarning? {
            switch kind {
            case "notConverged": .notConverged
            case "parameterAtBound": componentID.flatMap { id in parameter.map { .parameterAtBound(componentID: id, parameter: $0) } }
            case "parametersNotDetermined": .parametersNotDetermined
            case "noDegreesOfFreedom": .noDegreesOfFreedom
            default: nil
            }
        }

        public var message: String {
            switch kind {
            case "notConverged": "stopped at the iteration limit; the result may not be a minimum"
            case "parameterAtBound": "\(parameter?.rawValue ?? "a parameter") ended on its bound; its standard error is not reported"
            case "parametersNotDetermined": "the free parameters are (nearly) redundant; no standard errors are reported"
            case "noDegreesOfFreedom": "no points to spare beyond the free parameters; no standard errors are reported"
            default: "unrecognized warning \"\(kind)\" (saved by a newer SpectrumKit)"
            }
        }
    }

    /// One component parameter: its standard error, or why there is none.
    public struct Parameter: Sendable, Hashable, Codable {
        public var componentID: UUID
        public var parameter: FitParameter
        /// The linearized standard error (``PeakFitReport/uncertainties``). Assumes
        /// independent, equal noise; not a confidence interval.
        public var standardError: Double?
        /// Why `standardError` is missing: locked, atBound, tiedSourceSuppressed,
        /// parametersNotDetermined, noDegreesOfFreedom, notFinite or notEstimated.
        public var suppressed: String?
        /// The parameter ended on one of its bounds.
        public var atBound: Bool
        /// The component this value follows, for a tied parameter.
        public var tiedTo: UUID?

        public init(
            componentID: UUID, parameter: FitParameter, standardError: Double? = nil, suppressed: String? = nil,
            atBound: Bool = false, tiedTo: UUID? = nil
        ) {
            self.componentID = componentID
            self.parameter = parameter
            self.standardError = standardError
            self.suppressed = suppressed
            self.atBound = atBound
            self.tiedTo = tiedTo
        }
    }

    public init(
        solver: String, solverVersion: Int, termination: String, iterations: Int, tolerances: CurveFitterTolerances,
        pointCount: Int, freeParameterCount: Int, residualVariance: Double?, warnings: [Warning], parameters: [Parameter]
    ) {
        formatVersion = Self.currentVersion
        self.solver = solver
        self.solverVersion = solverVersion
        self.termination = termination
        self.iterations = iterations
        self.tolerances = tolerances
        self.pointCount = pointCount
        self.freeParameterCount = freeParameterCount
        self.residualVariance = residualVariance.flatMap { $0.isFinite ? $0 : nil }
        self.warnings = warnings
        self.parameters = parameters
    }

    /// The diagnostics of a finished fit. Every number is finite, so the project
    /// encoder can always write them.
    ///
    /// `effectiveBounds` holds each fitted or tied parameter's bound as the fit
    /// applied it (user bound or default, intersected with the physical domain).
    /// A parameter whose final value sits on one, within a relative 1e-9, is a
    /// bound hit; that includes tied parameters, which no solver slot reports.
    public init(
        report: PeakFitReport, fitter: any CurveFitter, tolerances: CurveFitterTolerances, pointCount: Int, freeParameterCount: Int,
        effectiveBounds: [UUID: [FitParameter: ClosedRange<Double>]] = [:]
    ) {
        let warnings = report.warnings
        let atBound = Set(warnings.compactMap { warning -> String? in
            if case let .parameterAtBound(id, parameter) = warning { return id.uuidString + parameter.rawValue }
            return nil
        })
        let notDetermined = warnings.contains(.parametersNotDetermined)
        let noFreedom = warnings.contains(.noDegreesOfFreedom)
        var rows: [Parameter] = []
        for component in report.result.components {
            for parameter in component.model.parameters {
                var row = Parameter(componentID: component.id, parameter: parameter)
                row.atBound = atBound.contains(component.id.uuidString + parameter.rawValue)
                    || Self.onBound(component.values[parameter], effectiveBounds[component.id]?[parameter])
                row.tiedTo = component.ties[parameter]?.sourceID
                if let error = report.uncertainties[component.id]?[parameter] {
                    if error.isFinite { row.standardError = error } else { row.suppressed = "notFinite" }
                } else if component.locked.contains(parameter) {
                    row.suppressed = "locked"
                } else if row.atBound {
                    row.suppressed = "atBound"
                } else if noFreedom {
                    row.suppressed = "noDegreesOfFreedom"
                } else if notDetermined {
                    row.suppressed = "parametersNotDetermined"
                } else if row.tiedTo != nil {
                    row.suppressed = "tiedSourceSuppressed"
                } else {
                    row.suppressed = "notEstimated"
                }
                rows.append(row)
            }
        }
        let solved = freeParameterCount > 0
        self.init(
            solver: solved ? fitter.solverName : "none",
            solverVersion: solved ? fitter.solverVersion : 0,
            termination: solved ? report.termination.name : "notSolved",
            iterations: report.iterations,
            tolerances: tolerances,
            pointCount: pointCount,
            freeParameterCount: freeParameterCount,
            residualVariance: report.residualVariance,
            warnings: warnings.map(Warning.init),
            parameters: rows
        )
    }

    /// True when `value` lies on a finite edge of `bound`, within a relative 1e-9
    /// (the tolerance PeakFitter uses for its own bound warnings).
    static func onBound(_ value: Double?, _ bound: ClosedRange<Double>?) -> Bool {
        guard let value, let bound, value.isFinite else { return false }
        let tolerance = 1e-9 * max(abs(value), 1)
        return (bound.lowerBound.isFinite && abs(value - bound.lowerBound) <= tolerance)
            || (bound.upperBound.isFinite && abs(bound.upperBound - value) <= tolerance)
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, solver, solverVersion, termination, iterations, tolerances
        case pointCount, freeParameterCount, residualVariance, warnings, parameters
    }

    /// Lenient: a field missing from a hand-edited or newer file reads as unknown
    /// rather than failing the project.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try c.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 1
        solver = try c.decodeIfPresent(String.self, forKey: .solver) ?? "unknown"
        solverVersion = try c.decodeIfPresent(Int.self, forKey: .solverVersion) ?? 0
        termination = try c.decodeIfPresent(String.self, forKey: .termination) ?? "unknown"
        iterations = try c.decodeIfPresent(Int.self, forKey: .iterations) ?? 0
        tolerances = try c.decodeIfPresent(CurveFitterTolerances.self, forKey: .tolerances) ?? CurveFitterTolerances()
        pointCount = try c.decodeIfPresent(Int.self, forKey: .pointCount) ?? 0
        freeParameterCount = try c.decodeIfPresent(Int.self, forKey: .freeParameterCount) ?? 0
        residualVariance = try c.decodeIfPresent(Double.self, forKey: .residualVariance)
        warnings = try c.decodeIfPresent([Warning].self, forKey: .warnings) ?? []
        parameters = try c.decodeIfPresent([Parameter].self, forKey: .parameters) ?? []
    }

    /// True when the solver stopped on a tolerance (or had nothing to solve).
    /// False at the iteration limit and for a termination this version does not know.
    public var converged: Bool {
        ["costConverged", "stepConverged", "gradientConverged", "noImprovement", "notSolved"].contains(termination)
    }

    /// The parameters that ended on a bound.
    public var boundHits: [Parameter] { parameters.filter(\.atBound) }
}

extension LeastSquaresTermination {
    /// The name saved in ``FitDiagnostics/termination``.
    public var name: String {
        switch self {
        case .costConverged: "costConverged"
        case .stepConverged: "stepConverged"
        case .gradientConverged: "gradientConverged"
        case .iterationLimit: "iterationLimit"
        case .stalled: "stalled"
        case .noImprovement: "noImprovement"
        }
    }
}

extension FitResult {
    /// What a reader shows for a fit with no saved diagnostics. Such a fit was
    /// saved before diagnostics were recorded, or re-saved by a SpectrumKit that
    /// did not know them; they are not recomputed.
    public static let diagnosticsUnavailableMessage =
        "diagnostics unavailable (saved before this version of SpectrumKit recorded them, or re-saved by an older version)"
}
