import Foundation

// The indicators, options and report of the spectrum quality checks
// (SpectrumQuality.swift, FitQuality.swift).

/// What a quality indicator is about.
public enum QualityKind: String, Sendable, Hashable, Codable, CaseIterable {
    /// Bands so strong that almost no light reached the detector, or a flat,
    /// clipped band top.
    case saturation
    /// Low signal-to-noise ratio.
    case noise
    /// The CO₂ doublet near 2350 cm⁻¹: the CO₂ in the beam changed between the
    /// background and the sample measurement.
    case carbonDioxide
    /// Water-vapour lines: sharp rotational lines in 1400–1900 and 3600–3900 cm⁻¹.
    case waterVapor
    /// A peak fit that does not describe the data, or whose numbers are not pinned down.
    case poorFit

    public var title: String {
        switch self {
        case .saturation: "Possible saturation"
        case .noise: "Noisy spectrum"
        case .carbonDioxide: "CO₂ interference"
        case .waterVapor: "Water vapour lines"
        case .poorFit: "Unreliable fit"
        }
    }
}

public enum QualitySeverity: String, Sendable, Hashable, Codable, Comparable {
    /// Worth knowing; results are probably still usable.
    case notice
    /// Check before trusting results that use the flagged region.
    case warning

    public static func < (a: Self, b: Self) -> Bool { a == .notice && b == .warning }
}

/// One finding from the quality checks. These are indicators with their evidence,
/// not diagnoses: each explanation names the number that tripped it and the
/// threshold, so the user can judge.
public struct QualityIndicator: Sendable, Hashable, Codable {
    public var kind: QualityKind
    public var severity: QualitySeverity
    /// One or two plain sentences: what was measured, what it may mean, what to do.
    public var explanation: String
    /// Where it was seen, in the spectrum's own x unit, ascending. Empty when the
    /// indicator is about the whole spectrum.
    public var regions: [ClosedRange<Double>]
    /// The measured number behind the indicator, as the explanation states it
    /// (highest absorbance, S/N, CO₂ amplitude, roughness ratio, residual ratio).
    public var value: Double?

    public init(
        kind: QualityKind,
        severity: QualitySeverity,
        explanation: String,
        regions: [ClosedRange<Double>] = [],
        value: Double? = nil
    ) {
        self.kind = kind
        self.severity = severity
        self.explanation = explanation
        self.regions = regions
        self.value = value
    }

    public var title: String { kind.title }
}

/// Thresholds for the quality checks. The defaults suit routine mid-IR spectra in
/// absorbance or %T; every one is a judgement call, which is why they are settings.
public struct QualityOptions: Sendable, Hashable, Codable {
    /// Absorbance at or above which a band counts as saturated. 2 A is 1 %T: 99% of
    /// the light is absorbed and detector noise and stray light dominate.
    public var saturationAbsorbance: Double
    /// Identical points in a row at the band top that count as clipping.
    public var flatTopPoints: Int
    /// Below this signal-to-noise ratio (largest band height over rms noise) the
    /// spectrum is flagged as noisy.
    public var minimumSignalToNoise: Double
    /// The CO₂ feature must be at least this many times the rms noise…
    public var atmosphericNoiseMultiple: Double
    /// …and at least this fraction of the largest band height.
    public var atmosphericFractionOfSignal: Double
    /// Fine structure (features a few cm⁻¹ wide) in the water-vapour regions, as a
    /// multiple of the fine structure elsewhere, above which water lines are flagged…
    public var waterRoughnessRatio: Double
    /// …when its robust spread is also at least this fraction of the largest band
    /// height. Five times this fraction makes it a warning.
    public var waterFractionOfSignal: Double
    /// Fits whose residual rms exceeds this multiple of the spectrum's noise are
    /// flagged: the model leaves structure the noise does not explain.
    public var fitResidualNoiseMultiple: Double
    /// Fits below this R² are flagged.
    public var minimumFitRSquared: Double
    /// A fitted height or width whose standard error exceeds this fraction of its
    /// value is flagged as not pinned down.
    public var maximumRelativeUncertainty: Double

    public init(
        saturationAbsorbance: Double = 2,
        flatTopPoints: Int = 4,
        minimumSignalToNoise: Double = 100,
        atmosphericNoiseMultiple: Double = 8,
        atmosphericFractionOfSignal: Double = 0.01,
        waterRoughnessRatio: Double = 3,
        waterFractionOfSignal: Double = 0.001,
        fitResidualNoiseMultiple: Double = 3,
        minimumFitRSquared: Double = 0.98,
        maximumRelativeUncertainty: Double = 0.5
    ) {
        self.saturationAbsorbance = saturationAbsorbance
        self.flatTopPoints = flatTopPoints
        self.minimumSignalToNoise = minimumSignalToNoise
        self.atmosphericNoiseMultiple = atmosphericNoiseMultiple
        self.atmosphericFractionOfSignal = atmosphericFractionOfSignal
        self.waterRoughnessRatio = waterRoughnessRatio
        self.waterFractionOfSignal = waterFractionOfSignal
        self.fitResidualNoiseMultiple = fitResidualNoiseMultiple
        self.minimumFitRSquared = minimumFitRSquared
        self.maximumRelativeUncertainty = maximumRelativeUncertainty
    }
}

/// The result of ``Spectrum/qualityReport(_:)``.
public struct QualityReport: Sendable, Hashable, Codable {
    /// Indicators, warnings first.
    public var indicators: [QualityIndicator]
    /// Estimated rms noise in the units the checks work in (absorbance for A and
    /// %T spectra, the spectrum's own unit otherwise). nil when it could not be
    /// estimated (fewer than 10 points).
    public var noise: Double?
    /// Largest band height over the rms noise; nil without a noise estimate, or
    /// infinite for noise-free data.
    public var signalToNoise: Double?
    /// Why the noise-based checks (signal-to-noise, CO₂, water vapour) could not run,
    /// or nil when they did. Saturation and clipping are still checked. Reports saved
    /// before this field existed decode with nil.
    public var notAssessedReason: String?

    public init(indicators: [QualityIndicator], noise: Double?, signalToNoise: Double?, notAssessedReason: String? = nil) {
        self.indicators = indicators
        self.noise = noise
        self.signalToNoise = signalToNoise
        self.notAssessedReason = notAssessedReason
    }

    /// Whether the checks that apply ran. A report with nothing flagged is clean
    /// only when they did.
    public var isAssessed: Bool { notAssessedReason == nil }
    /// Nothing flagged, and the checks ran (``isAssessed``).
    public var isClean: Bool { indicators.isEmpty && isAssessed }
    public var worstSeverity: QualitySeverity? { indicators.map(\.severity).max() }
}
