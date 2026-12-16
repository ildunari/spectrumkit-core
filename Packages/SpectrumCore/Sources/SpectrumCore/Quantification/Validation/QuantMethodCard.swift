import Foundation

/// A plain-text summary of what a method is, what it was built on and what an
/// external test showed. The free-text fields are the person's own statements;
/// the rest is read from the method and the evaluation. It claims no prediction
/// interval and no validation beyond the numbers it lists.
public struct QuantMethodCard: Sendable, Hashable, Codable {
    public static let noIntervalStatement = "No prediction interval is claimed."

    public var formatVersion = 1
    public var methodName: String
    public var methodID: UUID
    public var methodVersion: Int
    public var analyte: String
    public var concentrationUnit: String
    /// "PLS, 3 components, mean-center", "band line" or "ratio line".
    public var model: String
    /// The x ranges a PLS model reads, or the band(s) a line measures.
    public var inputs: String
    public var preprocessing: String
    public var calibrationRange: ClosedRange<Double>
    public var calibrationObservations: Int
    /// Distinct recorded sample IDs; nil when the method did not record them.
    public var calibrationSamples: Int?
    public var crossValidation: String
    public var notes: QuantMethodNotes
    public var externalTest: ExternalSummary?
    public var limitations: [String]
    public var predictionInterval = Self.noIntervalStatement

    public struct ExternalSummary: Sendable, Hashable, Codable {
        public var observations: Int
        public var samples: Int?
        public var rmsep: Double
        public var bias: Double
        public var sep: Double?
        public var rSquared: Double?
        public var sampleBalancedRMSEP: Double?
        public var trainingMeanRMSEP: Double?
        public var singleBandRMSEP: Double?
        /// Columns whose values are shared with calibration (not independent).
        public var sharedWithCalibration: [QuantDesignFactor]
        public var notAssessedIndependence: [QuantDesignFactor]
    }

    public init(method: QuantMethod, notes: QuantMethodNotes) {
        methodName = method.name
        methodID = method.id
        methodVersion = method.version
        analyte = method.analyte
        concentrationUnit = method.concentrationUnit
        self.notes = notes
        if let contract = method.preprocessing {
            preprocessing = contract.steps.isEmpty
                ? "frozen contract: no processing steps"
                : "frozen contract: " + contract.steps.map(\.kind.rawValue).joined(separator: ", ")
        } else {
            preprocessing = "not recorded (legacy method)"
        }
        func number(_ value: Double) -> String { String(format: "%.6g", value) }
        switch method.model {
        case .pls(let pls):
            model = "PLS, \(pls.model.componentCount) components, \(pls.model.scaling.rawValue)"
            inputs = pls.ranges.map { "\(number($0.lowerBound))–\(number($0.upperBound)) \(pls.xUnit.symbol)" }.joined(separator: ", ")
            calibrationRange = pls.concentrationRange
            calibrationObservations = pls.concentrations.count
            calibrationSamples = pls.sampleIDs.map { Set($0).count }
            let scheme: String
            switch pls.crossValidation {
            case .leaveOneOut: scheme = "leave one sample out"
            case .venetianBlinds(let k): scheme = "\(k) venetian blinds by sample"
            }
            crossValidation = "\(scheme)\(pls.sampleIDs == nil ? " (legacy: row by row)" : ""), RMSECV \(number(pls.score.rmsecv))"
        case .calibration(let feature, let line):
            model = feature.bands.count == 2 ? "ratio line" : "band line"
            inputs = feature.bands.map { "\($0.kind.rawValue) \(number($0.range.lowerBound))–\(number($0.range.upperBound))" }
                .joined(separator: " / ")
            calibrationRange = line.concentrationRange
            calibrationObservations = line.standards.count
            calibrationSamples = nil
            crossValidation = "none saved with the method"
        }
        limitations = [
            "Results describe the external set evaluated here, not other populations, matrices, instruments or acquisition conditions.",
            "Independence rests on the declared sample, batch, day and instrument labels.",
            "Reference-assay uncertainty is not propagated into these errors.",
        ]
    }

    mutating func attach(_ report: QuantValidationReport) {
        let baseline = { (kind: QuantBaselineResult.Kind) in report.baselines.first { $0.kind == kind }?.metrics?.rmse }
        let m = report.observationWeighted
        externalTest = ExternalSummary(
            observations: m.count,
            samples: report.sampleBalanced.metrics?.count,
            rmsep: m.rmse, bias: m.bias, sep: m.sep, rSquared: m.rSquared,
            sampleBalancedRMSEP: report.sampleBalanced.metrics?.rmse,
            trainingMeanRMSEP: baseline(.trainingMean), singleBandRMSEP: baseline(.singleBand),
            sharedWithCalibration: report.leakage.filter { $0.outcome == .shared }.map(\.factor),
            notAssessedIndependence: report.leakage.filter { $0.outcome == .notAssessed }.map(\.factor))
        if let mean = externalTest?.trainingMeanRMSEP, m.rmse >= mean {
            limitations.append("The method did not beat the training-mean predictor on this external set.")
        }
        if let shared = externalTest?.sharedWithCalibration, !shared.isEmpty {
            limitations.append("The external set shares declared \(shared.map(\.rawValue).joined(separator: ", ")) values with calibration, "
                + "so it is not independent of calibration for those columns.")
        }
    }

    /// The card as plain lines of text (no Markdown or HTML).
    public var text: String {
        func number(_ value: Double?) -> String { value.map { String(format: "%.6g", $0) } ?? "n/a" }
        func note(_ value: String?) -> String { value ?? "not stated" }
        let unit = concentrationUnit.isEmpty ? "" : " \(concentrationUnit)"
        var lines = [
            "Method: \(methodName) (version \(methodVersion), \(methodID.uuidString))",
            "Analyte: \(analyte.isEmpty ? "not stated" : analyte); unit: \(concentrationUnit.isEmpty ? "not stated" : concentrationUnit)",
            "Population: \(note(notes.population))",
            "Matrix: \(note(notes.matrix))",
            "Units note: \(note(notes.units))",
            "Acquisition: \(note(notes.acquisition))",
            "Reference assay: \(note(notes.referenceAssay))",
            "Model: \(model); inputs: \(inputs)",
            "Preprocessing: \(preprocessing)",
            "Calibration range: \(number(calibrationRange.lowerBound))–\(number(calibrationRange.upperBound))\(unit); "
                + "\(calibrationObservations) observations"
                + (calibrationSamples.map { ", \($0) independent samples" } ?? ""),
            "Cross-validation: \(crossValidation)",
        ]
        if let e = externalTest {
            lines.append("External test: \(e.observations) observations" + (e.samples.map { ", \($0) samples" } ?? "")
                + "; RMSEP \(number(e.rmsep)), bias \(number(e.bias)), SEP \(number(e.sep)), R² \(number(e.rSquared))")
            lines.append("Sample-balanced RMSEP: \(number(e.sampleBalancedRMSEP)); training-mean RMSEP: \(number(e.trainingMeanRMSEP)); "
                + "single-band RMSEP: \(number(e.singleBandRMSEP))")
            let shared = e.sharedWithCalibration.map(\.rawValue).joined(separator: ", ")
            let unknown = e.notAssessedIndependence.map(\.rawValue).joined(separator: ", ")
            lines.append("Shared with calibration: \(shared.isEmpty ? "none found" : shared); not assessed: \(unknown.isEmpty ? "none" : unknown)")
        } else {
            lines.append("External test: none")
        }
        lines += limitations.map { "Limitation: \($0)" }
        lines.append(predictionInterval)
        return lines.joined(separator: "\n")
    }
}
