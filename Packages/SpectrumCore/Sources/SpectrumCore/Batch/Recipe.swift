import Foundation

// Reusable batch recipes (D20, roadmap "Batch processing with reusable recipes"):
// an ordered list of processing steps plus the measurements to take afterwards,
// saved under a name and run across many spectra. A recipe never edits the
// spectra it runs on; applying it to project entries appends its steps to their
// histories like any other processing.

/// A named, versioned recipe.
public struct Recipe: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    public var name: String
    /// Goes up by one with every saved change, so results can say exactly which
    /// recipe made them.
    public private(set) var version: Int
    /// Processing steps in order. Arithmetic steps may only use the recipe's own
    /// ``references`` (see ``isReusable(_:references:)``); disabled steps are
    /// skipped when the recipe runs.
    public var steps: [ProcessingStep]
    public var analysis: RecipeAnalysis
    /// Spectra the recipe carries for its arithmetic steps, such as a blank to
    /// subtract. Each revision keeps the ones its version used.
    public var references: [RecipeReference]
    /// Every saved version, oldest first, with what changed.
    public private(set) var revisions: [RecipeRevision]

    public init(
        id: UUID = UUID(), name: String, steps: [ProcessingStep], analysis: RecipeAnalysis = RecipeAnalysis(),
        references: [RecipeReference] = [], note: String = "Created", date: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.version = 1
        self.references = references
        self.steps = steps.filter { Self.isReusable($0, references: references) }
        self.analysis = analysis
        self.revisions = []
        self.revisions = [RecipeRevision(version: 1, date: date, note: note, snapshot: snapshot)]
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, steps, analysis, references, revisions
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        version = try container.decode(Int.self, forKey: .version)
        steps = try container.decode([ProcessingStep].self, forKey: .steps)
        analysis = try container.decode(RecipeAnalysis.self, forKey: .analysis)
        // Recipes saved before references existed have none.
        references = try container.decodeIfPresent([RecipeReference].self, forKey: .references) ?? []
        revisions = try container.decode([RecipeRevision].self, forKey: .revisions)
    }

    /// Records the current steps and analysis as a new version, keeping a copy of
    /// them in its revision so the version can be run again after later edits.
    public mutating func commitRevision(note: String, date: Date = Date()) {
        steps = steps.filter { Self.isReusable($0, references: references) }
        version += 1
        revisions.append(RecipeRevision(version: version, date: date, note: note, snapshot: snapshot))
    }

    /// The current steps and analysis, as a revision stores them.
    public var snapshot: RecipeSnapshot {
        RecipeSnapshot(steps: steps, analysis: analysis, references: references)
    }

    /// The recipe as it was at `version`, to run again: the current recipe for the
    /// current version, otherwise that revision's stored steps and analysis. Nil
    /// for a version that does not exist, one saved before revisions kept their
    /// settings (only its date, note and step count are known), or one whose
    /// snapshot comes from a newer schema, including the current version: a newer
    /// build's settings this build cannot decode would otherwise be dropped silently.
    public func atVersion(_ version: Int) -> Recipe? {
        let revision = revisions.first(where: { $0.version == version })
        if let schema = revision?.schemaVersion, schema > RecipeSnapshot.currentSchemaVersion { return nil }
        if version == self.version { return self }
        guard let snapshot = revision?.snapshot else { return nil }
        var old = self
        old.version = version
        old.steps = snapshot.steps
        old.analysis = snapshot.analysis
        old.references = snapshot.references
        old.revisions = revisions.filter { $0.version <= version }
        return old
    }

    /// The newer snapshot schema this recipe's own version was saved with, or nil
    /// when this build can run it. A recipe saved by a newer build decodes with the
    /// settings this build does not know dropped, so it must not run (or be saved
    /// back) as if nothing were missing. ``RecipeRunner`` refuses to run it.
    public var newerSchemaVersion: Int? {
        guard let schema = revisions.first(where: { $0.version == version })?.schemaVersion,
              schema > RecipeSnapshot.currentSchemaVersion else { return nil }
        return schema
    }

    /// The newest snapshot schema in any of this recipe's versions, when it is newer
    /// than this build reads. Rewriting such a recipe would drop that version's
    /// unknown settings, so a library holding one is kept read-only.
    public var newestUnsupportedSchemaVersion: Int? {
        revisions.compactMap(\.schemaVersion).filter { $0 > RecipeSnapshot.currentSchemaVersion }.max()
    }

    /// The newest snapshot schema newer than this build reads in any of `recipes`,
    /// or nil when every recipe can be rewritten without losing settings.
    public static func newestUnsupportedSchemaVersion(in recipes: [Recipe]) -> Int? {
        recipes.compactMap(\.newestUnsupportedSchemaVersion).max()
    }

    /// The enabled steps the recipe runs.
    public var activeSteps: [ProcessingStep] { steps.filter(\.isEnabled) }

    /// Whether a step kind can go in a recipe without other spectra. Arithmetic
    /// and merge need other spectra, which a recipe can only take from its own references.
    public static func isReusable(_ kind: ProcessingKind) -> Bool {
        kind != .arithmetic && kind != .merge
    }

    /// Whether a history step can go in a recipe as it is, without references: its
    /// kind can, and it names no other spectrum. Align by one band is reusable;
    /// Align against a reference spectrum is not, for the same reason as arithmetic.
    public static func isReusable(_ parameters: ProcessingParameters) -> Bool {
        isReusable(parameters.kind) && !parameters.needsRecipeReference && parameters.operandEntryIDs.isEmpty
    }

    /// Whether `step` can go in a recipe with `references`: every spectrum it names
    /// (arithmetic or merge operands, an alignment reference) is among the references,
    /// and a step that cannot run without one names at least one
    /// (``ProcessingParameters/needsRecipeReference``).
    public static func isReusable(_ step: ProcessingStep, references: [RecipeReference]) -> Bool {
        let operandIDs = step.parameters.operandEntryIDs
        if step.parameters.needsRecipeReference && operandIDs.isEmpty { return false }
        let ids = Set(references.map(\.id))
        return operandIDs.allSatisfy(ids.contains)
    }

    /// The references the enabled steps use, by id, to pass to a step applier as operands.
    public var operands: [UUID: Spectrum] {
        Dictionary(references.map { ($0.id, $0.spectrum) }, uniquingKeysWith: { first, _ in first })
    }

    /// The x unit a spectrum in `unit` is in after the recipe's steps, with
    /// `override` applied (skipped steps, changed settings): the unit the runner
    /// reads integration and fit ranges in. An override that does not fit the recipe
    /// is not run, so the recipe's own steps decide.
    public func outputXUnit(from unit: XUnit, override: RecipeOverride? = nil) -> XUnit {
        let steps = (try? override?.apply(to: self).get().steps) ?? activeSteps
        let operands = operands
        return steps.xUnit(before: nil, from: unit) { operands[$0]?.xUnit }
    }

    /// The reusable, enabled steps of a history, as fresh steps, and how many were
    /// left out.
    public static func steps(from history: [ProcessingStep]) -> (steps: [ProcessingStep], skipped: Int) {
        let enabled = history.filter(\.isEnabled)
        let kept = enabled.filter { isReusable($0.parameters) }.map { ProcessingStep(parameters: $0.parameters) }
        return (kept, history.count - kept.count)
    }
}

