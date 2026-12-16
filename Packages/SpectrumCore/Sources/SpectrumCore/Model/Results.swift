import Foundation

// Results computed from a processed spectrum. These are storage shells: the
// Analysis and Fitting modules fill them in. Each records the effective revision it
// came from (the entry's history revision plus those of the Combine operands it
// uses) so the app can mark it stale when any of those histories change.

/// Peaks picked on one spectrum.
public struct PeakList: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    public var entryID: UUID
    public var historyRevision: Int
    /// The `EffectiveRevision.operandRevisions` the peaks were computed from. nil in
    /// files saved before operands were tracked, and when the entry had no operands.
    public var operandRevisions: [UUID: Int]?
    /// The `EffectiveRevision.fingerprint` the result was computed from. nil in files
    /// saved before fingerprints were recorded; those compare by revisions alone.
    public var inputFingerprint: String?
    public var peaks: [Peak]
    /// Units of the processed spectrum the result was computed on: `position`, `range`
    /// and fitted values are in these. nil in files saved before units were recorded
    /// (older SpectrumKit versions); readers then fall back to the spectrum's current
    /// processed units, which are right only while the result is up to date.
    public var xUnit: XUnit?
    public var yUnit: YUnit?
    public var date: Date

    public struct Peak: Sendable, Hashable, Codable {
        /// x position, in the spectrum's x unit.
        public var position: Double
        public var height: Double
        public var fwhm: Double?
        public var area: Double?

        public init(position: Double, height: Double, fwhm: Double? = nil, area: Double? = nil) {
            self.position = position
            self.height = height
            self.fwhm = fwhm
            self.area = area
        }
    }

    public init(
        id: UUID = UUID(),
        entryID: UUID,
        historyRevision: Int,
        operandRevisions: [UUID: Int] = [:],
        peaks: [Peak],
        xUnit: XUnit? = nil,
        yUnit: YUnit? = nil,
        date: Date = Date()
    ) {
        self.id = id
        self.entryID = entryID
        self.historyRevision = historyRevision
        self.operandRevisions = operandRevisions.isEmpty ? nil : operandRevisions
        self.peaks = peaks
        self.xUnit = xUnit
        self.yUnit = yUnit
        self.date = date
    }

    /// Peaks computed from `entryID` at `revision` (`Project.effectiveRevision(of:)`).
    public init(
        id: UUID = UUID(), entryID: UUID, revision: EffectiveRevision, peaks: [Peak],
        xUnit: XUnit? = nil, yUnit: YUnit? = nil, date: Date = Date()
    ) {
        self.init(id: id, entryID: entryID, historyRevision: revision.historyRevision, peaks: peaks, xUnit: xUnit, yUnit: yUnit, date: date)
        effectiveRevision = revision
    }

    /// The effective revision the peaks were computed from.
    public var effectiveRevision: EffectiveRevision {
        get {
            EffectiveRevision(
                historyRevision: historyRevision, operandRevisions: operandRevisions ?? [:], fingerprint: inputFingerprint
            )
        }
        set {
            historyRevision = newValue.historyRevision
            operandRevisions = newValue.operandRevisions.isEmpty ? nil : newValue.operandRevisions
            inputFingerprint = newValue.fingerprint
        }
    }

    /// Stale when the entry is gone or its effective revision (own history and
    /// Combine operands) no longer matches the one the peaks came from.
    public func isStale(in project: Project) -> Bool {
        isStale(in: project.dependencies)
    }

    /// `isStale(in:)` with dependencies built once, for checking many results.
    public func isStale(in dependencies: EntryDependencies) -> Bool {
        !effectiveRevision.matches(dependencies.effectiveRevision(of: entryID))
    }

    /// Compares the entry's own history revision only, ignoring Combine operands.
    /// Prefer `isStale(in:)`.
    public func isStale(for entry: SpectrumEntry) -> Bool {
        entry.id != entryID || entry.historyRevision != historyRevision
    }
}

