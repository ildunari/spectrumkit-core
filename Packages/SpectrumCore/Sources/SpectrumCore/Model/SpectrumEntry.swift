import Foundation

/// One spectrum in a project, with everything the project knows about it.
public struct SpectrumEntry: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    /// The spectrum as imported (or as combined, for `.combined` entries). Never
    /// edited apart from its name; processing replays `history` on top of it.
    public private(set) var spectrum: Spectrum
    public var origin: Origin
    /// Folder in the sidebar; nil means the top level.
    public var folderID: UUID?
    public var isFlagged: Bool
    public var color: ColorReference
    /// A line pattern the person picked; nil uses the series pattern of its place.
    public var lineDash: LineDash?
    /// Line width in points the person picked; nil uses the plot's default width.
    public var lineWidth: Double?
    /// Shown on the plot.
    public var isVisible: Bool
    /// Free-text labels the person gives spectra ("PLGA", "batch 3"), in the order
    /// added, without repeats that differ only in case. Set through `Project.setTag`.
    public internal(set) var tags: [String]
    /// One of Finder's label colors, or nil for none. Set through
    /// `Project.setColorLabel`.
    public internal(set) var colorLabel: ColorLabel?
    /// The person's free-text note about this spectrum, or nil. Never blank; set
    /// through `Project.setNote`.
    public internal(set) var note: String?
    /// What the legend calls this spectrum; nil shows its name. Never blank; set
    /// through `Project.setLegendText`, read through `legendTitle`.
    public internal(set) var legendText: String?
    /// A shift and scale applied when drawing only; the data, history and results
    /// never see it. nil draws the spectrum where it is. Set through
    /// `Project.setDisplayOffset`.
    public internal(set) var displayOffset: DisplayOffset?
    /// A symbol at each sample; nil draws none.
    public var marker: TraceMarker?
    /// Marker size in points; nil uses `TraceStyle.defaultMarkerSize`. Kept inside
    /// `TraceStyle.markerSizeRange` when read and when set through `Project.setMarker`.
    public var markerSize: Double?
    public private(set) var history: [ProcessingStep]
    /// Increases by one on every history change. Peak lists and fits store the
    /// revision they were computed from, together with those of the Combine operands
    /// they used (`Project.effectiveRevision(of:)`), and are stale when any of them
    /// no longer matches.
    public private(set) var historyRevision: Int

    public enum Origin: Sendable, Hashable, Codable {
        /// Decoded from an imported file.
        case imported(sourceFileID: UUID)
        /// Created by combining other entries (subtract, average, ...). The stored
        /// spectrum is the result; the parameters record how it was made.
        case combined(ArithmeticParameters)
    }

    public init(
        id: UUID = UUID(),
        spectrum: Spectrum,
        origin: Origin,
        folderID: UUID? = nil,
        isFlagged: Bool = false,
        color: ColorReference = .series(0),
        isVisible: Bool = true,
        history: [ProcessingStep] = [],
        tags: [String] = [],
        lineDash: LineDash? = nil,
        lineWidth: Double? = nil
    ) {
        self.id = id
        self.spectrum = spectrum
        self.origin = origin
        self.folderID = folderID
        self.isFlagged = isFlagged
        self.color = color
        self.isVisible = isVisible
        self.history = history
        self.historyRevision = 0
        self.tags = tags
        self.lineDash = lineDash
        self.lineWidth = lineWidth
        self.colorLabel = nil
        self.note = nil
        self.legendText = nil
        self.displayOffset = nil
        self.marker = nil
        self.markerSize = nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, spectrum, origin, folderID, isFlagged, color, lineDash, lineWidth, isVisible, history, historyRevision, tags
        case colorLabel, note
        case legendText, displayOffset, marker, markerSize
    }

    /// Whether this entry holds anything only format 4 can store (legend text, a
    /// display offset, a marker), so `Project` writes that version.
    var hasFormat4State: Bool {
        legendText != nil || displayOffset != nil || marker != nil || markerSize != nil
    }

    /// `tags` is read as empty, `lineDash` and `lineWidth` as unset, and `colorLabel`
    /// and `note` as none when missing, so files written before they existed still
    /// open (format version 1). A label name this version does not know also reads
    /// as none.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        spectrum = try c.decode(Spectrum.self, forKey: .spectrum)
        origin = try c.decode(Origin.self, forKey: .origin)
        folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
        isFlagged = try c.decode(Bool.self, forKey: .isFlagged)
        color = try c.decode(ColorReference.self, forKey: .color)
        lineDash = try c.decodeIfPresent(LineDash.self, forKey: .lineDash)
        // A hand-edited or damaged file may hold any number: kept inside the range
        // the app offers, and read as unset when it is not finite.
        lineWidth = TraceStyle.storableWidth(try c.decodeIfPresent(Double.self, forKey: .lineWidth))
        isVisible = try c.decode(Bool.self, forKey: .isVisible)
        history = try c.decode([ProcessingStep].self, forKey: .history)
        historyRevision = try c.decode(Int.self, forKey: .historyRevision)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        colorLabel = try c.decodeIfPresent(String.self, forKey: .colorLabel).flatMap(ColorLabel.init(rawValue:))
        note = try c.decodeIfPresent(String.self, forKey: .note)
        // Format 4. A blank legend text reads as none, an identity offset as none,
        // and a marker name this version does not know as none.
        legendText = Project.storableLegendText(try c.decodeIfPresent(String.self, forKey: .legendText))
        displayOffset = try c.decodeIfPresent(DisplayOffset.self, forKey: .displayOffset)?.storable
        marker = try c.decodeIfPresent(String.self, forKey: .marker).flatMap(TraceMarker.init(rawValue:))
        markerSize = TraceStyle.storableMarkerSize(try c.decodeIfPresent(Double.self, forKey: .markerSize))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(spectrum, forKey: .spectrum)
        try c.encode(origin, forKey: .origin)
        try c.encodeIfPresent(folderID, forKey: .folderID)
        try c.encode(isFlagged, forKey: .isFlagged)
        try c.encode(color, forKey: .color)
        // Left out when unset so unstyled projects stay byte-identical.
        try c.encodeIfPresent(lineDash, forKey: .lineDash)
        try c.encodeIfPresent(lineWidth, forKey: .lineWidth)
        try c.encode(isVisible, forKey: .isVisible)
        try c.encode(history, forKey: .history)
        try c.encode(historyRevision, forKey: .historyRevision)
        // Left out when empty so untagged projects stay byte-identical.
        if !tags.isEmpty { try c.encode(tags, forKey: .tags) }
        try c.encodeIfPresent(colorLabel, forKey: .colorLabel)
        try c.encodeIfPresent(note, forKey: .note)
        // Format 4; left out when unset so projects without them stay byte-identical.
        try c.encodeIfPresent(legendText, forKey: .legendText)
        try c.encodeIfPresent(displayOffset, forKey: .displayOffset)
        try c.encodeIfPresent(marker, forKey: .marker)
        try c.encodeIfPresent(markerSize, forKey: .markerSize)
    }

    /// The name shown in the sidebar.
    public var name: String { spectrum.name }

    /// Renaming changes the stored spectrum's name only; its arrays stay untouched.
    public mutating func rename(to name: String) {
        spectrum.name = name
    }

    /// Gives the stored spectrum a new id, for `Project.repairSharedSpectrumIDs`.
    mutating func replaceSpectrumID(with id: UUID) {
        spectrum = spectrum.withID(id)
    }

    public var sourceFileID: UUID? {
        if case .imported(let id) = origin { id } else { nil }
    }

    // MARK: History edits

    public mutating func appendStep(_ step: ProcessingStep) {
        history.append(step)
        historyRevision += 1
    }

    public mutating func insertStep(_ step: ProcessingStep, at index: Int) {
        history.insert(step, at: index)
        historyRevision += 1
    }

    /// Removes the step and returns it with its former index, for undo.
    @discardableResult
    public mutating func removeStep(id: UUID) -> (step: ProcessingStep, index: Int)? {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return nil }
        let step = history.remove(at: index)
        historyRevision += 1
        return (step, index)
    }

    public mutating func replaceStep(_ step: ProcessingStep) {
        guard let index = history.firstIndex(where: { $0.id == step.id }),
              history[index] != step else { return }
        history[index] = step
        historyRevision += 1
    }

    public mutating func setStepEnabled(id: UUID, _ isEnabled: Bool) {
        guard let index = history.firstIndex(where: { $0.id == id }),
              history[index].isEnabled != isEnabled else { return }
        history[index].isEnabled = isEnabled
        historyRevision += 1
    }
}