/// One saved version of a recipe.
public struct RecipeRevision: Sendable, Hashable, Codable {
    public var version: Int
    public var date: Date
    public var note: String
    public var stepCount: Int
    /// What the version ran. Nil for revisions saved before revisions kept their
    /// settings; those stay metadata only rather than being filled in with guesses.
    /// Also nil when the settings come from a newer schema this build cannot
    /// decode, such as a step kind it does not know; they are then kept in
    /// ``unreadableSnapshot`` and written back unchanged.
    public var snapshot: RecipeSnapshot?
    /// Settings from a newer schema that did not decode here, kept as they were so
    /// saving the recipe does not lose them. Such a version cannot run.
    public private(set) var unreadableSnapshot: RawJSON?

    public init(version: Int, date: Date, note: String, snapshot: RecipeSnapshot) {
        self.version = version
        self.date = date
        self.note = note
        self.stepCount = snapshot.steps.count
        self.snapshot = snapshot
    }

    /// The schema the version's settings were saved with, whether or not this build
    /// could decode them. Nil for revisions saved without settings.
    public var schemaVersion: Int? {
        snapshot?.schemaVersion ?? unreadableSnapshot?["schemaVersion"]?.intValue
    }

    private enum CodingKeys: String, CodingKey {
        case version, date, note, stepCount, snapshot
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        date = try container.decode(Date.self, forKey: .date)
        note = try container.decode(String.self, forKey: .note)
        stepCount = try container.decode(Int.self, forKey: .stepCount)
        do {
            snapshot = try container.decodeIfPresent(RecipeSnapshot.self, forKey: .snapshot)
        } catch {
            // Settings from a newer schema may hold step kinds or stages this build
            // does not know. Keep them as they are, so the rest of the recipe (and
            // the library) still reads; the version is refused like any newer one.
            // Settings that claim a schema this build reads are damaged: rethrow.
            let raw = try container.decode(RawJSON.self, forKey: .snapshot)
            guard let schema = raw["schemaVersion"]?.intValue, schema > RecipeSnapshot.currentSchemaVersion else { throw error }
            snapshot = nil
            unreadableSnapshot = raw
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(date, forKey: .date)
        try container.encode(note, forKey: .note)
        try container.encode(stepCount, forKey: .stepCount)
        if let snapshot {
            try container.encode(snapshot, forKey: .snapshot)
        } else {
            try container.encodeIfPresent(unreadableSnapshot, forKey: .snapshot)
        }
    }
}

/// A recipe version's complete settings, stored in its revision.
public struct RecipeSnapshot: Sendable, Hashable, Codable {
    /// The newest schema this build reads and writes. Bump it when a stored snapshot
    /// gains settings an older build would drop. A snapshot from a newer schema is
    /// kept as it is but not run (``Recipe/atVersion(_:)`` returns nil and
    /// ``RecipeRunner`` fails the run), and a library holding one is not rewritten.
    ///
    /// - 1: processing steps, peak picking and integrations.
    /// - 2: fitting stages (``RecipeAnalysis/fits``), band assignment
    ///   (``RecipeAnalysis/bandAssignment``) and shared references (``references``).
    /// - 3: quantification stages (``RecipeAnalysis/quantifications``).
    /// - 4: the processing steps added on 2026-10-11 (SNV, MSC, detrend, resample,
    ///   spike and peak removal, scattering baseline, 3rd and 4th derivatives, Raman
    ///   shift, pixel calibration and reference correction;
    ///   ``ProcessingParameters/recipeSchemaVersion``). Builds reading up to 3 cannot
    ///   decode most of them, so a recipe using one must not be stamped lower.
    ///
    /// - 5: quantification methods with a mandatory saved preprocessing contract.
    /// - 6: normalize steps written as parameter version 2 (a picked peak, a linear
    ///   area baseline, or positions with their x unit). Builds reading up to 5 fail
    ///   to decode them, so such a recipe is stamped 6 and they refuse it cleanly.
    /// - 7: baseline-selective smoothing and sensitivity correction steps, and
    ///   scale-and-shift steps that stretch x (parameter version 2).
    /// - 8: group steps (``RecipeAnalysis/grouping``) and the library search stage
    ///   (``RecipeAnalysis/librarySearch``). Older builds would run such a recipe
    ///   without averaging replicates or subtracting the blank, so they must refuse it.
    /// - 9: quantification methods whose ``QuantPreprocessing`` contract uses format 2
    ///   (per-step algorithm versions above 1). Older builds would strip
    ///   `stepAlgorithmVersions` on save, so they must keep the snapshot read-only.
    /// - 10: explicit x/y units on integrations (``RecipeIntegration/xUnit``) and fits
    ///   (``RecipeFit/xUnit``, ``RecipeFit/yUnit``). Older builds would drop these units
    ///   on save or run ranges in the wrong unit, so they must refuse such snapshots.
    /// - 11: parameter version 2 for `%T`-in-absorbance and guard steps (`arithmetic`
    ///   `subtract`/`scaledSubtract`/`add`, `merge` `.average`/`.crossfade`/
    ///   `scalesToMatch`, `detrend`, and `smoothBaselineSelective`). Older builds
    ///   refuse `parametersVersion: 2` for these kinds, so recipes carrying any of
    ///   them are stamped 11 while legacy v1 steps keep their earlier schema.
    /// - 12: parameter version 2 for `referenceCorrection` (refuses logarithmic
    ///   `.absorbance`/`.kubelkaMunk` inputs while replaying legacy v1 steps).
    ///
    /// A step kind or step setting added later must raise
    /// ``ProcessingParameters/recipeSchemaVersion`` and this number together.
    public static let currentSchemaVersion = 12