/// A peak fit over one x range of one spectrum.
public struct FitResult: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    public var entryID: UUID
    public var historyRevision: Int
    /// The `EffectiveRevision.operandRevisions` the fit was computed from. nil in
    /// files saved before operands were tracked, and when the entry had no operands.
    public var operandRevisions: [UUID: Int]?
    /// The `EffectiveRevision.fingerprint` the result was computed from. nil in files
    /// saved before fingerprints were recorded; those compare by revisions alone.
    public var inputFingerprint: String?
    public var range: ClosedRange<Double>
    public var components: [FitComponent]
    /// Data minus model at each point in `range`.
    public var residual: [Double]
    public var rSquared: Double?
    /// The background fitted with the components, if any. Missing in projects saved
    /// before it was stored, which then read as no baseline.
    public var baseline: FitBaselineResult?
    /// Units of the processed spectrum the result was computed on: `position`, `range`
    /// and fitted values are in these. nil in files saved before units were recorded
    /// (older SpectrumKit versions); readers then fall back to the spectrum's current
    /// processed units, which are right only while the result is up to date.
    public var xUnit: XUnit?
    public var yUnit: YUnit?
    public var date: Date
    /// What the solver did: termination, iterations, warnings, standard errors and
    /// bound hits (`FitDiagnostics.swift`). nil for a fit saved before diagnostics
    /// were recorded, which reads as ``diagnosticsUnavailableMessage``; never
    /// regenerated. Left out of the file when nil, so older projects save unchanged.
    public var diagnostics: FitDiagnostics?

    public init(
        id: UUID = UUID(),
        entryID: UUID,
        historyRevision: Int,
        operandRevisions: [UUID: Int] = [:],
        range: ClosedRange<Double>,
        components: [FitComponent],
        residual: [Double] = [],
        rSquared: Double? = nil,
        baseline: FitBaselineResult? = nil,
        xUnit: XUnit? = nil,
        yUnit: YUnit? = nil,
        date: Date = Date(),
        diagnostics: FitDiagnostics? = nil
    ) {
        self.id = id
        self.entryID = entryID
        self.historyRevision = historyRevision
        self.operandRevisions = operandRevisions.isEmpty ? nil : operandRevisions
        self.diagnostics = diagnostics
        self.range = range
        self.components = components
        self.residual = residual
        self.rSquared = rSquared
        self.baseline = baseline
        self.xUnit = xUnit
        self.yUnit = yUnit
        self.date = date
    }

    /// The effective revision the fit was computed from.
    public var effectiveRevision: EffectiveRevision {
        get {
            EffectiveRevision(
                historyRevision: historyRevision, operandRevisions: operandRevisions ?? [:], fingerprint: inputFingerprint
            )
        }
        set {
            historyRevision = newValue.historyRevision
            operandRevisions = newValue.operandRevisions.isEmpty ? nil : newValue.operandRevisions
            inputFingerprint = newValue.fingerprint
        }
    }

    /// Stale when the entry is gone or its effective revision (own history and
    /// Combine operands) no longer matches the one the fit came from.
    public func isStale(in project: Project) -> Bool {
        isStale(in: project.dependencies)
    }

    /// `isStale(in:)` with dependencies built once, for checking many results.
    public func isStale(in dependencies: EntryDependencies) -> Bool {
        !effectiveRevision.matches(dependencies.effectiveRevision(of: entryID))
    }

    /// Compares the entry's own history revision only, ignoring Combine operands.
    /// Prefer `isStale(in:)`.
    public func isStale(for entry: SpectrumEntry) -> Bool {
        entry.id != entryID || entry.historyRevision != historyRevision
    }
}

