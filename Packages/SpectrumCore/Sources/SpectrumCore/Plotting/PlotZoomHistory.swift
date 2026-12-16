import Foundation

/// The views the plot showed before each zoom or pan, so View > Previous Zoom and
/// Next Zoom can step back and forth through them like a browser's Back and Forward.
///
/// The plot records the view it is about to leave (``record(_:)``); a continuous
/// gesture records once, when it starts, so one pinch or pan is one step back.
public struct PlotZoomHistory: Sendable, Equatable {
    /// Views to go back to, oldest first.
    public private(set) var back: [PlotViewport] = []
    /// Views to go forward to after going back, nearest last.
    public private(set) var forward: [PlotViewport] = []

    /// The most views kept; the oldest is dropped past this.
    public static let limit = 50

    public init() {}

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }

    /// Remembers `viewport` as the view to come back to. A new zoom or pan starts a
    /// new path, so the views ahead of it are forgotten.
    public mutating func record(_ viewport: PlotViewport) {
        forward.removeAll()
        guard back.last != viewport else { return }
        back.append(viewport)
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
    }

    /// The view before `current`, or nil when there is none. `current` becomes the
    /// view Next Zoom returns to.
    public mutating func goBack(from current: PlotViewport) -> PlotViewport? {
        guard let previous = back.popLast() else { return nil }
        forward.append(current)
        return previous
    }

    /// The view Previous Zoom left, or nil when there is none.
    public mutating func goForward(from current: PlotViewport) -> PlotViewport? {
        guard let next = forward.popLast() else { return nil }
        back.append(current)
        return next
    }

    /// Replaces every remembered view with `transform(view)`, for when the plotted
    /// data changes but the views still mean something (a step rescales y). Views
    /// that come out the same as their neighbor collapse into one step.
    public mutating func rebase(_ transform: (PlotViewport) -> PlotViewport) {
        back = Self.collapsed(back.map(transform))
        forward = Self.collapsed(forward.map(transform))
    }

    /// Drops the nearest view back and forward when it equals `current`, so a step
    /// never leads to the view already on screen (after ``rebase(_:)``).
    public mutating func dropSteps(equalTo current: PlotViewport) {
        if back.last == current { back.removeLast() }
        if forward.last == current { forward.removeLast() }
    }

    private static func collapsed(_ views: [PlotViewport]) -> [PlotViewport] {
        var result: [PlotViewport] = []
        for view in views where result.last != view { result.append(view) }
        return result
    }

    /// Forgets every view, for when the plotted data or its units change so much
    /// that old views no longer mean anything.
    public mutating func removeAll() {
        back.removeAll()
        forward.removeAll()
    }
}

/// What the plot shows after the plotted spectra change (one is shown or hidden, a
/// processing step is applied or undone).
public enum PlotViewRetention {
    /// The view to show after a data change.
    ///
    /// - Parameters:
    ///   - current: the view before the change.
    ///   - wasShowingAll: whether `current` was the "show all data" view. The plot
    ///     then keeps showing all data, so a newly shown spectrum is not cut off.
    ///   - dataX: the new data's full x range.
    ///   - showAll: the "show all data" view for the new data.
    ///   - visibleY: the new data's y extent inside the kept x window, or nil when
    ///     nothing is drawn there.
    /// - Returns: `showAll` when the person had not zoomed or the old x window no
    ///   longer overlaps the data; otherwise the same x window (trimmed to the data)
    ///   with y refitted to what is drawn in it, so a step that rescales the data
    ///   (normalizing, converting to %T) does not push the trace off the plot.
    public static func viewport(
        current: PlotViewport,
        wasShowingAll: Bool,
        dataX: ClosedRange<Double>,
        showAll: PlotViewport,
        visibleY: ClosedRange<Double>?
    ) -> PlotViewport {
        guard !wasShowingAll else { return showAll }
        let lower = max(current.x.lowerBound, dataX.lowerBound)
        let upper = min(current.x.upperBound, dataX.upperBound)
        // A window that misses the new data, or keeps only a sliver of what it showed,
        // would leave a blank or meaningless plot.
        guard lower < upper, (upper - lower) >= current.xSpan * 0.05 else { return showAll }
        guard let visibleY else { return showAll }
        return PlotViewport.fitting(x: lower...upper, y: visibleY, yPadding: 0.05)
    }
}