    public var schemaVersion: Int
    public var steps: [ProcessingStep]
    public var analysis: RecipeAnalysis
    public var references: [RecipeReference]

    /// A snapshot stamped with `schemaVersion`, or by default with the oldest schema
    /// that holds its settings (``requiredSchemaVersion(steps:analysis:references:)``),
    /// so a recipe that uses no newer feature stays runnable by older builds.
    public init(steps: [ProcessingStep], analysis: RecipeAnalysis, references: [RecipeReference] = [], schemaVersion: Int? = nil) {
        self.schemaVersion = schemaVersion ?? Self.requiredSchemaVersion(steps: steps, analysis: analysis, references: references)
        self.steps = steps
        self.analysis = analysis
        self.references = references
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, steps, analysis, references
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        steps = try container.decode([ProcessingStep].self, forKey: .steps)
        analysis = try container.decode(RecipeAnalysis.self, forKey: .analysis)
        references = try container.decodeIfPresent([RecipeReference].self, forKey: .references) ?? []
    }

    /// The oldest schema whose builds can run these settings without dropping any:
    /// the highest version any feature in use needs. Older builds refuse such a
    /// version instead of running it without those settings.
    public static func requiredSchemaVersion(steps: [ProcessingStep], analysis: RecipeAnalysis, references: [RecipeReference] = []) -> Int {
        let features: [(inUse: Bool, schema: Int)] = [
            (!analysis.fits.isEmpty, 2),
            (analysis.bandAssignment != nil, 2),
            (!references.isEmpty, 2),
            (!analysis.quantifications.isEmpty, 3),
            (analysis.quantifications.contains { $0.method.preprocessing != nil }, 5),
            (analysis.grouping?.isEmpty == false, 8),
            (analysis.librarySearch != nil, 8),
            (analysis.quantifications.contains { $0.method.preprocessing?.requiresFormat2 == true }, 9),
            (analysis.integrations.contains { $0.xUnit != nil }
                || analysis.fits.contains { $0.xUnit != nil || $0.yUnit != nil }, 10),
        ]
        let quantStepSchema = analysis.quantifications
            .compactMap(\.method.preprocessing)
            .flatMap(\.steps)
            .map(\.parameters.recipeSchemaVersion)
            .max() ?? 1
        let stepSchema = max(steps.map(\.parameters.recipeSchemaVersion).max() ?? 1, quantStepSchema)
        return max(stepSchema, features.filter(\.inUse).map(\.schema).max() ?? 1)
    }
}

/// Measurements a recipe takes on each processed spectrum.
public struct RecipeAnalysis: Sendable, Hashable, Codable {
    /// Peak picking, or nil to skip it.
    public var peaks: RecipePeakSettings?
    /// Named ranges to integrate, in each integration's ``RecipeIntegration/xUnit``
    /// when set or each processed spectrum's x unit otherwise.
    public var integrations: [RecipeIntegration]
    /// Constrained fits, run after peaks and integrations (schema 2).
    public var fits: [RecipeFit]
    /// Tentative band assignment, or nil to skip it (schema 2).
    public var bandAssignment: RecipeBandAssignment?
    /// Concentrations predicted with saved methods, run last (schema 3).
    public var quantifications: [RecipeQuantification]
    /// Group steps the batch does across spectra before the recipe's own steps:
    /// average replicates, subtract the batch's blank (schema 8). They are kept with
    /// the measurement settings so everything that copies a recipe's settings
    /// carries them. Nil runs every spectrum on its own.
    public var grouping: RecipeGrouping?
    /// Ranks the reference library against each processed spectrum, or nil to skip
    /// it (schema 8).
    public var librarySearch: RecipeLibrarySearch?

