import Foundation

/// A method's own calibration standards, with any spectra and design metadata the
/// caller supplied, checked against what the method saved. Used only for the
/// labelled refits (cross-validation, permutation control, band baseline); the
/// external predictions never read it.
struct QuantCalibrationData {
    var names: [String]
    var concentrations: [Double]
    /// Sample identity per row: the method's recorded IDs (PLS), else declared ones.
    var sampleIDs: [String?]
    var designs: [QuantSampleDesign]
    /// Aligned with ``names``; nil unless every standard's spectrum was supplied.
    var spectra: [Spectrum]?
    /// PLS rows on the model grid (when spectra were supplied), or line responses.
    var plsRows: [[Double]]?
    var responses: [Double]?
    var concentrationRange: ClosedRange<Double>

    init(method: QuantMethod, rows: [QuantCalibrationRow]) throws(QuantificationError) {
        var recordedIDs: [String]?
        switch method.model {
        case .pls(let calibration):
            names = calibration.sampleNames
            concentrations = calibration.concentrations
            recordedIDs = calibration.sampleIDs
            concentrationRange = calibration.concentrationRange
        case .calibration(_, let line):
            names = line.standards.map(\.name)
            concentrations = line.standards.map(\.concentration)
            responses = line.standards.map(\.response)
            concentrationRange = line.concentrationRange
        }
        var byName: [String: QuantCalibrationRow] = [:]
        if !rows.isEmpty {
            guard Set(names).count == names.count else {
                throw .invalidValidationInput("the method's standard names repeat, so calibration rows cannot be matched to them")
            }
            for row in rows {
                guard names.contains(row.name) else {
                    throw .invalidValidationInput("\"\(row.name)\" is not a calibration standard of this method")
                }
                guard byName[row.name] == nil else { throw .invalidValidationInput("calibration standard \"\(row.name)\" is given twice") }
                byName[row.name] = row
            }
        }
        designs = names.map { byName[$0]?.design ?? QuantSampleDesign() }
        if let recordedIDs {
            for (i, declared) in designs.enumerated() {
                if let id = declared.sampleID, id != recordedIDs[i] {
                    throw .invalidValidationInput(
                        "calibration standard \"\(names[i])\" is declared as sample \"\(id)\" but the method recorded \"\(recordedIDs[i])\"")
                }
            }
            sampleIDs = recordedIDs
        } else {
            sampleIDs = designs.map(\.sampleID)
        }

        let supplied = names.compactMap { byName[$0]?.spectrum }
        guard supplied.isEmpty || supplied.count == names.count else {
            throw .invalidValidationInput("calibration spectra were given for \(supplied.count) of \(names.count) standards; give all or none")
        }
        guard !supplied.isEmpty else { return }
        spectra = supplied
        // Prediction through the saved method checks the frozen preprocessing
        // contract and units; reproducing the stored fit proves the spectrum is the
        // standard the method was built from, not a stand-in.
        for (i, name) in names.enumerated() {
            let row = byName[name]!
            let result = try method.predict(row.spectrum!, appliedPreprocessing: row.appliedPreprocessing)
            switch method.model {
            case .pls(let calibration):
                let expected = calibration.fittedConcentrations[i]
                let scale = Swift.max(1, abs(expected), concentrationRange.upperBound - concentrationRange.lowerBound)
                guard abs(result.concentration - expected) <= 1e-8 * scale else {
                    throw .invalidValidationInput("the spectrum given for \"\(name)\" does not reproduce the method's fitted value")
                }
            case .calibration:
                let expected = responses![i]
                guard let response = result.response, abs(response - expected) <= 1e-9 * Swift.max(1, abs(expected)) else {
                    throw .invalidValidationInput("the spectrum given for \"\(name)\" does not reproduce the method's stored response")
                }
            }
        }
        if case .pls(let calibration) = method.model {
            plsRows = try supplied.enumerated().map { i, spectrum throws(QuantificationError) in
                try PLSCalibration.sample(spectrum, on: calibration.xGrid, name: names[i], xUnit: calibration.xUnit, yUnit: calibration.yUnit)
            }
        }
    }

