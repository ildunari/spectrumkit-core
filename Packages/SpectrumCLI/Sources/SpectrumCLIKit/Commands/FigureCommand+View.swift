import Foundation
import SpectrumCore

/// `figure --view`: the layout and axis window a project's plot view saved. The
/// view's shown spectra, plot style and display offsets come with the project as
/// loaded (`InputSet.load(view:)`).
extension FigureCommand {
    /// The view's layout, from the first project input, when --view is given.
    func viewArrangement(_ set: InputSet) -> Arrangement? {
        guard view != nil, let project = set.projects.first?.project else { return nil }
        return Arrangement(rawValue: project.viewSettings.plotMode.arrangement.rawValue)
    }

    /// Whether x runs high to low across the figure. --ascending-x always draws it
    /// low to high; otherwise --view's Flip X Axis (`ViewSettings.xAxisReversed`)
    /// decides, and without either the unit's convention does (wavenumber high to low).
    func drawsXReversed(_ set: InputSet, xUnit: XUnit) -> Bool {
        if ascendingX { return false }
        if view != nil, let saved = set.projects.first?.project.viewSettings.xAxisReversed { return saved }
        return xUnit.isConventionallyReversed
    }

    /// The Waterfall steps and fill: the view's (with --view), then --waterfall-dx,
    /// --waterfall-dy (percent) and --waterfall-fill over them.
    func waterfallOptions(_ set: InputSet) throws -> WaterfallOptions {
        var options = view != nil ? (set.projects.first?.project.viewSettings.resolvedWaterfall ?? .default) : .default
        for (name, value, range) in [("--waterfall-dx", waterfallDX, WaterfallOptions.dxRange), ("--waterfall-dy", waterfallDY, WaterfallOptions.dyRange)] {
            guard let value else { continue }
            guard value.isFinite, (range.lowerBound * 100...range.upperBound * 100).contains(value) else {
                throw CLIError("\(name) must be between \(Int(range.lowerBound * 100)) and \(Int(range.upperBound * 100)) (percent).")
            }
        }
        if let waterfallDX { options.dx = waterfallDX / 100 }
        if let waterfallDY { options.dy = waterfallDY / 100 }
        if let waterfallFill { options.fillsUnderTraces = waterfallFill }
        return options
    }

    /// The view's axis window, when --view is given, by the app's rules: a locked
    /// axis is kept as entered (it may run past the data, as a fixed figure axis
    /// does; x converts between x units, y applies only in its own y unit and
    /// layout, never Stacked), and otherwise the saved zoom, its x clipped to the
    /// data and its y used only in the y unit and layout it was seen in
    /// (`PlotSavedView`). nil parts fit the data.
    func viewWindow(
        _ set: InputSet, xUnit: XUnit, yUnit: YUnit, arrangement: Arrangement, dataX: ClosedRange<Double>,
        overridesX: Bool = false
    ) -> (x: ClosedRange<Double>?, y: ClosedRange<Double>?) {
        guard view != nil, let settings = set.projects.first?.project.viewSettings else { return (nil, nil) }
        let layout = PlotArrangement(rawValue: arrangement.rawValue) ?? .overlay
        if let lock = settings.axisLock {
            let locked = lock.ranges(xUnit: xUnit, yUnit: yUnit, arrangement: layout)
            let x = overridesX ? nil : locked.x
            if x != nil || locked.y != nil { return (x, locked.y) }
            if overridesX { return (nil, nil) }
        }
        guard !overridesX else { return (nil, nil) }
        let saved = PlotSavedView.viewport(
            from: settings, xUnit: xUnit, yUnit: yUnit, dataX: dataX, arrangement: layout, fitY: { _ in nil }
        )
        // `fitY` returning nil means a saved x with no usable y; keep that x and fit y.
        if let saved { return (saved.x, saved.y) }
        guard let x = settings.visibleXRange, x.lowerBound.isFinite, x.upperBound.isFinite, x.upperBound > x.lowerBound else { return (nil, nil) }
        let unit = settings.visibleRangeXUnit ?? xUnit
        guard let converted = unit == xUnit ? x : XAxisConversion.convert(x, from: unit, to: xUnit) else { return (nil, nil) }
        let lower = max(converted.lowerBound, dataX.lowerBound), upper = min(converted.upperBound, dataX.upperBound)
        return (upper > lower ? lower...upper : nil, nil)
    }
}
