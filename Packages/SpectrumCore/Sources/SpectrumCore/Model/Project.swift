import Foundation

/// Everything in one project document (D16).
///
/// `project.json` holds all of this except `originals`, which are written as
/// separate files (see `ProjectArchive`). Processed arrays are never stored; they
/// are rebuilt by replaying each entry's history.
public struct Project: Sendable, Hashable, Codable {
    /// The `project.json` layout this app writes. Bump it when the layout changes
    /// that an older writer cannot preserve, even when its decoder ignores the new
    /// keys. Version 2 protects annotations, styles and other post-v1 additions
    /// from silent loss when a format-1 app opens and saves the project. Version 3
    /// also protects editable fit drafts from format-2 writers. Version 4 protects
    /// labelling and view control (legend text, display offsets, markers, plot
    /// style, axis lock) from format-3 writers. Version 5 protects format-2
    /// quantification preprocessing contracts (`stepAlgorithmVersions`) from
    /// format-4 writers. This is the newest version read.
    public static let currentFormatVersion = 5

    /// The version a save writes when it holds nothing newer: a project that never
    /// uses a format-4 or format-5 field stays byte-identical to a format-3 save, so a
    /// format-3 app keeps opening it.
    public static let baseWriteFormatVersion = 3

    /// The version `encode(to:)` writes: `formatVersion`, at most
    /// ``baseWriteFormatVersion``, raised to the oldest version that can hold
    /// everything present.
    var writtenFormatVersion: Int {
        // Never relabel a project marked newer; `ProjectArchive` refuses to save it.
        guard formatVersion <= Self.currentFormatVersion else { return formatVersion }
        var version = min(formatVersion, Self.baseWriteFormatVersion)
        if !fitDrafts.isEmpty || viewSettings.analysisTools != nil { version = max(version, 3) }
        if viewSettings.hasFormat4State || entries.contains(where: \.hasFormat4State) || !(identifications ?? []).isEmpty { version = max(version, 4) }
        if quantMethods.contains(where: { $0.preprocessing?.requiresFormat2 == true }) { version = max(version, 5) }
        return version
    }

    public var formatVersion: Int
    public var entries: [SpectrumEntry]
    public var sourceFiles: [SourceFile]
    public var folders: [ProjectFolder]
    public var markerSets: [MarkerSet]
    public var peakLists: [PeakList]
    public var fitResults: [FitResult]
    /// Unfinished fit inputs, independent of the last completed result.
    public var fitDrafts: [FitDraft]
    public var assignments: [BandAssignment]
    public var structures: [StructureEntry]
    /// Reference spectra from the user's library that this project compared
    /// against, so results can be explained later.
    public var referencesUsed: [ReferenceUse]
    /// Saved quantification methods, every version kept so old results stay
    /// explainable (see `Project+Quantification.swift`).
    public var quantMethods: [QuantMethod]
    /// Window state such as the zoomed plot range (`PlotSavedView`), written along
    /// with other edits rather than on its own.
    public var viewSettings: ViewSettings
    /// Text notes on the plot (`TextAnnotation`). Left out of the file when empty.
    public var annotations: [TextAnnotation] = []
    /// Saved library searches (format 4); nil when there are none. Add and remove
    /// through `addIdentification` and `removeIdentification`, which keep an empty
    /// list nil so the project saves as format 3 again.
    public var identifications: [IdentificationRecord]?
    /// Original file bytes by `SourceFile.id`. Not part of `project.json`.
    public var originals: [UUID: Data]

    public init(
        entries: [SpectrumEntry] = [],
        sourceFiles: [SourceFile] = [],
        folders: [ProjectFolder] = [],
        markerSets: [MarkerSet] = MarkerSet.defaults,
        peakLists: [PeakList] = [],
        fitResults: [FitResult] = [],
        fitDrafts: [FitDraft] = [],
        assignments: [BandAssignment] = [],
        structures: [StructureEntry] = [],
        referencesUsed: [ReferenceUse] = [],
        quantMethods: [QuantMethod] = [],
        viewSettings: ViewSettings = ViewSettings(),
        originals: [UUID: Data] = [:]
    ) {
        self.formatVersion = Self.currentFormatVersion
        self.entries = entries
        self.sourceFiles = sourceFiles
        self.folders = folders
        self.markerSets = markerSets
        self.peakLists = peakLists
        self.fitResults = fitResults
        self.fitDrafts = fitDrafts
        self.assignments = assignments
        self.structures = structures
        self.referencesUsed = referencesUsed
        self.quantMethods = quantMethods
        self.viewSettings = viewSettings
        self.originals = originals
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, entries, sourceFiles, folders, markerSets, peakLists
        case fitResults, fitDrafts, assignments, structures, referencesUsed, quantMethods, viewSettings
        case annotations, seriesPaletteCount, identifications
    }