    public init(
        peaks: RecipePeakSettings? = nil,
        integrations: [RecipeIntegration] = [],
        fits: [RecipeFit] = [],
        bandAssignment: RecipeBandAssignment? = nil,
        quantifications: [RecipeQuantification] = [],
        grouping: RecipeGrouping? = nil,
        librarySearch: RecipeLibrarySearch? = nil
    ) {
        self.peaks = peaks
        self.integrations = integrations
        self.fits = fits
        self.bandAssignment = bandAssignment
        self.quantifications = quantifications
        self.grouping = grouping?.isEmpty == true ? nil : grouping
        self.librarySearch = librarySearch
    }

    private enum CodingKeys: String, CodingKey {
        case peaks, integrations, fits, bandAssignment, quantifications, grouping, librarySearch
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        peaks = try c.decodeIfPresent(RecipePeakSettings.self, forKey: .peaks)
        integrations = try c.decode([RecipeIntegration].self, forKey: .integrations)
        // Recipes saved before these stages existed have neither.
        fits = try c.decodeIfPresent([RecipeFit].self, forKey: .fits) ?? []
        bandAssignment = try c.decodeIfPresent(RecipeBandAssignment.self, forKey: .bandAssignment)
        quantifications = try c.decodeIfPresent([RecipeQuantification].self, forKey: .quantifications) ?? []
        grouping = try c.decodeIfPresent(RecipeGrouping.self, forKey: .grouping)
        librarySearch = try c.decodeIfPresent(RecipeLibrarySearch.self, forKey: .librarySearch)
    }

