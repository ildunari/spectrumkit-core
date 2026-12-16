import Foundation

/// A saved, versioned quantification method: what to measure and the model that
/// turns it into a concentration.
///
/// Methods are applied as saved; building or changing one is always an explicit
/// step that makes a new ``version``, never a side effect of running a batch, so a
/// result can name exactly which method produced it.
public struct QuantMethod: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    public var name: String
    /// Starts at 1. Rebuilding the model or changing what it measures adds 1.
    public var version: Int
    /// What is being measured, such as "PEG" or "Drug load".
    public var analyte: String
    /// Concentration unit as typed, such as "mg/mL" or "% w/w". Only for display.
    public var concentrationUnit: String
    public var model: Model
    public var date: Date
    /// Nil for legacy/manual methods whose processing provenance is unknown.
    public var preprocessing: QuantPreprocessing?

    public enum Model: Sendable, Hashable, Codable {
        /// One band or band ratio, through a straight calibration line.
        case calibration(feature: QuantFeature, line: LinearCalibration)
        /// Many wavenumbers at once, through a PLS model.
        case pls(PLSCalibration)
    }

    public init(
        id: UUID = UUID(), name: String, version: Int = 1, analyte: String = "", concentrationUnit: String = "",
        model: Model, date: Date = Date(), preprocessing: QuantPreprocessing? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.analyte = analyte
        self.concentrationUnit = concentrationUnit
        self.model = model
        self.date = date
        self.preprocessing = preprocessing
    }

    /// The same method with a new model, one version later.
    public func revised(model: Model, date: Date = Date()) -> QuantMethod {
        var copy = self
        copy.model = model
        copy.version += 1
        copy.date = date
        return copy
    }

    /// Predicts the concentration in one spectrum.
    ///
    /// - Parameter replicates: for a calibration line, how many spectra were averaged
    ///   into `spectrum`, which narrows the interval. Ignored by PLS.
    public func predict(
        _ spectrum: Spectrum, replicates: Int = 1, appliedPreprocessing: QuantPreprocessing? = nil
    ) throws(QuantificationError) -> QuantResult {
        if let preprocessing {
            try preprocessing.validate()
            guard let appliedPreprocessing, preprocessing.isCompatible(with: appliedPreprocessing),
                  spectrum.xUnit == preprocessing.xUnit, spectrum.yUnit == preprocessing.yUnit else {
                if !preprocessing.matchesCurrentAlgorithmVersions {
                    throw .preprocessingMismatch(
                        "this method was trained with an older processing algorithm revision that this build no longer replays; rebuild the quantification method"
                    )
                }
                throw .preprocessingMismatch("supply matching processing provenance, or explicitly apply the saved pipeline to raw data")
            }
        }
        let legacyWarnings: [QuantWarning] = preprocessing == nil ? [.unverifiedPreprocessing] : []
        switch model {
        case .calibration(let feature, let line):
            if let xUnit = line.xUnit, let yUnit = line.yUnit, spectrum.xUnit != xUnit || spectrum.yUnit != yUnit {
                throw .unitMismatch(
                    expected: "\(xUnit.symbol), \(yUnit.label)", found: "\(spectrum.xUnit.symbol), \(spectrum.yUnit.label)")
            }
            let measured = try spectrum.measure(feature)
            let prediction = line.predict(response: measured.value, replicates: replicates)
            return QuantResult(
                methodID: id, methodVersion: version, spectrum: spectrum.name,
                concentration: prediction.concentration, interval: prediction.interval,
                standardError: prediction.standardError, response: measured.value, measurement: measured,
                belowDetectionLimit: prediction.belowDetectionLimit,
                belowQuantitationLimit: prediction.belowQuantitationLimit,
                warnings: Self.merged(measured.warnings, prediction.warnings) + legacyWarnings)
        case .pls(let calibration):
            let prediction = try calibration.predict(spectrum)
            return QuantResult(
                methodID: id, methodVersion: version, spectrum: spectrum.name,
                concentration: prediction.concentration, interval: nil, standardError: nil, response: nil,
                measurement: nil, belowDetectionLimit: nil, belowQuantitationLimit: nil,
                hotellingT2: prediction.hotellingT2, residualQ: prediction.residualQ, warnings: prediction.warnings + legacyWarnings)
        }
    }

    /// Checks what decoding cannot: that the model's arrays agree in size and its
    /// numbers can be used, so a damaged or hand-edited method fails with an error
    /// instead of crashing when applied. Methods built by SpectrumKit always pass.
    public func validate() throws(QuantificationError) {
        try preprocessing?.validate()
        switch model {
        case .calibration(_, let line):
            if let preprocessing, let xUnit = line.xUnit, let yUnit = line.yUnit,
               preprocessing.xUnit != xUnit || preprocessing.yUnit != yUnit {
                throw .invalidMethod("the preprocessing contract and calibration line use different units")
            }
            guard line.slope.isFinite, line.slope != 0, line.intercept.isFinite,
                  line.residualStandardDeviation.isFinite, line.residualStandardDeviation >= 0,
                  // Prediction divides by slope² × Sxx and scales by s / |slope|; a slope so
                  // small that these underflow or overflow would give NaN intervals.
                  (line.slope * line.slope * line.concentrationSumOfSquares).isNormal,
                  (line.residualStandardDeviation / abs(line.slope)).isFinite
            else { throw .invalidMethod("the calibration line's slope, intercept or scatter is not usable") }
            guard line.degreesOfFreedom >= 1, line.standards.count > line.degreesOfFreedom,
                  line.confidenceLevel > 0, 0.5 + line.confidenceLevel / 2 < 1,
                  line.concentrationSumOfSquares.isFinite, line.concentrationSumOfSquares > 0,
                  line.meanResponse.isFinite, line.meanConcentration.isFinite,
                  line.limitOfDetection.isFinite, line.limitOfQuantitation.isFinite,
                  line.concentrationRange.lowerBound.isFinite, line.concentrationRange.upperBound.isFinite
            else { throw .invalidMethod("the calibration line's standards, statistics or confidence level are not usable") }
        case .pls(let calibration):
            if let preprocessing, preprocessing.xUnit != calibration.xUnit || preprocessing.yUnit != calibration.yUnit {
                throw .invalidMethod("the preprocessing contract and PLS model use different units")
            }
            let m = calibration.model
            let p = calibration.xGrid.count
            let a = m.componentCount
            guard p > 0, a >= 1,
                  m.xMean.count == p, m.xScale.count == p, m.coefficients.count == p, m.vip.count == p,
                  m.weights.count >= a, m.loadings.count >= a, m.scoreVariances.count >= a, m.yLoadings.count >= a,
                  m.weights.prefix(a).allSatisfy({ $0.count == p }), m.loadings.prefix(a).allSatisfy({ $0.count == p }),
                  m.xScale.allSatisfy({ $0 != 0 && $0.isFinite }),
                  m.scoreVariances.prefix(a).allSatisfy({ $0 > 0 && $0.isFinite }),
                  m.yMean.isFinite, m.xMean.allSatisfy(\.isFinite), m.coefficients.allSatisfy(\.isFinite),
                  m.weights.prefix(a).allSatisfy({ $0.allSatisfy(\.isFinite) }),
                  m.loadings.prefix(a).allSatisfy({ $0.allSatisfy(\.isFinite) }),
                  m.hotellingLimit.map({ $0.isFinite && $0 > 0 }) ?? true,
                  m.residualLimit.map({ $0.isFinite && $0 >= 0 }) ?? true
            else { throw .invalidMethod("the PLS model's arrays do not match its \(p) variables and \(a) components") }
            let n = calibration.concentrations.count
            guard n >= 2, calibration.concentrations.allSatisfy(\.isFinite), calibration.xGrid.allSatisfy(\.isFinite),
                  zip(calibration.xGrid, calibration.xGrid.dropFirst()).allSatisfy({ $0 < $1 }),
                  calibration.sampleNames.count == n, calibration.fittedConcentrations.count == n,
                  calibration.crossValidatedConcentrations.count == n, !calibration.ranges.isEmpty,
                  calibration.componentScores.count >= a,
                  calibration.componentScores.enumerated().allSatisfy({ $0.element.components == $0.offset + 1 })
            else { throw .invalidMethod("the PLS calibration's standards do not fit together") }

            if let ids = calibration.sampleIDs, let folds = calibration.validationFolds {
                guard ids.count == n, try calibration.crossValidation.groups(sampleIDs: ids) == folds else {
                    throw .invalidMethod("PLS sample identities and validation folds disagree")
                }
            } else if calibration.sampleIDs != nil || calibration.validationFolds != nil {
                throw .invalidMethod("PLS must record both sample identities and validation folds")
            }

        }
    }

    private static func merged(_ a: [QuantWarning], _ b: [QuantWarning]) -> [QuantWarning] {
        a + b.filter { !a.contains($0) }
    }
}

