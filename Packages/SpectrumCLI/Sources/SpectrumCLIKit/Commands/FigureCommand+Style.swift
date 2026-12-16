import ArgumentParser
import Foundation
import SpectrumCore

/// `figure`'s title, axis-title, grid, background and font options. They start
/// from the plot style saved in the first project read (`ViewSettings.plotStyle`),
/// as the app's export does, and each option given replaces that part of it.
struct FigureStyleOptions: ParsableArguments {
    enum GridStyleChoice: String, ExpressibleByArgument, CaseIterable {
        case solid, dotted, dashed

        var style: GridStyle { GridStyle(rawValue: rawValue) ?? .solid }
    }

    enum FontChoice: String, ExpressibleByArgument, CaseIterable {
        case system, helvetica

        var family: FigureFontSpec.Family { self == .helvetica ? .helvetica : .system }
    }

    @Flag(name: .customLong("title-shown"), help: "Draw the plot title above the axes: --title, else the project's plot title.")
    var titleShown = false

    @Option(name: .customLong("x-title"), help: "x axis title in place of the unit's (\"Wavenumber (cm⁻¹)\").")
    var xTitle: String?

    @Option(name: .customLong("y-title"), help: "y axis title in place of the unit's. A ×10ⁿ label multiplier is still appended.")
    var yTitle: String?

    @Flag(name: .customLong("no-axis-titles"), help: "Leave out both axis titles.")
    var noAxisTitles = false

    @Option(name: .customLong("grid-style"), help: "Grid lines: solid, dotted or dashed. The publication style draws no grid.")
    var gridStyle: GridStyleChoice?

    @Option(name: .customLong("grid-color"), help: "Grid color as #rrggbb.")
    var gridColor: HexColorArgument?

    @Option(name: .customLong("grid-step-x"), help: "Fixed x grid step, in the x unit. Default: automatic.")
    var gridStepX: Double?

    @Option(name: .customLong("grid-step-y"), help: "Fixed y grid step, in the y unit. Default: automatic.")
    var gridStepY: Double?

    @Option(help: "Fill the plot area with this color, as #rrggbb. A project's background is drawn only when the project exports it.")
    var background: HexColorArgument?

    @Option(name: .customLong("font-size"), help: "Tick label and legend size in points (4–72); axis titles and notes are one point larger.")
    var fontSize: Double?

    @Option(help: "Typeface for all text: helvetica, or system (the style's own: the system font for screen, Helvetica for publication).")
    var font: FontChoice?

    /// The plot style to draw: the project's (`saved`), with each given option on top.
    /// `title` is the command's --title, drawn when --title-shown is given.
    func plotStyle(from saved: PlotStyleSettings?, title: String?) throws -> PlotStyleSettings {
        var style = saved ?? PlotStyleSettings()
        // A project's background goes into figures only when it says so, as in the app.
        if style.exportsBackground != true { style.backgroundColor = nil }
        if titleShown {
            if let title { style.title = title }
            guard style.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                throw CLIError("--title-shown needs a --title or a project with a plot title.")
            }
            style.showsTitle = true
        }
        if let xTitle { style.xAxisTitle = xTitle }
        if let yTitle { style.yAxisTitle = yTitle }
        if noAxisTitles { style.showsAxisTitles = false }
        if let gridStyle { style.gridStyle = gridStyle.style }
        if let gridColor { style.gridColor = gridColor.color }
        for step in [gridStepX, gridStepY].compactMap({ $0 }) where !(step.isFinite && step > 0) {
            throw CLIError("A grid step must be a positive number; got \(step).")
        }
        if gridStepX != nil || gridStepY != nil {
            var spacing = style.gridSpacing ?? GridSpacing()
            if let gridStepX { spacing.x = gridStepX }
            if let gridStepY { spacing.y = gridStepY }
            style.gridSpacing = spacing
        }
        if let background { style.backgroundColor = background.color }
        if let fontSize {
            guard fontSize.isFinite, FigureFontSpec.sizeRange.contains(fontSize) else {
                throw CLIError("--font-size must be between \(Int(FigureFontSpec.sizeRange.lowerBound)) and \(Int(FigureFontSpec.sizeRange.upperBound)) points.")
            }
        }
        if fontSize != nil || font != nil {
            func spec(_ current: FigureFontSpec?, defaultSize: Double, step: Double, weight: FigureFontSpec.Weight) -> FigureFontSpec {
                var spec = current ?? FigureFontSpec(size: defaultSize, weight: weight)
                if let fontSize { spec.size = min(fontSize + step, FigureFontSpec.sizeRange.upperBound) }
                if let font { spec.family = font.family }
                return spec
            }
            style.tickLabelFont = spec(style.tickLabelFont, defaultSize: FigureFont.tickLabel.size, step: 0, weight: .regular)
            style.legendFont = spec(style.legendFont, defaultSize: FigureLegend.font.size, step: 0, weight: .regular)
            style.axisTitleFont = spec(style.axisTitleFont, defaultSize: FigureFont.axisTitle.size, step: 1, weight: .medium)
            style.noteFont = spec(style.noteFont, defaultSize: 11, step: 1, weight: .regular)
        }
        return style.storable ?? PlotStyleSettings()
    }
}

/// A color typed as "#rrggbb" (or "rrggbb").
struct HexColorArgument: ExpressibleByArgument, Hashable, Sendable {
    var color: RGBAColor

    init?(argument: String) {
        var text = argument.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        color = RGBAColor(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}
