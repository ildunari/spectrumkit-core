import Foundation

/// What is done to each spectrum on its own before the channels are centred.
public enum PCARowPretreatment: Sendable, Hashable, Codable {
    /// Use the values as given.
    case none
    /// Standard normal variate over the model's channels only (after the range and
    /// exclusions are applied), with ``Spectrum/standardNormalVariate(range:)``'s
    /// definition: (y − ȳ)/s with s the sample standard deviation (n − 1).
    case snv
    /// ``Spectrum/normalized(_:)`` on the whole input spectrum, before its channels
    /// are read. The method's own range decides where it measures.
    case normalize(NormalizationMethod)
}

/// How spectra are put on one grid of x values.
public enum PCAGridPolicy: String, Sendable, Hashable, Codable, CaseIterable {
    /// Every spectrum must have exactly the model's x values inside the selected
    /// channels (to 1e-9 of a point spacing). Anything else is refused.
    case requireCommon
    /// Spectra whose x values differ are linearly interpolated onto the model's grid
    /// (``Spectrum/resampled(onto:method:)``). Which spectra were interpolated is
    /// reported, never hidden. A spectrum must still cover the whole grid.
    case interpolate
}

/// The declared settings of a principal component analysis.
///
/// Mean-centring of every channel is always applied. ``scaling`` adds division by
/// each channel's standard deviation (``PLSScaling/autoscale``), which gives noisy
/// flat regions as much weight as bands.
public struct PCAOptions: Sendable, Hashable, Codable {
    /// Number of principal components kept in the model.
    public var components: Int
    /// The x range read, in the spectra's own x unit. nil reads the first spectrum's whole range.
    public var range: ClosedRange<Double>?
    /// x ranges left out of the model, such as a water-vapour or CO₂ region.
    public var excludedRanges: [ClosedRange<Double>]
    public var rowPretreatment: PCARowPretreatment
    public var scaling: PLSScaling
    public var grid: PCAGridPolicy

    public init(
        components: Int = 2,
        range: ClosedRange<Double>? = nil,
        excludedRanges: [ClosedRange<Double>] = [],
        rowPretreatment: PCARowPretreatment = .none,
        scaling: PLSScaling = .meanCenter,
        grid: PCAGridPolicy = .requireCommon
    ) {
        self.components = components
        self.range = range
        self.excludedRanges = excludedRanges
        self.rowPretreatment = rowPretreatment
        self.scaling = scaling
        self.grid = grid
    }
}

/// One spectrum given to a PCA, with optional metadata such as batch or instrument.
/// The metadata does not enter the calculation; it is carried into the scores table
/// so scores can be coloured by it, which is how confounding is exposed.
public struct PCASample: Sendable, Hashable {
    public var name: String
    public var spectrum: Spectrum
    /// Group column name → value, for example ["batch": "B2", "instrument": "ATR-1"].
    public var groups: [String: String]

    public init(name: String, spectrum: Spectrum, groups: [String: String] = [:]) {
        self.name = name
        self.spectrum = spectrum
        self.groups = groups
    }
}