/// A concentration predicted by a ``QuantMethod`` for one spectrum.
public struct QuantResult: Sendable, Hashable, Codable {
    public var methodID: UUID
    public var methodVersion: Int
    public var spectrum: String
    public var concentration: Double
    /// Confidence interval, for calibration lines only.
    public var interval: ClosedRange<Double>?
    public var standardError: Double?
    /// The measured band value or ratio, for calibration lines only.
    public var response: Double?
    public var measurement: QuantMeasurement?
    public var belowDetectionLimit: Bool?
    public var belowQuantitationLimit: Bool?
    /// PLS only (see ``PLSPrediction``).
    public var hotellingT2: Double?
    public var residualQ: Double?
    public var warnings: [QuantWarning]

    public init(
        methodID: UUID, methodVersion: Int, spectrum: String, concentration: Double,
        interval: ClosedRange<Double>?, standardError: Double?, response: Double?, measurement: QuantMeasurement?,
        belowDetectionLimit: Bool?, belowQuantitationLimit: Bool?,
        hotellingT2: Double? = nil, residualQ: Double? = nil, warnings: [QuantWarning]
    ) {
        self.methodID = methodID
        self.methodVersion = methodVersion
        self.spectrum = spectrum
        self.concentration = concentration
        self.interval = interval
        self.standardError = standardError
        self.response = response
        self.measurement = measurement
        self.belowDetectionLimit = belowDetectionLimit
        self.belowQuantitationLimit = belowQuantitationLimit
        self.hotellingT2 = hotellingT2
        self.residualQ = residualQ
        self.warnings = warnings
    }
}

