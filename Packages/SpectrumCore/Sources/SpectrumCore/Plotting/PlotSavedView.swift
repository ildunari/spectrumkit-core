import Foundation

/// The plot's zoomed window saved in a project's ``ViewSettings`` and brought back
/// when the project opens. A zoom alone does not mark the document edited: the app
/// includes the window inside the next full-project binding edit's Undo snapshot.
/// Zoom, Save and closing alone keep the previously saved window (docs/data-model.md). A
/// plot showing all data saves no range, so it opens showing all data again.
public enum PlotSavedView {
    /// Records `viewport` (nil when the plot shows all data) in its units. Returns
    /// whether `settings` changed, so an unchanged view writes nothing.
    @discardableResult
    public static func store(
        _ viewport: PlotViewport?, xUnit: XUnit, yUnit: YUnit,
        arrangement: PlotArrangement = .overlay, in settings: inout ViewSettings
    ) -> Bool {
        let before = settings
        if let viewport, isUsable(viewport.x), isUsable(viewport.y) {
            settings.visibleXRange = viewport.x
            settings.visibleYRange = viewport.y
            settings.visibleRangeXUnit = xUnit
            settings.visibleRangeYUnit = yUnit
            settings.visibleRangeArrangement = arrangement
        } else {
            settings.visibleXRange = nil
            settings.visibleYRange = nil
            settings.visibleRangeXUnit = nil
            settings.visibleRangeYUnit = nil
            settings.visibleRangeArrangement = nil
        }
        return settings != before
    }

    /// The saved window for a plot drawn in `xUnit` and `yUnit` over data spanning
    /// `dataX`, or nil to show all data.
    ///
    /// - x saved in another x unit is converted (cm⁻¹ ↔ nm ↔ µm); one with no value in
    ///   the plot's unit, or that misses the data, gives nil. x past the data's ends
    ///   is clipped to the data. x saved without a unit counts as the plot's unit.
    /// - y is used when it was saved in `yUnit` and in `arrangement`, and that is not
    ///   Stacked (its panels fit their own y): an Offset view's y spans the stepped
    ///   traces and would clip them in Overlay. A file that did not record the
    ///   arrangement refits too. Otherwise y is `fitY` of the x window with the
    ///   plot's 5 % padding, and nil (show all data) when nothing is drawn there.
    public static func viewport(
        from settings: ViewSettings,
        xUnit: XUnit,
        yUnit: YUnit,
        dataX: ClosedRange<Double>,
        arrangement: PlotArrangement = .overlay,
        fitY: (ClosedRange<Double>) -> ClosedRange<Double>?
    ) -> PlotViewport? {
        guard let saved = settings.visibleXRange, isUsable(saved), isUsable(dataX) else { return nil }
        let savedUnit = settings.visibleRangeXUnit ?? xUnit
        guard let x = savedUnit == xUnit ? saved : XAxisConversion.convert(saved, from: savedUnit, to: xUnit) else { return nil }
        let lower = max(x.lowerBound, dataX.lowerBound), upper = min(x.upperBound, dataX.upperBound)
        // Less than a millionth of the data's width left is a window beside the data.
        guard upper - lower > (dataX.upperBound - dataX.lowerBound) * 1e-6 else { return nil }
        let window = lower...upper
        if arrangement != .stacked, settings.visibleRangeArrangement == arrangement,
           settings.visibleRangeYUnit == yUnit, let y = settings.visibleYRange, isUsable(y) {
            return PlotViewport(x: window, y: y)
        }
        guard let fitted = fitY(window) else { return nil }
        return .fitting(x: window, y: fitted, yPadding: 0.05)
    }

    /// Finite, with the upper bound above the lower.
    static func isUsable(_ range: ClosedRange<Double>) -> Bool {
        range.lowerBound.isFinite && range.upperBound.isFinite && range.upperBound > range.lowerBound
    }
}
