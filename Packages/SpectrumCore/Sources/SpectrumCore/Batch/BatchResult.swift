import Foundation

/// Something worth checking in one spectrum's batch result.
public enum BatchFlag: Sendable, Hashable {
    /// A processing step threw; later steps and the measurements did not run.
    case stepFailed(position: Int, kind: ProcessingKind, message: String)
    /// An integration range does not overlap the spectrum's data.
    case rangeOutsideData(name: String)
    /// An integration could not run (for example, its range is in an x unit that
    /// does not convert to the spectrum's); `reason` says why. Other measurements
    /// stand, so the result is flagged, not failed.
    case integrationFailed(name: String, reason: String)
    /// The data cover only part of an integration range, so the area was measured
    /// over `actual` instead of `requested` and does not compare with full-range
    /// results. The batch export lists the actual range next to the area.
    case partialRange(name: String, requested: ClosedRange<Double>, actual: ClosedRange<Double>)
    /// Peak picking was on and found nothing.
    case noPeaks
    /// The processed spectrum holds values that are not finite numbers.
    case nonFiniteValues
    /// An integration came out negative on absorbance-like data: over the range the
    /// curve runs below the straight line joining its ends (or below zero). Usually
    /// there is no band in the range, or one end sits on a neighbouring band. The
    /// area is kept as measured; clamping it would hide that.
    case negativeArea(name: String)
    /// An integration on %T data: absorption bands are dips there, so their areas
    /// are negative and do not compare with absorbance areas.
    case transmittanceArea(name: String)
    /// The recipe version was saved by a newer SpectrumKit (snapshot schema
    /// `found`); its settings may include ones this build cannot read, so nothing ran.
    case newerRecipeSchema(found: Int)
    /// The spectrum's override does not fit the recipe version that ran, so
    /// nothing ran rather than results half made by the recipe and half not.
    case invalidOverride(message: String)
    /// A recipe fit did not run or did not finish; `reason` says why. The other
    /// measurements stand, so the result is flagged, not failed.
    case fitFailed(name: String, reason: String)
    /// A recipe fit's range does not overlap the spectrum's data.
    case fitRangeOutsideData(name: String)
    /// A recipe fit finished with a warning worth checking before trusting it.
    case fitWarning(name: String, warning: RecipeFitWarning)
    /// The band-rule catalog could not be loaded, so no bands were assigned.
    case bandCatalogUnavailable(message: String)
    /// A quality warning on the input spectrum (``Spectrum/qualityReport(_:)``):
    /// saturation, low signal-to-noise, CO₂ or water vapour. Notices are left out of
    /// the batch table; the quality panel shows them.
    case quality(QualityIndicator)
    /// The quality checks on the input spectrum could not all run
    /// (``QualityReport/notAssessedReason``), so no quality flag does not mean clean.
    case qualityNotAssessed(reason: String)
    /// A quantification did not give a concentration; `reason` says why.
    case quantificationFailed(name: String, reason: String)
    /// A predicted concentration is below the method's limit of detection.
    case belowDetectionLimit(name: String)
    /// A predicted concentration is above the limit of detection but below the
    /// limit of quantitation, so it is not precise enough to report as a number.
    case belowQuantitationLimit(name: String)
    /// A prediction came with a warning worth checking before trusting it.
    case quantificationWarning(name: String, warning: QuantWarning)
    /// A group step (average replicates, subtract the batch's blank) could not make
    /// the spectrum to run on, so nothing ran.
    case groupFailed(message: String)
    /// The recipe searches the reference library and it could not be used.
    case libraryUnavailable(message: String)
    /// No reference in the library could be compared with the spectrum.
    case noLibraryMatch
    /// The best library match scores below the recipe's threshold, so the spectrum
    /// is probably not in the library.
    case weakLibraryMatch(name: String, score: Double)

    /// One line for the batch table and the results file.
    public var message: String {
        switch self {
        case let .stepFailed(position, kind, message): "Step \(position) (\(kind.rawValue)) failed: \(message)"
        case let .rangeOutsideData(name): "\(name) is outside the data"
        case let .integrationFailed(name, reason): "\(name) was not integrated: \(reason)"
        case let .partialRange(name, requested, actual):
            "\(name) is measured over \(span(actual)) only, not the requested \(span(requested)): the data stop short, so the area does not compare with full-range results"
        case .noPeaks: "No peaks found"
        case .nonFiniteValues: "Result has non-finite values"
        case let .negativeArea(name): "\(name) area is negative: the curve runs below the baseline here (no band, or a range end on a neighbouring band)"
        case let .transmittanceArea(name): "\(name) is measured on %T, where bands are dips and areas negative; convert to absorbance to compare"
        case let .newerRecipeSchema(found): "Recipe was saved by a newer SpectrumKit (recipe schema \(found); this build reads up to \(RecipeSnapshot.currentSchemaVersion)), so it was not run"
        case let .fitFailed(name, reason): "Fit \(name) failed: \(reason)"
        case let .fitRangeOutsideData(name): "Fit \(name) is outside the data"
        case let .fitWarning(name, warning): warning.message(fit: name)
        case let .bandCatalogUnavailable(message): "Bands were not assigned: \(message)"
        case let .quantificationFailed(name, reason): "\(name) was not quantified: \(reason)"
        case let .belowDetectionLimit(name): "\(name) is below the limit of detection"
        case let .belowQuantitationLimit(name): "\(name) is below the limit of quantitation"
        case let .quantificationWarning(name, warning): warning.message(quantification: name)
        case let .groupFailed(message): "The spectra could not be combined: \(message); nothing was run"
        case let .libraryUnavailable(message): "The library was not searched: \(message)"
        case .noLibraryMatch: "No library reference could be compared with this spectrum"
        case let .weakLibraryMatch(name, score): "Best library match is weak: \(name) scores \(String(format: "%.2f", score))"
        case let .invalidOverride(message): "This spectrum's override does not fit the recipe: \(message); nothing was run"
        case let .quality(indicator): indicator.title + Self.regions(indicator.regions)
        case let .qualityNotAssessed(reason): "Quality not assessed: \(reason)"
        }
    }