    /// Series hues before the seven-color palette. Files without
    /// `seriesPaletteCount` were written with this many.
    static let legacySeriesPaletteCount = 5

    /// Missing lists retain the defaults needed to read historical format-1 files.
    /// New writes use the current format; readers must never silently downgrade it.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try c.decode(Int.self, forKey: .formatVersion)
        guard formatVersion <= Self.currentFormatVersion else {
            throw ProjectArchiveError.newerFormatVersion(found: formatVersion, supported: Self.currentFormatVersion)
        }
        guard formatVersion >= 1 else { throw ProjectArchiveError.invalidFormatVersion(formatVersion) }
        entries = try c.decodeIfPresent([SpectrumEntry].self, forKey: .entries) ?? []
        sourceFiles = try c.decodeIfPresent([SourceFile].self, forKey: .sourceFiles) ?? []
        folders = try c.decodeIfPresent([ProjectFolder].self, forKey: .folders) ?? []
        markerSets = try c.decodeIfPresent([MarkerSet].self, forKey: .markerSets) ?? MarkerSet.defaults
        peakLists = try c.decodeIfPresent([PeakList].self, forKey: .peakLists) ?? []
        fitResults = try c.decodeIfPresent([FitResult].self, forKey: .fitResults) ?? []
        fitDrafts = try c.decodeIfPresent([FitDraft].self, forKey: .fitDrafts) ?? []
        assignments = try c.decodeIfPresent([BandAssignment].self, forKey: .assignments) ?? []
        structures = try c.decodeIfPresent([StructureEntry].self, forKey: .structures) ?? []
        referencesUsed = try c.decodeIfPresent([ReferenceUse].self, forKey: .referencesUsed) ?? []
        quantMethods = try c.decodeIfPresent([QuantMethod].self, forKey: .quantMethods) ?? []
        viewSettings = try c.decodeIfPresent(ViewSettings.self, forKey: .viewSettings) ?? ViewSettings()
        viewSettings.normalizeFormat4State()
        annotations = try c.decodeIfPresent([TextAnnotation].self, forKey: .annotations) ?? []
        identifications = try c.decodeIfPresent([IdentificationRecord].self, forKey: .identifications).flatMap { $0.isEmpty ? nil : $0 }
        originals = [:]
        let paletteCount = try c.decodeIfPresent(Int.self, forKey: .seriesPaletteCount) ?? Self.legacySeriesPaletteCount
        migrateSeriesColors(from: paletteCount)
        // The file holds the first view at the top level; open on the active one.
        normalizePlotViewsAfterReading()
    }

    /// Keeps the look of a file written with an older, smaller palette. With five
    /// hues the sixth spectrum on reused `Series1`–`Series5` and was told apart by a
    /// dash for its band of five; with seven hues the sixth and seventh would draw
    /// exactly like the first two. So a series-colored entry with no dash of its own
    /// gets the nearest `LineDash` to its old band's dash (dashed, then dotted),
    /// whatever its color and whether or not earlier entries were deleted since.
    /// Past fifteen spectra the bands' place-based dashes take over.
    mutating func migrateSeriesColors(from paletteCount: Int) {
        guard paletteCount > 0, paletteCount < ColorReference.seriesPaletteCount else { return }
        let bandDashes: [LineDash] = [.dashed, .dotted]
        for index in entries.indices where index >= paletteCount {
            let band = index / paletteCount - 1
            guard band < bandDashes.count, entries[index].color.seriesSlot != nil, entries[index].lineDash == nil else { continue }
            entries[index].lineDash = bandDashes[band]
        }
    }

    public func encode(to encoder: any Encoder) throws {
        // With several views the file's top-level fields hold the first view
        // (`Project+Views`); the version is judged on the project as it is.
        let version = writtenFormatVersion
        guard viewSettings.views == nil else {
            try storedViewForm.encodeFields(to: encoder, version: version)
            return
        }
        try encodeFields(to: encoder, version: version)
    }

    private func encodeFields(to encoder: any Encoder, version: Int) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .formatVersion)
        try c.encode(ColorReference.seriesPaletteCount, forKey: .seriesPaletteCount)
        try c.encode(entries, forKey: .entries)
        try c.encode(sourceFiles, forKey: .sourceFiles)
        try c.encode(folders, forKey: .folders)
        try c.encode(markerSets, forKey: .markerSets)
        try c.encode(peakLists, forKey: .peakLists)
        try c.encode(fitResults, forKey: .fitResults)
        if !fitDrafts.isEmpty { try c.encode(fitDrafts, forKey: .fitDrafts) }
        try c.encode(assignments, forKey: .assignments)
        try c.encode(structures, forKey: .structures)
        try c.encode(referencesUsed, forKey: .referencesUsed)
        // Left out when empty so projects without quantification stay byte-identical.
        if !quantMethods.isEmpty { try c.encode(quantMethods, forKey: .quantMethods) }
        try c.encode(viewSettings, forKey: .viewSettings)
        // Left out when empty so projects without notes stay byte-identical.
        if !annotations.isEmpty { try c.encode(annotations, forKey: .annotations) }
        // Left out when empty so a project without them stays a format-3 file.
        if let identifications, !identifications.isEmpty { try c.encode(identifications, forKey: .identifications) }
    }

    // MARK: Convenience

    public func entry(id: UUID) -> SpectrumEntry? {
        entries.first { $0.id == id }
    }

    /// Adds a decoded spectrum with the file it came from. The entry gets the next
    /// series color.
    @discardableResult
    public mutating func addImported(
        _ spectrum: Spectrum,
        from sourceFile: SourceFile,
        originalBytes: Data,
        folderID: UUID? = nil
    ) -> SpectrumEntry {
        if !sourceFiles.contains(where: { $0.id == sourceFile.id }) {
            sourceFiles.append(sourceFile)
        }
        originals[sourceFile.id] = originalBytes
        let entry = SpectrumEntry(
            spectrum: spectrum,
            origin: .imported(sourceFileID: sourceFile.id),
            folderID: folderID,
            color: .series(entries.count)
        )
        entries.append(entry)
        return entry
    }
}

