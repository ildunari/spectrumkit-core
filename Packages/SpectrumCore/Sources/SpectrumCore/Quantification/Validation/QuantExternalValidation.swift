import Foundation

/// Evaluates a saved, locked ``QuantMethod`` on an external test set.
///
/// External predictions go through ``QuantMethod/predict(_:replicates:appliedPreprocessing:)``
/// exactly as saved: no centring, scaling, component count, band, line or
/// preprocessing step is fitted again, and the method value is never modified.
/// The optional cross-validation, permutation control and band baseline do refit,
/// on the method's own calibration standards only, and say so in their results.
///
/// The numbers describe this external set. They are not a prediction interval, a
/// coverage claim or proof that the method transfers to other batches, matrices or
/// instruments; independence rests on the sample, batch, day and instrument labels
/// the caller declares, which are checked against the calibration set where known.
public enum QuantExternalValidation {
    public static func evaluate(
        method: QuantMethod,
        external: [QuantExternalSample],
        calibration rows: [QuantCalibrationRow] = [],
        options: QuantValidationOptions = QuantValidationOptions()
    ) throws(QuantificationError) -> QuantValidationReport {
        try method.validate()
        guard !external.isEmpty else { throw .invalidValidationInput("the external set holds no spectra") }
        for sample in external where !sample.reference.isFinite {
            throw .invalidValidationInput("the reference value of \"\(sample.name)\" is not a finite number")
        }
        let calibration = try QuantCalibrationData(method: method, rows: rows)

        // Locked predictions.
        var predictions: [QuantValidationPrediction] = []
        for sample in external {
            if Task.isCancelled { throw .cancelled }
            let result = try method.predict(sample.spectrum, appliedPreprocessing: sample.appliedPreprocessing)
            predictions.append(QuantValidationPrediction(
                name: sample.name, design: sample.design, reference: sample.reference, predicted: result.concentration,
                error: result.concentration - sample.reference, hotellingT2: result.hotellingT2, residualQ: result.residualQ,
                warnings: result.warnings))
        }
        let predicted = predictions.map(\.predicted)
        let reference = predictions.map(\.reference)
        let keys = QuantValidationMath.sampleKeys(external.map(\.design.sampleID))
        let observation = QuantErrorMetrics(predicted: predicted, reference: reference)!
        let balanced = try sampleBalanced(predicted: predicted, reference: reference, external: external, keys: keys)

        func byFactor(_ factor: QuantDesignFactor) -> [QuantGroupError] {
            let labels = external.map { $0.design[factor] }
            guard labels.contains(where: { $0 != nil }) else { return [] }
            return QuantValidationMath.groups(
                labels: labels.map { $0 ?? "(not declared)" }, predicted: predicted, reference: reference, keys: keys)
        }
        var counts: [QuantWarning: Int] = [:]
        for prediction in predictions { for warning in Set(prediction.warnings) { counts[warning, default: 0] += 1 } }

        let baselines = try Self.baselines(
            method: method, calibration: calibration, external: external, reference: reference, keys: keys, options: options)
        let leakage = Self.leakage(calibration: calibration, external: external)
        let identical = calibration.spectra.map { spectra in
            external.filter { sample in
                spectra.contains { $0.xValues == sample.spectrum.xValues && $0.yValues == sample.spectrum.yValues }
            }.map(\.name)
        }
        var crossValidation = [try Self.sampleCrossValidation(method: method, calibration: calibration)]
        if let factor = options.groupBy {
            crossValidation.append(try Self.groupCrossValidation(method: method, calibration: calibration, factor: factor))
        }
        let permutation = options.permutations > 0
            ? try Self.permutationControl(method: method, calibration: calibration, options: options) : nil

        var report = QuantValidationReport(
            methodID: method.id, methodVersion: method.version, methodName: method.name, predictions: predictions,
            observationWeighted: observation, sampleBalanced: balanced,
            byBatch: byFactor(.batch), byDay: byFactor(.day), byInstrument: byFactor(.instrument),
            byConcentration: QuantValidationMath.concentrationBins(
                range: calibration.concentrationRange, bins: options.concentrationBins,
                predicted: predicted, reference: reference, keys: keys),
            warningCounts: QuantWarning.allCases.compactMap { w in counts[w].map { QuantWarningCount(warning: w, count: $0) } },
            baselines: baselines, leakage: leakage, identicalToCalibration: identical,
            crossValidation: crossValidation, permutationControl: permutation,
            card: QuantMethodCard(method: method, notes: options.notes))
        report.card.attach(report)
        return report
    }