    /// All of one result's flags as one line. Integrations that share a reason are
    /// named together ("C=O and OH/NH are measured on %T, …") instead of repeating
    /// the same explanation once per integration.
    public static func summary(_ flags: [BatchFlag]) -> String {
        var parts: [String] = []
        var transmittance: [String] = [], negative: [String] = []
        var transmittanceAt: Int?, negativeAt: Int?
        for flag in flags {
            switch flag {
            case let .transmittanceArea(name):
                if transmittanceAt == nil { transmittanceAt = parts.count; parts.append("") }
                transmittance.append(name)
            case let .negativeArea(name):
                if negativeAt == nil { negativeAt = parts.count; parts.append("") }
                negative.append(name)
            default:
                parts.append(flag.message)
            }
        }
        if let at = transmittanceAt {
            parts[at] = transmittance.count == 1
                ? BatchFlag.transmittanceArea(name: transmittance[0]).message
                : "\(names(transmittance)) are measured on %T, where bands are dips and areas negative; convert to absorbance to compare"
        }
        if let at = negativeAt {
            parts[at] = negative.count == 1
                ? BatchFlag.negativeArea(name: negative[0]).message
                : "\(names(negative)) areas are negative: the curve runs below the baseline there (no band, or a range end on a neighbouring band)"
        }
        return parts.joined(separator: "; ")
    }

    private static func regions(_ regions: [ClosedRange<Double>]) -> String {
        regions.isEmpty ? "" : " at " + regions.prefix(3).map { "\(bound($0.lowerBound))–\(bound($0.upperBound))" }.joined(separator: ", ")
            + (regions.count > 3 ? " and \(regions.count - 3) more" : "")
    }

    /// Whole numbers in cm⁻¹ and nm; micrometre regions are a few tenths wide, so
    /// small values keep two decimals.
    private static func bound(_ value: Double) -> String {
        String(format: abs(value) < 100 ? "%.2f" : "%.0f", value)
    }

    private func span(_ range: ClosedRange<Double>) -> String {
        String(format: "%g–%g", range.lowerBound, range.upperBound)
    }

    private static func names(_ names: [String]) -> String {
        names.count <= 2 ? names.joined(separator: " and ") : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }
}

/// One spectrum's run of a recipe.
public struct BatchItemResult: Sendable, Hashable, Identifiable {
    public enum Status: String, Sendable, Hashable {
        case ok, flagged, failed
    }

    public let id: UUID
    /// The spectrum's name, or the file it came from.
    public var name: String
    public var recipeID: UUID
    public var recipeVersion: Int
    /// The spectrum after every recipe step; nil when a step failed.
    public var processed: Spectrum?
    public var peaks: [PeakList.Peak]
    /// The most prominent of ``peaks``: the strongest band in the picking direction
    /// (the deepest dip on %T), whatever the baseline level. Nil without peaks.
    public var strongestPeak: PeakList.Peak?
    /// Integration results by ``RecipeIntegration/id``; missing where the range
    /// missed the data.
    public var integrations: [UUID: IntegrationResult]
    /// Fit summaries by ``RecipeFit/id``; missing where the fit did not run or failed.
    public var fits: [UUID: RecipeFitSummary] = [:]
    /// The likely band groups; nil when the recipe assigns no bands, a step
    /// failed, or the catalog could not be loaded.
    public var bandAssignment: RecipeBandResult?
    /// Predicted concentrations by ``RecipeQuantification/id``; missing where the
    /// prediction failed.
    public var quantifications: [UUID: QuantResult] = [:]
    /// The best library matches, best first; nil when the recipe does not search
    /// the library, a step failed, or the library could not be used.
    public var libraryHits: [ReferenceHit]? = nil
    /// The spectra this result was made from, when the recipe has group steps.
    public var group: BatchGroupSummary? = nil
    public var flags: [BatchFlag]
    /// The override this spectrum ran with, if any. Kept with the result so the
    /// table and export show which numbers did not come from the recipe as saved.
    public var override: RecipeOverride? = nil

    public var status: Status {
        if flags.contains(where: \.failsResult) { return .failed }
        return flags.isEmpty ? .ok : .flagged
    }
}