/// A display-only shift and scale for one spectrum: drawn y is
/// `y × yScale + dy` at x `x + dx`, in the plot's display units. The data,
/// processing history, peaks, fits and exports of values never see it.
public struct DisplayOffset: Sendable, Hashable, Codable {
    /// Shift along x, in the plot's x unit (or ``xUnit`` when recorded).
    public var dx: Double
    /// Shift along y, in the plot's y unit (or ``yUnit`` when recorded).
    public var dy: Double
    /// Factor applied to y before ``dy``.
    public var yScale: Double
    /// Optional x unit in which ``dx`` was recorded; nil for legacy offsets.
    public var xUnit: XUnit?
    /// Optional y unit in which ``dy`` was recorded; nil for legacy offsets.
    public var yUnit: YUnit?

    public init(dx: Double = 0, dy: Double = 0, yScale: Double = 1, xUnit: XUnit? = nil, yUnit: YUnit? = nil) {
        self.dx = dx
        self.dy = dy
        self.yScale = yScale
        self.xUnit = xUnit
        self.yUnit = yUnit
    }

    public static let identity = DisplayOffset()

    /// Draws the spectrum unchanged.
    public var isIdentity: Bool { dx == 0 && dy == 0 && yScale == 1 }

    /// Each part kept finite (a shift that is not reads as 0, a scale that is not
    /// finite or is 0 reads as 1), and nil when that leaves nothing to apply.
    public var storable: DisplayOffset? {
        let cleaned = DisplayOffset(
            dx: dx.isFinite ? dx : 0,
            dy: dy.isFinite ? dy : 0,
            yScale: yScale.isFinite && yScale != 0 ? yScale : 1,
            xUnit: xUnit,
            yUnit: yUnit
        )
        return cleaned.isIdentity ? nil : cleaned
    }

    /// The drawn position of the data point (`x`, `y`).
    public func apply(x: Double, y: Double) -> (x: Double, y: Double) {
        (x + dx, y * yScale + dy)
    }
}
