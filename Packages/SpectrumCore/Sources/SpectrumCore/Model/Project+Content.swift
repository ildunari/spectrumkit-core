import Foundation

extension Project {
    /// Whether the project holds anything worth keeping: a spectrum, a source file,
    /// a folder, an edited marker set, a peak list, a fit, a band assignment, a
    /// structure, a reference comparison, a quantification method or a note.
    ///
    /// Automatically maintained window state does not count. Explicitly placed
    /// analysis ranges/cursors do count because they are editable saved content. The window writes it on its
    /// own, for example the plot's range, so a new project nobody touched can
    /// carry some; that must not make the app ask to save an empty Untitled
    /// window when it quits (an open save prompt holds up Sparkle's "Install and
    /// Relaunch").
    public var hasContent: Bool {
        !entries.isEmpty
            || !sourceFiles.isEmpty
            || !folders.isEmpty
            || markerSets != MarkerSet.defaults
            || !peakLists.isEmpty
            || !fitResults.isEmpty
            || !fitDrafts.isEmpty
            || (viewSettings.analysisTools.map { $0.range != nil || !$0.cursors.isEmpty } ?? false)
            // A plot style or axis lock the person set (format 4), not the automatic viewport.
            || viewSettings.hasFormat4State
            || !assignments.isEmpty
            || !structures.isEmpty
            || !referencesUsed.isEmpty
            || !quantMethods.isEmpty
            || !annotations.isEmpty
            || !originals.isEmpty
    }
}