/// One peak in a fit.
public struct FitComponent: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    public var model: PeakModel
    /// Parameter values by name, in the units of the spectrum.
    public var values: [FitParameter: Double]
    /// Parameters the fitter must not change.
    public var locked: Set<FitParameter>
    /// Limits on fitted parameters. An edge may be infinite for a one-sided bound;
    /// it is stored as a missing edge (see `PersistedFitBound`).
    public var bounds: [FitParameter: ClosedRange<Double>]
    /// Parameters that follow another component's value instead of being fitted
    /// (for example a shared FWHM, or a center at a fixed offset).
    public var ties: [FitParameter: FitTie]

    public init(
        id: UUID = UUID(),
        model: PeakModel,
        values: [FitParameter: Double],
        locked: Set<FitParameter> = [],
        bounds: [FitParameter: ClosedRange<Double>] = [:],
        ties: [FitParameter: FitTie] = [:]
    ) {
        self.id = id
        self.model = model
        self.values = values
        self.locked = locked
        self.bounds = bounds
        self.ties = ties
    }

    private enum CodingKeys: String, CodingKey {
        case id, model, values, locked, bounds, ties
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        model = try c.decode(PeakModel.self, forKey: .model)
        values = try c.decode([FitParameter: Double].self, forKey: .values)
        locked = try c.decode(Set<FitParameter>.self, forKey: .locked)
        bounds = try c.decode([FitParameter: PersistedFitBound].self, forKey: .bounds).mapValues(\.range)
        // Projects saved before ties existed have none.
        ties = try c.decodeIfPresent([FitParameter: FitTie].self, forKey: .ties) ?? [:]
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(model, forKey: .model)
        try c.encode(values, forKey: .values)
        // A Set's order changes from launch to launch; sorted, an unchanged project
        // saves the same bytes.
        try c.encode(locked.sorted { $0.rawValue < $1.rawValue }, forKey: .locked)
        // A one-sided bound has an infinite edge, which JSON cannot hold as a number.
        try c.encode(bounds.mapValues(PersistedFitBound.init), forKey: .bounds)
        try c.encode(ties, forKey: .ties)
    }
}

/// One parameter of a component held at `scale · source + offset`, where `source`
/// is the same parameter of another component. The tied value is not fitted; the
/// source is, and moves both.
///
/// - Shared FWHM: scale 1, offset 0.
/// - Center at a fixed distance: scale 1, offset = the distance.
/// - Height in a fixed ratio: scale = the ratio, offset 0.
public struct FitTie: Sendable, Hashable, Codable {
    public var sourceID: UUID
    public var scale: Double
    public var offset: Double

    public init(sourceID: UUID, scale: Double = 1, offset: Double = 0) {
        self.sourceID = sourceID
        self.scale = scale
        self.offset = offset
    }

    public func value(fromSource source: Double) -> Double {
        scale * source + offset
    }
}

public enum PeakModel: String, Sendable, Hashable, Codable, CaseIterable {
    case gaussian
    case lorentzian
    case pseudoVoigt
}

public enum FitParameter: String, Sendable, Hashable, Codable, CaseIterable, CodingKeyRepresentable {
    case center
    case height
    /// Full width at half maximum.
    case fwhm
    /// Lorentzian fraction of a pseudo-Voigt, 0 to 1.
    case mixing
}

// MARK: - Assignments and structures

/// A tentative functional-group label on a band.
public struct BandAssignment: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    /// The spectrum the band was found in; nil for a label on the plot as a whole.
    public var entryID: UUID?
    public var location: BandLocation
    public var groupName: String
    /// Band rule that produced it; nil when the user added it by hand.
    public var ruleID: String?
    public var markerSetID: UUID?
    /// 0 to 1.
    public var confidence: Double?
    public var supportingBands: [BandLocation]
    /// User edits win over regenerated results: a rerun of the rules keeps this one.
    public var isUserEdited: Bool

    public init(
        id: UUID = UUID(),
        entryID: UUID? = nil,
        location: BandLocation,
        groupName: String,
        ruleID: String? = nil,
        markerSetID: UUID? = nil,
        confidence: Double? = nil,
        supportingBands: [BandLocation] = [],
        isUserEdited: Bool = false
    ) {
        self.id = id
        self.entryID = entryID
        self.location = location
        self.groupName = groupName
        self.ruleID = ruleID
        self.markerSetID = markerSetID
        self.confidence = confidence
        self.supportingBands = supportingBands
        self.isUserEdited = isUserEdited
    }
}