    /// Leaves out stages that are not used, so a recipe without them is written
    /// exactly as before they existed.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(peaks, forKey: .peaks)
        try c.encode(integrations, forKey: .integrations)
        if !fits.isEmpty { try c.encode(fits, forKey: .fits) }
        try c.encodeIfPresent(bandAssignment, forKey: .bandAssignment)
        if !quantifications.isEmpty { try c.encode(quantifications, forKey: .quantifications) }
        if let grouping, !grouping.isEmpty { try c.encode(grouping, forKey: .grouping) }
        try c.encodeIfPresent(librarySearch, forKey: .librarySearch)
    }
}

public struct RecipePeakSettings: Sendable, Hashable, Codable {
    public var direction: PeakDirection?
    /// Smallest prominence as a percentage of the spectrum's y span, so one value
    /// suits absorbance and %T alike.
    public var prominencePercent: Double
    /// Of two peaks closer than this, in x units, only the taller is kept. On eV and THz axes it
    /// is read in cm⁻¹, and on keV axes in eV (``XUnit/peakDistance(fromSetting:)``).
    public var minimumDistance: Double

    public init(direction: PeakDirection? = nil, prominencePercent: Double = 5, minimumDistance: Double = 8) {
        self.direction = direction
        self.prominencePercent = prominencePercent
        self.minimumDistance = minimumDistance
    }
}