    var sampleKeys: [String] { QuantValidationMath.sampleKeys(sampleIDs) }

    /// Cross-validated predictions with the method's settings refitted per fold:
    /// the same component count and scaling for PLS, the same line form for a
    /// calibration line. Nothing here is written back into the method.
    func crossValidatedPredictions(
        method: QuantMethod, folds: [[Int]], concentrations y: [Double]
    ) throws(QuantificationError) -> [Double] {
        var predictions = [Double](repeating: .nan, count: y.count)
        for fold in folds {
            if Task.isCancelled { throw .cancelled }
            let held = Set(fold)
            let train = y.indices.filter { !held.contains($0) }
            guard !train.isEmpty else { throw .invalidSampleGroups("a fold holds out every calibration standard") }
            switch method.model {
            case .pls(let calibration):
                guard let plsRows else { throw .invalidValidationInput("PLS refits need every calibration spectrum") }
                // PLSFit fits up to n - 1 components (and needs two rows), the same
                // limit PLSCalibration applies to its own training sets.
                let a = calibration.model.componentCount
                let needed = Swift.max(2, a + 1)
                guard train.count >= needed else { throw .tooFewStandards(count: train.count, needed: needed) }
                let fit = try PLSFit(x: train.map { plsRows[$0] }, y: train.map { y[$0] }, maxComponents: a,
                                     scaling: calibration.model.scaling)
                guard fit.availableComponents >= a else { throw .tooManyComponents(requested: a, maximum: fit.availableComponents) }
                let b = fit.coefficients(components: a)
                for i in fold { predictions[i] = fit.predict(plsRows[i], components: a, coefficients: b) }
            case .calibration(_, let line):
                let responses = responses!
                let standards = train.map { CalibrationStandard(name: names[$0], concentration: y[$0], response: responses[$0]) }
                let refit = try LinearCalibration(standards: standards, throughOrigin: line.throughOrigin, confidenceLevel: line.confidenceLevel)
                for i in fold { predictions[i] = refit.predict(response: responses[i]).concentration }
            }
        }
        return predictions
    }

    /// Leave-one-group-out folds by a declared column. Every standard needs a
    /// value, and a sample's replicates must all sit in one group.
    func groupFolds(by factor: QuantDesignFactor) throws(QuantificationError) -> (labels: [String], folds: [[Int]]) {
        var labels: [String] = []
        var folds: [[Int]] = []
        var sampleGroup: [String: String] = [:]
        for (i, design) in designs.enumerated() {
            guard let value = factor == .sampleID ? sampleIDs[i] : design[factor] else {
                throw .invalidValidationInput("calibration standard \"\(names[i])\" has no declared \(factor.rawValue)")
            }
            if let id = sampleIDs[i] {
                if let other = sampleGroup[id], other != value {
                    throw .invalidSampleGroups("sample \"\(id)\" appears in \(factor.rawValue) \"\(other)\" and \"\(value)\"")
                }
                sampleGroup[id] = value
            }
            if let index = labels.firstIndex(of: value) { folds[index].append(i) } else { labels.append(value); folds.append([i]) }
        }
        guard labels.count >= 2 else {
            throw .invalidSampleGroups("leave-one-\(factor.rawValue)-out needs at least two declared groups; got \(labels.count)")
        }
        return (labels, folds)
    }

    /// The folds the method's own cross-validation used, rebuilt for lines.
    func sampleFolds(method: QuantMethod) throws(QuantificationError) -> [[Int]] {
        switch method.model {
        case .pls(let calibration):
            if let folds = calibration.validationFolds { return folds }
            return try calibration.crossValidation.groups(sampleIDs: names.indices.map { "row-\($0)" })
        case .calibration:
            return try CrossValidationScheme.leaveOneOut.groups(sampleIDs: sampleKeys)
        }
    }
}