/// A sidebar folder. Folders nest at most two levels (docs/design/components.md).
public struct ProjectFolder: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    public var name: String
    /// nil for a top-level folder.
    public var parentID: UUID?

    public init(id: UUID = UUID(), name: String, parentID: UUID? = nil) {
        self.id = id
        self.name = name
        self.parentID = parentID
    }
}

/// A reference spectrum from the user's library that the project used.
public struct ReferenceUse: Sendable, Hashable, Codable {
    public var referenceID: UUID
    /// Hash of the reference's data when it was used, to notice later edits.
    public var contentHash: String

    public init(referenceID: UUID, contentHash: String) {
        self.referenceID = referenceID
        self.contentHash = contentHash
    }
}

/// How the project's plot was last shown. Per-user tool bar layouts are not here;
/// they live in the user's settings (docs/data-model.md).
public struct ViewSettings: Sendable, Hashable, Codable {
    public enum PlotMode: String, Sendable, Hashable, Codable, CaseIterable {
        case overlay, stacked, offset
        /// Spread along x and y, back to front (format 4; `WaterfallLayout`).
        case waterfall
    }

    public var plotMode: PlotMode
    /// The Waterfall layout's steps and fill (format 4); nil is the defaults. Kept
    /// while another layout is on, so switching back finds them. Set through
    /// ``resolvedWaterfall``.
    public var waterfall: WaterfallOptions? {
        didSet { if waterfall != waterfall?.storable { waterfall = waterfall?.storable } }
    }
    /// Draw the x axis high to low. nil follows the unit's convention
    /// (`XUnit.isConventionallyReversed`).
    public var xAxisReversed: Bool?
    /// Visible x range; nil means fit all data. In ``visibleRangeXUnit`` when that is
    /// set, else in the plot's x unit. The app does not write it on every zoom: it is
    /// stored along with the next undoable edit or when the window closes, and
    /// restored on opening (`PlotSavedView`). A zoom with no later edit is not saved.
    public var visibleXRange: ClosedRange<Double>?
    /// Visible y range, in ``visibleRangeYUnit``; nil fits y to the data in the
    /// visible x range. Ignored without ``visibleXRange``.
    public var visibleYRange: ClosedRange<Double>?
    /// The x unit ``visibleXRange`` is in. nil in files that did not record it.
    public var visibleRangeXUnit: XUnit?
    /// The y unit ``visibleYRange`` is in. nil in files that did not record it.
    public var visibleRangeYUnit: YUnit?
    /// The arrangement ``visibleYRange`` was seen in: an Offset view's y range spans
    /// the stepped traces, so it does not suit Overlay. nil in files that did not
    /// record it.
    public var visibleRangeArrangement: PlotArrangement?
    public var showsGrid: Bool
    public var showsBandLane: Bool
    public var showsBandShading: Bool
    public var showsStructures: Bool
    public var selectedEntryIDs: [UUID]
    /// The plot's shape on screen; nil (and files from before 2026-10-11) is
    /// ``PlotShape/default``, locked at 3:2. Use ``resolvedPlotShape``.
    public var plotShape: PlotShape?
    /// Explicit measurement-range and cursor edits, absent in historical files.
    public var analysisTools: AnalysisToolState?
    /// Cards over the plot the user moved, resized or minimized, by `PlotCardID`;
    /// nil while every card is automatic. Use ``card(_:)`` and ``setCard(_:_:)``.
    public var plotCards: [String: PlotCardState]?
    /// Plot title, axis titles, grid, background and fonts (format 4); nil while
    /// every one is at its default. Edit through `Project.editPlotStyle`.
    /// A style left at every default is stored as nil, so it writes nothing.
    public var plotStyle: PlotStyleSettings? {
        didSet { if plotStyle != plotStyle?.storable { plotStyle = plotStyle?.storable } }
    }
    /// Axis ranges the person locked (format 4); nil while unlocked. Set through
    /// `Project.setAxisLock`. A lock with no usable range is stored as nil.
    public var axisLock: AxisLock? {
        didSet { if axisLock != axisLock?.storable { axisLock = axisLock?.storable } }
    }
    /// Band groups (`BandRule.id`) whose highlights the plot and figures leave out
    /// (format 4), sorted; nil while none is hidden. Use ``bandHighlights``.
    public var hiddenBandGroupIDs: [String]?
    /// Every band highlight is hidden at once (format 4); nil while they are shown.
    /// The per-group choice in ``hiddenBandGroupIDs`` is kept. Use ``bandHighlights``.
    public var hidesBandHighlights: Bool?
    /// The window's plot views (in-window tabs, format 4) while there are two or
    /// more; nil while the project has one view, which is these settings and the
    /// entries' visibility and display offsets. The active view's state is always
    /// those top-level fields (its slot here holds only its id and name); in the
    /// file they hold the first view instead. Edit through `Project+Views`.
    public var views: [PlotViewSpec]?
    /// The view on screen, one of ``views``; nil while there are none.
    public var activeViewID: UUID?