public struct RecipeIntegration: Sendable, Hashable, Codable, Identifiable {
    public let id: UUID
    public var name: String
    public var range: ClosedRange<Double>
    public var baseline: IntegrationBaseline
    /// The x unit ``range`` is expressed in, or nil for legacy integrations whose
    /// range is read directly in each processed spectrum's x unit (schema 10).
    public var xUnit: XUnit?

    public init(
        id: UUID = UUID(),
        name: String,
        range: ClosedRange<Double>,
        baseline: IntegrationBaseline = .linear,
        xUnit: XUnit? = nil
    ) {
        self.id = id
        self.name = name
        self.range = range
        self.baseline = baseline
        self.xUnit = xUnit
    }
}

extension ProcessingParameters {
    /// The spectra a recipe keeps copies of for this step, by entry id: arithmetic and
    /// merge operands, MSC's references, reference-correction reference and dark
    /// spectra, the grid Resample copies and a sensitivity correction's curve. Empty
    /// for every other step; Align against a reference spectrum is not captured yet.
    public var recipeOperandEntryIDs: [UUID] {
        switch self {
        case .arithmetic, .merge, .msc, .resample, .referenceCorrection, .sensitivityCorrection: operandEntryIDs
        default: []
        }
    }

    /// Whether the step cannot run without another spectrum: arithmetic, merge, MSC,
    /// reference correction, sensitivity correction and Resample onto another
    /// spectrum's grid. Such a step naming none fails every run, so a recipe leaves it out.
    public var needsRecipeReference: Bool {
        switch self {
        case .arithmetic, .merge, .msc, .referenceCorrection, .sensitivityCorrection: true
        case let .resample(p): p.grid == .entry
        default: false
        }
    }
}

extension ProcessingParameters {
    /// The oldest recipe snapshot schema whose builds know this step as it is set.
    /// Steps a build does not know make it fail while decoding, so a recipe holding
    /// one is stamped with at least this schema (``RecipeSnapshot/requiredSchemaVersion(steps:analysis:references:)``)
    /// and older builds refuse that version instead.
    public var recipeSchemaVersion: Int {
        switch self {
        // Builds before schema 12 refuse parametersVersion 2 on referenceCorrection.
        case let .referenceCorrection(p) where p.formatVersion > 1:
            12
        // Builds before schema 11 refuse parametersVersion 2 on arithmetic, merge,
        // detrend and baseline-selective smoothing.
        case let .arithmetic(p) where p.formatVersion > 1:
            11
        case let .merge(p) where p.formatVersion > 1:
            11
        case let .detrend(p) where p.formatVersion > 1:
            11
        case let .smoothBaselineSelective(p) where p.formatVersion > 1:
            11
        case .snv, .msc, .detrend, .resample, .removeSpikes, .removePeak,
             .ramanShift, .pixelCalibration, .referenceCorrection:
            4
        // Builds before schema 4 decode a scattering baseline but cannot run it.
        case .baselineScattering:
            4
        // Builds before schema 4 refuse orders 3 and 4 as invalid.
        case let .derivative(p) where p.order > 2:
            4
        // Builds before schema 6 refuse normalize parameters version 2.
        case let .normalize(p) where p.formatVersion > 1:
            6
        // Builds before schema 7 know neither kind, and refuse scale-and-shift
        // parameters version 2 (the x stretch).
        case .smoothBaselineSelective, .sensitivityCorrection:
            7
        case let .scaleShift(p) where p.formatVersion > 1:
            7
        default:
            1
        }
    }
}
