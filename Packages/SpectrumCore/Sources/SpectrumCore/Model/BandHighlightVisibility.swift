import Foundation

/// Which band groups the plot highlights (docs/design/plot.md, Band groups card):
/// the groups the user hid one by one with the eye in the groups card, and the
/// bottom bar's switch that hides every highlight at once. Hiding all keeps the
/// per-group choice, so showing them again brings back exactly what was shown.
/// Saved with the project's view settings; figures follow it.
public struct BandHighlightVisibility: Sendable, Hashable {
    /// Band rule ids (`BandRule.id`) whose highlights are hidden.
    public var hiddenGroupIDs: Set<String>
    /// Every band highlight is hidden, whatever ``hiddenGroupIDs`` says.
    public var hidesAll: Bool

    public init(hiddenGroupIDs: Set<String> = [], hidesAll: Bool = false) {
        self.hiddenGroupIDs = hiddenGroupIDs
        self.hidesAll = hidesAll
    }

    /// Everything shown: the default.
    public static let allShown = BandHighlightVisibility()

    /// Whether the group's shading, badge, range bar, peak numbers and structure
    /// highlight are drawn.
    public func shows(_ groupID: String) -> Bool {
        !hidesAll && !hiddenGroupIDs.contains(groupID)
    }

    /// The group's own eye: hidden in the groups card, whether or not all are hidden.
    public func isHidden(_ groupID: String) -> Bool {
        hiddenGroupIDs.contains(groupID)
    }

    public mutating func setHidden(_ hidden: Bool, groupID: String) {
        if hidden { hiddenGroupIDs.insert(groupID) } else { hiddenGroupIDs.remove(groupID) }
    }
}

extension ViewSettings {
    /// ``hiddenBandGroupIDs`` and ``hidesBandHighlights`` as one value. Writing it
    /// leaves both fields nil while everything is shown, so a project that never
    /// hid a highlight saves as before.
    public var bandHighlights: BandHighlightVisibility {
        get {
            BandHighlightVisibility(hiddenGroupIDs: Set(hiddenBandGroupIDs ?? []), hidesAll: hidesBandHighlights ?? false)
        }
        set {
            hiddenBandGroupIDs = newValue.hiddenGroupIDs.isEmpty ? nil : newValue.hiddenGroupIDs.sorted()
            hidesBandHighlights = newValue.hidesAll ? true : nil
        }
    }
}
