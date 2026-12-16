import Foundation

/// The labelled refits: cross-validation and the permuted-target control. Each
/// one refits on the method's calibration standards only and never touches the
/// external set or the saved method.
extension QuantExternalValidation {
    /// PLS: the method's saved sample-grouped folds and predictions, read back
    /// without refitting. Calibration lines: leave-one-sample-out, refitted.
    static func sampleCrossValidation(
        method: QuantMethod, calibration: QuantCalibrationData
    ) throws(QuantificationError) -> QuantCrossValidationResult {
        let y = calibration.concentrations
        switch method.model {
        case .pls(let pls):
            return QuantCrossValidationResult(
                kind: .storedSampleGrouped, refit: false, status: .assessed,
                reason: pls.sampleIDs == nil ? "legacy method: folds were made row by row, not by sample" : nil,
                folds: pls.validationFolds?.count,
                metrics: QuantErrorMetrics(predicted: pls.crossValidatedConcentrations, reference: y), groups: [])
        case .calibration:
            do throws(QuantificationError) {
                let folds = try calibration.sampleFolds(method: method)
                let predicted = try calibration.crossValidatedPredictions(method: method, folds: folds, concentrations: y)
                return QuantCrossValidationResult(
                    kind: .leaveOneSampleOut, refit: true, status: .assessed, folds: folds.count,
                    metrics: QuantErrorMetrics(predicted: predicted, reference: y), groups: [])
            } catch .cancelled {
                throw .cancelled
            } catch {
                return QuantCrossValidationResult(
                    kind: .leaveOneSampleOut, refit: true, status: .insufficientData, reason: error.description, groups: [])
            }
        }
    }

    /// Leave-one-group-out by a declared batch, day or instrument column.
    static func groupCrossValidation(
        method: QuantMethod, calibration: QuantCalibrationData, factor: QuantDesignFactor
    ) throws(QuantificationError) -> QuantCrossValidationResult {
        let y = calibration.concentrations
        let folds: (labels: [String], folds: [[Int]])
        do throws(QuantificationError) {
            folds = try calibration.groupFolds(by: factor)
        } catch {
            return QuantCrossValidationResult(
                kind: .leaveOneGroupOut, factor: factor, refit: true, status: .notAssessed, reason: error.description, groups: [])
        }
        if case .pls = method.model, calibration.plsRows == nil {
            return QuantCrossValidationResult(
                kind: .leaveOneGroupOut, factor: factor, refit: true, status: .notAssessed,
                reason: "refitting PLS needs every calibration spectrum", folds: folds.folds.count, groups: [])
        }
        do throws(QuantificationError) {
            let predicted = try calibration.crossValidatedPredictions(method: method, folds: folds.folds, concentrations: y)
            var labels = [String](repeating: "", count: y.count)
            for (label, fold) in zip(folds.labels, folds.folds) { for i in fold { labels[i] = label } }
            return QuantCrossValidationResult(
                kind: .leaveOneGroupOut, factor: factor, refit: true, status: .assessed, folds: folds.folds.count,
                metrics: QuantErrorMetrics(predicted: predicted, reference: y),
                groups: QuantValidationMath.groups(labels: labels, predicted: predicted, reference: y, keys: calibration.sampleKeys))
        } catch .cancelled {
            throw .cancelled
        } catch {
            return QuantCrossValidationResult(
                kind: .leaveOneGroupOut, factor: factor, refit: true, status: .insufficientData,
                reason: error.description, folds: folds.folds.count, groups: [])
        }
    }

    /// Refits with shuffled calibration concentrations and the method's own folds
    /// and component count. A useful method's real RMSECV sits well below the
    /// permuted ones. Fixing the component count instead of reselecting it per
    /// permutation keeps the control simple; reselection would let the permuted
    /// models look somewhat better.
    static func permutationControl(
        method: QuantMethod, calibration: QuantCalibrationData, options: QuantValidationOptions
    ) throws(QuantificationError) -> QuantPermutationControl {
        var control = QuantPermutationControl(
            status: .assessed, refit: true, seed: options.seed, requested: options.permutations, unit: "sample",
            permutedRMSECV: [], atOrBelowReal: 0, failed: 0)
        if case .pls(let pls) = method.model {
            control.components = pls.model.componentCount
            guard calibration.plsRows != nil else {
                control.status = .notAssessed
                control.reason = "refitting PLS needs every calibration spectrum"
                return control
            }
        }
        let y = calibration.concentrations
        let folds: [[Int]]
        let real: Double
        do throws(QuantificationError) {
            folds = try calibration.sampleFolds(method: method)
            let predicted = try calibration.crossValidatedPredictions(method: method, folds: folds, concentrations: y)
            real = QuantErrorMetrics(predicted: predicted, reference: y)!.rmse
        } catch .cancelled {
            throw .cancelled
        } catch {
            control.status = .insufficientData
            control.reason = error.description
            return control
        }
        control.realRMSECV = real

        // Shuffle whole samples when replicates agree, so a sample's replicates keep one value.
        let keys = calibration.sampleKeys
        var order: [String] = []
        var value: [String: Double] = [:]
        var consistent = true
        for (i, key) in keys.enumerated() {
            if let existing = value[key] { if existing != y[i] { consistent = false } } else { order.append(key); value[key] = y[i] }
        }
        if !consistent { control.unit = "observation" }
        var generator = SplitMix64(seed: options.seed)
        for _ in 0..<options.permutations {
            if Task.isCancelled { throw .cancelled }
            let shuffled: [Double]
            if consistent {
                let permuted = generator.shuffled(order.map { value[$0]! })
                let assigned = Dictionary(uniqueKeysWithValues: zip(order, permuted))
                shuffled = keys.map { assigned[$0]! }
            } else {
                shuffled = generator.shuffled(y)
            }
            do throws(QuantificationError) {
                let predicted = try calibration.crossValidatedPredictions(method: method, folds: folds, concentrations: shuffled)
                let rmse = QuantErrorMetrics(predicted: predicted, reference: shuffled)!.rmse
                control.permutedRMSECV.append(rmse)
                if rmse <= real { control.atOrBelowReal += 1 }
            } catch .cancelled {
                throw .cancelled
            } catch {
                control.failed += 1
            }
        }
        control.medianPermutedRMSECV = QuantValidationMath.median(control.permutedRMSECV)
        control.minimumPermutedRMSECV = control.permutedRMSECV.min()
        if control.permutedRMSECV.isEmpty {
            control.status = .insufficientData
            control.reason = "every permuted refit failed"
        }
        return control
    }
}