    static func sampleBalanced(
        predicted: [Double], reference: [Double], external: [QuantExternalSample], keys: [String]
    ) throws(QuantificationError) -> QuantSampleBalancedMetrics {
        let undeclared = external.filter { $0.design.sampleID == nil }.count
        guard undeclared < external.count else {
            return QuantSampleBalancedMetrics(
                status: .notAssessed, reason: "no sample IDs were declared, so replicates cannot be combined",
                metrics: nil, undeclaredObservations: undeclared)
        }
        let means = try QuantValidationMath.sampleMeans(predicted: predicted, reference: reference, keys: keys)
        return QuantSampleBalancedMetrics(
            status: .assessed,
            reason: undeclared > 0 ? "\(undeclared) observations without a sample ID count as their own samples" : nil,
            metrics: QuantErrorMetrics(predicted: means.predicted, reference: means.reference), undeclaredObservations: undeclared)
    }

    static func baselines(
        method: QuantMethod, calibration: QuantCalibrationData, external: [QuantExternalSample],
        reference: [Double], keys: [String], options: QuantValidationOptions
    ) throws(QuantificationError) -> [QuantBaselineResult] {
        func result(_ kind: QuantBaselineResult.Kind, _ predicted: [Double]) throws(QuantificationError) -> QuantBaselineResult {
            let means = try QuantValidationMath.sampleMeans(predicted: predicted, reference: reference, keys: keys)
            return QuantBaselineResult(
                kind: kind, status: .assessed, metrics: QuantErrorMetrics(predicted: predicted, reference: reference),
                sampleBalanced: external.contains { $0.design.sampleID != nil }
                    ? QuantErrorMetrics(predicted: means.predicted, reference: means.reference) : nil)
        }
        let mean = calibration.concentrations.reduce(0, +) / Double(calibration.concentrations.count)
        var results = [try result(.trainingMean, external.map { _ in mean })]

        guard let feature = options.baselineFeature else {
            results.append(QuantBaselineResult(kind: .singleBand, status: .notAssessed, reason: "no baseline band was given"))
            return results
        }
        guard let spectra = calibration.spectra else {
            results.append(QuantBaselineResult(
                kind: .singleBand, status: .notAssessed, reason: "the band baseline needs the method's calibration spectra"))
            return results
        }
        do throws(QuantificationError) {
            let line = try LinearCalibration(feature: feature, standards: spectra.indices.map {
                (name: calibration.names[$0], spectrum: spectra[$0], concentration: calibration.concentrations[$0])
            })
            let predicted = try external.map { sample throws(QuantificationError) in
                try line.predict(response: sample.spectrum.measure(feature).value).concentration
            }
            results.append(try result(.singleBand, predicted))
        } catch .cancelled {
            throw .cancelled
        } catch {
            results.append(QuantBaselineResult(kind: .singleBand, status: .insufficientData, reason: error.description))
        }
        return results
    }

    static func leakage(calibration: QuantCalibrationData, external: [QuantExternalSample]) -> [QuantLeakageFinding] {
        QuantDesignFactor.allCases.map { factor in
            let externalValues = Set(external.compactMap { $0.design[factor] })
            let calibrationValues: [String?] = factor == .sampleID
                ? calibration.sampleIDs : calibration.designs.map { $0[factor] }
            guard !externalValues.isEmpty else {
                return QuantLeakageFinding(factor: factor, outcome: .notAssessed, shared: [],
                                           reason: "the external set declares no \(factor.rawValue)")
            }
            let known = Set(calibrationValues.compactMap { $0 })
            guard !known.isEmpty else {
                return QuantLeakageFinding(factor: factor, outcome: .notAssessed, shared: [],
                                           reason: "the calibration set's \(factor.rawValue) values are not known")
            }
            let shared = externalValues.intersection(known).sorted()
            if !shared.isEmpty {
                return QuantLeakageFinding(factor: factor, outcome: .shared, shared: shared,
                                           reason: "external observations share \(factor.rawValue) values with calibration: not independent for this column")
            }
            // An undeclared standard could carry any value, so independence is not shown.
            if calibrationValues.contains(nil) {
                return QuantLeakageFinding(
                    factor: factor, outcome: .notAssessed, shared: [],
                    reason: "only \(calibrationValues.compactMap { $0 }.count) of \(calibrationValues.count) calibration standards declare a \(factor.rawValue)")
            }
            let incomplete = external.contains { $0.design[factor] == nil }
            return QuantLeakageFinding(
                factor: factor, outcome: incomplete ? .notAssessed : .independent, shared: [],
                reason: incomplete ? "some external observations declare no \(factor.rawValue)" : nil)
        }
    }
}
