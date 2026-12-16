import Foundation

// The tentative band-assignment stage of a recipe: scores each processed spectrum
// against the bundled band-rule catalog (BandRules/) and keeps the likely groups,
// with the catalog version so results say which rules made them.

/// Band assignment settings for a recipe.
public struct RecipeBandAssignment: Sendable, Hashable, Codable {
    /// Matches at or above this confidence (0 to 1) are kept, as in the likely
    /// groups card (``BandRuleReport/likely(threshold:)``).
    public var threshold: Double
    /// How peaks are picked before scoring; nil uses the defaults of
    /// ``Spectrum/assignBands(catalog:peakOptions:scoring:)``.
    public var peaks: RecipeBandPeakSettings?

    public init(threshold: Double = 0.6, peaks: RecipeBandPeakSettings? = nil) {
        self.threshold = threshold
        self.peaks = peaks
    }
}

/// Peak picking for band assignment. Peaks are picked on the x axis in cm⁻¹ (a
/// wavelength spectrum is converted first), so the distance is in cm⁻¹.
public struct RecipeBandPeakSettings: Sendable, Hashable, Codable {
    /// Smallest prominence as a percentage of the spectrum's y span.
    public var prominencePercent: Double
    /// Of two peaks closer than this, in cm⁻¹, only the taller is kept.
    public var minimumDistance: Double

    public init(prominencePercent: Double = 2, minimumDistance: Double = 4) {
        self.prominencePercent = prominencePercent
        self.minimumDistance = minimumDistance
    }
}

/// One likely group in a spectrum's batch result.
public struct RecipeBandMatch: Sendable, Hashable, Codable {
    /// ``BandRule/id`` of the rule that matched.
    public var ruleID: String
    /// The group's name, such as "Ester C=O".
    public var name: String
    /// 0 to 1, calibrated on the band-rule benchmark (see ``BandRuleMatch/confidence``).
    public var confidence: Double
    /// Expected bands found, out of the bands the spectrum covers.
    public var foundCount: Int
    public var measuredCount: Int

    public init(ruleID: String, name: String, confidence: Double, foundCount: Int, measuredCount: Int) {
        self.ruleID = ruleID
        self.name = name
        self.confidence = confidence
        self.foundCount = foundCount
        self.measuredCount = measuredCount
    }

    public init(_ match: BandRuleMatch) {
        self.init(
            ruleID: match.rule.id, name: match.rule.group, confidence: match.confidence,
            foundCount: match.foundCount, measuredCount: match.measuredCount
        )
    }

    /// "Ester C=O (85%)", as the batch export lists it.
    public var label: String {
        "\(name) (\(Int((confidence * 100).rounded()))%)"
    }
}

/// One spectrum's band assignment.
public struct RecipeBandResult: Sendable, Hashable, Codable {
    /// ``BandRuleCatalog/catalogVersion`` of the rules used.
    public var catalogVersion: String
    /// Likely groups, highest confidence first.
    public var matches: [RecipeBandMatch]

    public init(catalogVersion: String, matches: [RecipeBandMatch]) {
        self.catalogVersion = catalogVersion
        self.matches = matches
    }
}

extension RecipeRunner {
    /// The band-rule catalog `recipe` needs, loaded once for a whole run: nil when
    /// the recipe assigns no bands, otherwise the bundled catalog or why it failed
    /// to load. Pass it to ``run(_:on:name:id:applier:catalog:)`` for every spectrum.
    public static func catalog(for recipe: Recipe) -> Result<BandRuleCatalog, BandRuleCatalogError>? {
        guard recipe.analysis.bandAssignment != nil else { return nil }
        return Result { () throws(BandRuleCatalogError) in try BandRuleCatalog.bundled() }
    }

    static func assignBands(
        _ settings: RecipeBandAssignment,
        on spectrum: Spectrum,
        catalog: Result<BandRuleCatalog, BandRuleCatalogError>
    ) -> (result: RecipeBandResult?, flags: [BatchFlag]) {
        let rules: BandRuleCatalog
        switch catalog {
        case let .success(loaded): rules = loaded
        case let .failure(error): return (nil, [.bandCatalogUnavailable(message: error.description)])
        }
        let report: BandRuleReport
        if let peaks = settings.peaks {
            let wavenumberSpectrum = spectrum.inWavenumbers ?? spectrum
            if let picked = wavenumberSpectrum.bandPickingSpectrum() {
                // Decoded settings may be hand-edited; negative values would score noise
                // as bands or switch thinning off.
                func nonNegative(_ value: Double, _ fallback: Double) -> Double { value.isFinite ? Swift.max(value, 0) : fallback }
                let defaults = RecipeBandPeakSettings()
                let options = PeakSearchOptions(
                    minimumProminence: ySpan(picked) * nonNegative(peaks.prominencePercent, defaults.prominencePercent) / 100,
                    minimumDistance: nonNegative(peaks.minimumDistance, defaults.minimumDistance),
                    baseReach: PeakSearchOptions.defaultBaseReach(for: picked)
                )
                report = picked.assignBands(catalog: rules, peakOptions: options)
            } else {
                report = spectrum.assignBands(catalog: rules)
            }
        } else {
            report = spectrum.assignBands(catalog: rules)
        }
        // A hand-edited or decoded recipe can carry any number; a score is 0 to 1.
        let threshold = settings.threshold.isFinite ? min(max(settings.threshold, 0), 1) : 0.6
        let matches = report.likely(threshold: threshold).map(RecipeBandMatch.init)
        return (RecipeBandResult(catalogVersion: report.catalogVersion, matches: matches), [])
    }
}