extension LinearCalibration {
    /// Measures `feature` on each standard spectrum and fits the line.
    public init(
        feature: QuantFeature,
        standards: [(name: String, spectrum: Spectrum, concentration: Double)],
        throughOrigin: Bool = false,
        confidenceLevel: Double = 0.95
    ) throws(QuantificationError) {
        // Bands are ranges in x, and responses are compared as numbers, so every
        // standard must share one x and y unit; unknowns are checked against them.
        let units = standards.first.map { ($0.spectrum.xUnit, $0.spectrum.yUnit) }
        var points: [CalibrationStandard] = []
        for standard in standards {
            let s = standard.spectrum
            if let units, s.xUnit != units.0 || s.yUnit != units.1 {
                throw .unitMismatch(
                    expected: "\(units.0.symbol), \(units.1.label)", found: "\(s.xUnit.symbol), \(s.yUnit.label)")
            }
            let measured = try s.measure(feature)
            // A band cut short by the end of a standard measures less than the same
            // band on the others, which would bend the line without any warning.
            guard !measured.warnings.contains(.rangeClipped) else { throw .standardBandClipped(name: standard.name) }
            points.append(CalibrationStandard(name: standard.name, concentration: standard.concentration, response: measured.value))
        }
        try self.init(standards: points, throughOrigin: throughOrigin, confidenceLevel: confidenceLevel)
        xUnit = units?.0
        yUnit = units?.1
    }
}