/// A band at one position or over a range, in cm⁻¹.
public enum BandLocation: Sendable, Hashable, Codable {
    case position(Double)
    case range(ClosedRange<Double>)
}

/// A chemical structure shown with the spectrum (D18).
public struct StructureEntry: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    public var name: String
    public var smiles: String
    public var source: Source
    /// Which band assignments highlight which part of the structure.
    public var groupLinks: [GroupLink] {
        didSet {
            if !groupLinks.isEmpty { usesExplicitGroupLinks = true }
        }
    }
    /// True once ``groupLinks`` has been set explicitly (for example by relinking
    /// or unlinking), so an empty ``groupLinks`` means "no groups highlighted"
    /// instead of falling back to automatic catalog-rule highlighting.
    public internal(set) var usesExplicitGroupLinks: Bool
    /// Where the user pinned the drawing on the plot, in data coordinates; nil
    /// means it is not pinned.
    public var pinnedPosition: PlotPoint?
    /// Optional y unit in which ``pinnedPosition`` was recorded; nil for legacy projects.
    public var pinnedPositionYUnit: YUnit?
    /// The thumbnail's size and minimized state once the user changed them; nil
    /// while automatic. Use ``cardState``.
    public var card: PlotCardState?

    public enum Source: Sendable, Hashable, Codable {
        case referenceMatch(referenceID: UUID)
        case pasted
        case molFile(fileName: String)
    }

    public struct GroupLink: Sendable, Hashable, Codable {
        public var groupName: String
        public var assignmentIDs: [UUID]

        public init(groupName: String, assignmentIDs: [UUID]) {
            self.groupName = groupName
            self.assignmentIDs = assignmentIDs
        }
    }

    public init(
        id: UUID = UUID(),
        name: String,
        smiles: String,
        source: Source,
        groupLinks: [GroupLink] = [],
        usesExplicitGroupLinks: Bool? = nil,
        pinnedPosition: PlotPoint? = nil,
        pinnedPositionYUnit: YUnit? = nil,
        card: PlotCardState? = nil
    ) {
        self.card = card
        self.id = id
        self.name = name
        self.smiles = smiles
        self.source = source
        self.groupLinks = groupLinks
        self.usesExplicitGroupLinks = (usesExplicitGroupLinks ?? false) || !groupLinks.isEmpty
        self.pinnedPosition = pinnedPosition
        self.pinnedPositionYUnit = pinnedPosition != nil ? pinnedPositionYUnit : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, smiles, source, groupLinks, usesExplicitGroupLinks, pinnedPosition, pinnedPositionYUnit, card
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        smiles = try c.decode(String.self, forKey: .smiles)
        source = try c.decode(Source.self, forKey: .source)
        let links = try c.decode([GroupLink].self, forKey: .groupLinks)
        groupLinks = links
        let explicit = try c.decodeIfPresent(Bool.self, forKey: .usesExplicitGroupLinks)
        usesExplicitGroupLinks = (explicit ?? false) || !links.isEmpty
        pinnedPosition = try c.decodeIfPresent(PlotPoint.self, forKey: .pinnedPosition)
        pinnedPositionYUnit = pinnedPosition != nil ? try c.decodeIfPresent(YUnit.self, forKey: .pinnedPositionYUnit) : nil
        card = try c.decodeIfPresent(PlotCardState.self, forKey: .card)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(smiles, forKey: .smiles)
        try c.encode(source, forKey: .source)
        try c.encode(groupLinks, forKey: .groupLinks)
        // Omit the flag unless it distinguishes an explicitly empty link list from
        // automatic mode, so older projects save unchanged.
        if usesExplicitGroupLinks && groupLinks.isEmpty {
            try c.encode(true, forKey: .usesExplicitGroupLinks)
        }
        try c.encodeIfPresent(pinnedPosition, forKey: .pinnedPosition)
        if pinnedPosition != nil {
            try c.encodeIfPresent(pinnedPositionYUnit, forKey: .pinnedPositionYUnit)
        }
        try c.encodeIfPresent(card, forKey: .card)
    }
}

public struct PlotPoint: Sendable, Hashable, Codable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}
