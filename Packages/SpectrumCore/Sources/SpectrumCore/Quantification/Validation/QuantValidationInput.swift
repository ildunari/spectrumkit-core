import Foundation

/// A declared design column of a validation sheet. Values are the user's labels;
/// nothing is inferred from file names, dates or concentrations.
public enum QuantDesignFactor: String, Sendable, Hashable, Codable, CaseIterable {
    case sampleID, batch, day, instrument
}

/// Declared design metadata for one observation. Nil means not declared, which
/// stays an explicit "not assessed" wherever the value would be needed.
public struct QuantSampleDesign: Sendable, Hashable, Codable {
    /// Independent sample (specimen) identity; technical replicates share it.
    public var sampleID: String?
    public var batch: String?
    public var day: String?
    public var instrument: String?

    public init(sampleID: String? = nil, batch: String? = nil, day: String? = nil, instrument: String? = nil) {
        func clean(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        self.sampleID = clean(sampleID)
        self.batch = clean(batch)
        self.day = clean(day)
        self.instrument = clean(instrument)
    }

    public subscript(factor: QuantDesignFactor) -> String? {
        switch factor {
        case .sampleID: sampleID
        case .batch: batch
        case .day: day
        case .instrument: instrument
        }
    }
}

/// One spectrum of the locked external test set, with its independent reference value.
public struct QuantExternalSample: Sendable, Hashable {
    public var name: String
    public var spectrum: Spectrum
    /// Reference concentration from an independent assay, in the method's unit.
    public var reference: Double
    public var design: QuantSampleDesign
    /// The processing the spectrum has had, checked against the method's frozen
    /// contract exactly as ``QuantMethod/predict(_:replicates:appliedPreprocessing:)`` does.
    public var appliedPreprocessing: QuantPreprocessing?

    public init(
        name: String, spectrum: Spectrum, reference: Double, design: QuantSampleDesign = QuantSampleDesign(),
        appliedPreprocessing: QuantPreprocessing? = nil
    ) {
        self.name = name
        self.spectrum = spectrum
        self.reference = reference
        self.design = design
        self.appliedPreprocessing = appliedPreprocessing
    }
}

/// Optional information about one of the method's own calibration standards,
/// matched to the method by its standard name. Concentrations always come from the
/// saved method, never from here.
public struct QuantCalibrationRow: Sendable, Hashable {
    /// The standard's name as saved in the method.
    public var name: String
    /// The standard's spectrum, needed for PLS refits and the band baseline. It must
    /// reproduce the method's stored fit, so a different spectrum cannot stand in.
    public var spectrum: Spectrum?
    public var design: QuantSampleDesign
    public var appliedPreprocessing: QuantPreprocessing?

    public init(
        name: String, spectrum: Spectrum? = nil, design: QuantSampleDesign = QuantSampleDesign(),
        appliedPreprocessing: QuantPreprocessing? = nil
    ) {
        self.name = name
        self.spectrum = spectrum
        self.design = design
        self.appliedPreprocessing = appliedPreprocessing
    }
}

/// Free-text context for the method card. SpectrumKit does not check these; they
/// record what the person says the method is for.
public struct QuantMethodNotes: Sendable, Hashable, Codable {
    public var population: String?
    public var matrix: String?
    public var units: String?
    public var acquisition: String?
    public var referenceAssay: String?

    public init(
        population: String? = nil, matrix: String? = nil, units: String? = nil,
        acquisition: String? = nil, referenceAssay: String? = nil
    ) {
        self.population = population
        self.matrix = matrix
        self.units = units
        self.acquisition = acquisition
        self.referenceAssay = referenceAssay
    }
}

/// What an external evaluation computes besides the locked predictions.
public struct QuantValidationOptions: Sendable, Hashable {
    /// Leave-one-group-out cross-validation on the calibration data by this declared
    /// column. Refits the model on calibration data only; nil skips it.
    public var groupBy: QuantDesignFactor?
    /// Permuted-target refits on calibration data (0 skips the control).
    public var permutations: Int
    public var seed: UInt64
    /// A single band or ratio for the naive band baseline, fitted on the method's
    /// own calibration spectra only. Nil skips it.
    public var baselineFeature: QuantFeature?
    /// Equal-width concentration bins across the calibration range.
    public var concentrationBins: Int
    public var notes: QuantMethodNotes

    public init(
        groupBy: QuantDesignFactor? = nil, permutations: Int = 0, seed: UInt64 = 1,
        baselineFeature: QuantFeature? = nil, concentrationBins: Int = 3, notes: QuantMethodNotes = QuantMethodNotes()
    ) {
        self.groupBy = groupBy
        self.permutations = permutations
        self.seed = seed
        self.baselineFeature = baselineFeature
        self.concentrationBins = concentrationBins
        self.notes = notes
    }
}