    /// Whether these settings hold anything only format 4 can store.
    var hasFormat4State: Bool {
        (plotStyle.map { !$0.isEmpty } ?? false) || (axisLock.map { !$0.isEmpty } ?? false)
            || bandHighlights != .allShown || views != nil || plotMode == .waterfall || waterfall != nil
            // A zoom saved in Waterfall names a layout format-3 readers do not know.
            || visibleRangeArrangement == .waterfall
    }

    /// The Waterfall options, with nil read as the defaults.
    public var resolvedWaterfall: WaterfallOptions {
        get { waterfall ?? .default }
        set { waterfall = newValue }
    }

    /// The plot's shape on screen, with nil read as the default.
    public var resolvedPlotShape: PlotShape {
        get { plotShape ?? .default }
        set { plotShape = newValue }
    }

    public init(
        plotMode: PlotMode = .overlay,
        xAxisReversed: Bool? = nil,
        visibleXRange: ClosedRange<Double>? = nil,
        showsGrid: Bool = true,
        showsBandLane: Bool = true,
        showsBandShading: Bool = true,
        showsStructures: Bool = false,
        selectedEntryIDs: [UUID] = [],
        visibleYRange: ClosedRange<Double>? = nil,
        visibleRangeXUnit: XUnit? = nil,
        visibleRangeYUnit: YUnit? = nil,
        visibleRangeArrangement: PlotArrangement? = nil,
        plotShape: PlotShape? = nil,
        analysisTools: AnalysisToolState? = nil,
        plotCards: [String: PlotCardState]? = nil,
        plotStyle: PlotStyleSettings? = nil,
        axisLock: AxisLock? = nil,
        bandHighlights: BandHighlightVisibility = .allShown
    ) {
        self.plotMode = plotMode
        self.xAxisReversed = xAxisReversed
        self.visibleXRange = visibleXRange
        self.visibleYRange = visibleYRange
        self.visibleRangeXUnit = visibleRangeXUnit
        self.visibleRangeYUnit = visibleRangeYUnit
        self.visibleRangeArrangement = visibleRangeArrangement
        self.showsGrid = showsGrid
        self.showsBandLane = showsBandLane
        self.showsBandShading = showsBandShading
        self.showsStructures = showsStructures
        self.selectedEntryIDs = selectedEntryIDs
        self.plotShape = plotShape
        self.analysisTools = analysisTools
        self.plotCards = plotCards
        // Observers do not run in an initializer, so normalise here as they would.
        self.plotStyle = plotStyle?.storable
        self.axisLock = axisLock?.storable
        self.bandHighlights = bandHighlights
    }

    /// Brings a read plot style to the form an edit stores (`PlotStyleSettings.storable`)
    /// and an empty axis lock to nil, since synthesized decoding skips the observers.
    mutating func normalizeFormat4State() {
        plotStyle = plotStyle?.storable
        axisLock = axisLock?.storable
        waterfall = waterfall?.storable
        bandHighlights = bandHighlights
    }
}
