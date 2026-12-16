import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit figure`: a plot built by the same code as the app's figure export,
/// written as SVG, PDF, PNG, TIFF, JPEG or BMP.
struct FigureCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "figure",
        abstract: "Draw spectra as an SVG, PDF, PNG, TIFF, JPEG or BMP figure (overlay, stacked or offset), like the app's figure export.",
        discussion: """
        The figure is built by SpectrumCore's PlotFigureBuilder, the same code the app's \
        export uses, so it matches the screen. -f picks the file type: svg (the default), \
        pdf (vector, text in Helvetica), or png, tiff, jpeg and bmp, which are drawn with \
        Apple's ImageIO and exist only on macOS (--dpi sets the resolution, --quality the \
        JPEG quality). Without -f the extension of -o decides. JPEG and BMP have no \
        transparency, so --transparent gives them a white background. Molecular and band-rule fragment drawings \
        need native RDKit and are included only in the app's figure exports. From a project, a saved fit and saved band \
        labels of the plotted spectra are drawn as the app's export draws them, with a \
        key naming each band letter; --no-fit, --no-bands and --no-band-key leave them out. Band groups \
        the project hides on its plot (the eyes in the groups card, or Show Band Highlights off) \
        are left out too; --hide-group hides more and --show-hidden-groups draws them all. A spectrum averaged from replicates (a \
        project entry whose last step is Average, or `replicates spectra --spectra` \
        output) is shaded with its confidence band at the level it was computed at (95% \
        unless `replicates spectra --level` set another), as on the app's plot; \
        --replicate-band picks sd or none. A project's plot style (title, axis titles, \
        grid, fonts, and the background when the project exports it), its legend text, \
        display offsets and markers are drawn as in the app; --title-shown, --x-title, \
        --y-title, --grid-style, --grid-color, --background, --font-size and --font \
        change them for this figure.
        """
    )

    enum ReplicateBandChoice: String, ExpressibleByArgument, CaseIterable {
        case ci, sd, none
    }

    enum Arrangement: String, ExpressibleByArgument, CaseIterable {
        case overlay, stacked, offset, waterfall
    }

    enum Preset: String, ExpressibleByArgument, CaseIterable {
        case single, double

        var size: FigureSize { self == .single ? .singleColumn : .doubleColumn }
    }

    enum Aspect: String, ExpressibleByArgument, CaseIterable {
        case fourThree = "4:3", threeTwo = "3:2", sixteenNine = "16:9", square, free

        var shape: FigureAspect? {
            switch self {
            case .fourThree: .fourThree
            case .threeTwo: .threeTwo
            case .sixteenNine: .sixteenNine
            case .square: .square
            case .free: nil
            }
        }
    }

    enum StyleChoice: String, ExpressibleByArgument, CaseIterable {
        case screen, publication

        var style: FigureStyle { self == .screen ? .screen : .publication }
    }

    enum Thickness: String, ExpressibleByArgument, CaseIterable {
        case thin, normal, thick, presentation

        var thickness: PlotLineThickness { PlotLineThickness(rawValue: rawValue) ?? .normal }
    }

    enum SizeUnit: String, ExpressibleByArgument, CaseIterable {
        case cm, `in`, pt

        var unit: FigureSize.Unit {
            switch self {
            case .cm: .centimeters
            case .in: .inches
            case .pt: .points
            }
        }
    }

    @OptionGroup var input: InputOptions

    @OptionGroup var styleOptions: FigureStyleOptions

    @Option(name: .shortAndLong, help: "File to write. Default: standard output.")
    var output: String?

    @Option(name: [.customShort("f"), .customLong("format")], help: "File type: svg, pdf, png, tiff, jpeg or bmp. Default: the extension of --output, else svg. The bitmap types need macOS.")
    var fileFormat: FigureOutputFormat?

    @Option(help: "Resolution of png, tiff, jpeg and bmp figures, 72 to 1200 dpi.")
    var dpi: Double = 300

    @Option(help: "JPEG quality, 0 (smallest) to 1 (best).")
    var quality: Double = FigureRasterizer.defaultQuality

    @Option(help: "Journal width preset: single (8.5 cm) or double (17.5 cm) column.")
    var size: Preset = .double

    @Option(help: "Width to height: 4:3, 3:2, 16:9, square, or free (the preset's own height, 6.5 or 10 cm). Default: 3:2, or free when --height is given.")
    var aspect: Aspect?

    @Option(help: "Width, in --unit. Overrides the preset.")
    var width: Double?

    @Option(help: "Height, in --unit. Overrides the preset; with --aspect, the width follows it.")
    var height: Double?

    @Option(help: "Unit for --width and --height: cm, in or pt.")
    var unit: SizeUnit = .cm

    @Option(help: "overlay, stacked (one panel each), offset (shifted up) or waterfall (spread along x and y, the first at the back). Default: overlay, or the layout of --view.")
    var arrangement: Arrangement?

    @Option(name: .customLong("waterfall-dx"), help: "Waterfall: the step along x between spectra, in percent of the x span. Default 2, or the --view's.")
    var waterfallDX: Double?

    @Option(name: .customLong("waterfall-dy"), help: "Waterfall: the step along y between spectra, in percent of the tallest spectrum's y span. Default 60, or the --view's.")
    var waterfallDY: Double?

    @Flag(name: .customLong("waterfall-fill"), inversion: .prefixedNo, help: "Waterfall: fill under each trace with the background so a front trace hides those behind it. Default off, or the --view's.")
    var waterfallFill: Bool?

    @Option(help: "Draw a project's plot view (the app's tab): its place (1, 2 …), id or name. Its shown spectra, layout, zoom, style and offsets are used unless other options say otherwise.")
    var view: String?

    @Option(name: .customLong("x-range"), help: "x range to show, as low:high. Default: all data.")
    var xRange: RangeArgument?

    @Option(name: .customLong("y-range"), help: "y range to show (overlay and offset), as low:high.")
    var yRange: RangeArgument?

    @Flag(name: .customLong("ascending-x"), help: "Draw x increasing left to right even for wavenumber.")
    var ascendingX = false

    @Flag(help: "Draw a legend with the spectrum names (their legend text in a project). Stacked panels name their spectra instead.")
    var legend = false

    @Flag(help: "Mark picked peaks (2% prominence) on every trace.")
    var peaks = false

    @Option(name: .customLong("line-thickness"), help: "Trace thickness: thin (1 pt), normal (1.25 pt), thick (2.5 pt) or presentation (3.5 pt).")
    var lineThickness: Thickness = .normal

    @Flag(name: .customLong("sample-points"), help: "Dot each sample where the samples stand at least 4 pt apart.")
    var samplePoints = false

    @Flag(help: "Use the dark palette.")
    var dark = false

    @Option(help: "screen (gray axes, grid, system font) or publication (black axes, inward ticks, no grid, Helvetica).")
    var style: StyleChoice = .screen

    @Flag(name: .customLong("no-grid"), help: "Leave out grid lines.")
    var noGrid = false

    @Flag(help: "Leave the background transparent.")
    var transparent = false

    @Flag(name: .customLong("no-fit"), help: "Leave out a project's saved fit.")
    var noFit = false

    @Flag(name: .customLong("no-bands"), help: "Leave out a project's saved band shading and labels.")
    var noBands = false

    @Flag(name: .customLong("no-band-key"), help: "Leave out the box naming each band letter (A, B, C …).")
    var noBandKey = false

    @Option(name: .customLong("hide-group"), help: "Leave out one band group's highlight: its rule id (`bands rules`) or its name, as the groups card shows it. Repeat for more groups.")
    var hideGroups: [String] = []

    @Flag(name: .customLong("show-hidden-groups"), help: "Draw every band group, including those the project hides on its plot.")
    var showHiddenGroups = false

    @Flag(name: .customLong("no-notes"), help: "Leave out a project's saved text annotations.")
    var noNotes = false

    @Option(name: .customLong("replicate-band"), help: "Band around a mean of replicates: ci (confidence interval of the mean at its saved level, default), sd (± one standard deviation) or none.")
    var replicateBand: ReplicateBandChoice = .ci

    @Option(help: "Title stored in the file (SVG title, PDF info); drawn above the axes with --title-shown.")
    var title: String?

    /// The file type: -f, else the extension of --output, else SVG.
    func resolvedFormat() throws -> FigureOutputFormat {
        if let fileFormat { return fileFormat }
        guard let output, output != "-" else { return .svg }
        let ext = (output as NSString).pathExtension
        if ext.isEmpty { return .svg }
        guard let inferred = FigureOutputFormat(fileName: output) else {
            throw CLIError("Can't tell the figure type from the extension .\(ext); give -f svg, pdf, png, tiff, jpeg or bmp.")
        }
        return inferred
    }

    func execute(in context: CLIContext) throws {
        // Fail on an unusable format before the work of building the figure.
        let format = try resolvedFormat()
        if format.isRaster, !FigureRasterizer.isAvailable { throw CLIError(FigureRasterizer.unavailableMessage) }
        guard dpi.isFinite, FigureSize.dpiRange.contains(dpi) else {
            throw CLIError("--dpi must be between \(Int(FigureSize.dpiRange.lowerBound)) and \(Int(FigureSize.dpiRange.upperBound)).")
        }
        guard (0...1).contains(quality) else { throw CLIError("--quality must be between 0 and 1.") }
        let set = try InputSet.load(
            input.paths(in: context), entries: input.entries, options: input.importOptions, context: context, view: view
        )
        let arrangement = self.arrangement ?? viewArrangement(set) ?? .overlay
        let (figureSize, rescaled) = try resolvedSize()
        let points = figureSize.points
        if figureSize.isSizeAdjusted || rescaled {
            context.warn("Figures are \(Int(FigureSize.pointRange.lowerBound)) to \(Int(FigureSize.pointRange.upperBound)) pt on each side; the size was adjusted to fit.")
        }

        // Spectra in another x unit are converted onto the first one's axis, as the
        // app's plot converts overlays (`PlotXDisplay`).
        let xUnit = set.items[0].spectrum.xUnit
        let items = set.items.map { item -> LoadedSpectrum in
            guard item.spectrum.xUnit != xUnit else { return item }
            var converted = item
            if let resolved = PlotXDisplay.resolve(x: item.spectrum.xValues, y: item.spectrum.yValues, from: item.spectrum.xUnit, to: xUnit),
               let spectrum = try? Spectrum(id: item.spectrum.id, name: item.spectrum.name, xValues: resolved.x, yValues: resolved.y, xUnit: xUnit, yUnit: item.spectrum.yUnit) {
                converted.spectrum = spectrum
                if resolved.droppedCount > 0 {
                    context.warn("\(item.name): \(resolved.droppedCount) points have no value in \(xUnit.symbol) and are left out.")
                }
            }
            return converted
        }
        if let kept = items.first(where: { $0.spectrum.xUnit != xUnit }) {
            throw CLIError("\(kept.name) has no x values that convert to \(xUnit.symbol).")
        }
        // The app leaves such a spectrum out (`PlotXDisplay.liesFarOutside`); a figure
        // draws what was asked for, but says the axis will be stretched. With
        // --x-range the axis is the requested range, so nothing stretches.
        let axisData = PlotXDisplay.axisDataRange(zip(set.items, items).filter { $0.0.spectrum.xUnit == xUnit }.map(\.1.spectrum.xRange))
        var drawn: ClosedRange<Double>?
        for (original, item) in zip(set.items, items) where xRange == nil && original.spectrum.xUnit != xUnit {
            let range = item.spectrum.xRange
            if PlotXDisplay.liesFarOutside(range, axisData: axisData, drawn: drawn) {
                context.warn("\(item.name) lies far outside the \(xUnit.symbol) range of the other spectra; the axis stretches to include it.")
            }
            // Every converted spectrum is drawn, so each one widens the axis for the next.
            drawn = drawn.map { min($0.lowerBound, range.lowerBound)...max($0.upperBound, range.upperBound) } ?? range
        }
        let yUnit = items[0].spectrum.yUnit
        if items.contains(where: { $0.spectrum.yUnit != yUnit }) {
            context.warn("The spectra have different y units; the axis is labelled \(yUnit.label).")
        }

        // Bands come from the unconverted spectra: a converted one is no longer the
        // stored mean, and the band converts its own x onto the axis.
        let bands = zip(set.items, items).map { original, item in
            replicateBand(of: original, axis: xUnit).flatMap { $0.lower.count == item.spectrum.pointCount ? $0 : nil }
        }
        // A project entry keeps the color, pattern and width it has in the app
        // (`TraceStyle.styles`); files take the series styles in input order.
        let projectStyles = set.projects.map { TraceStyle.styles(for: $0.project.entries) }
        let traces = items.enumerated().map { index, item in
            let style = item.projectIndex.flatMap { project in item.entryID.flatMap { projectStyles[project][$0] } }
                ?? TraceStyle(styleIndex: index)
            var trace = PlotFigureBuilder.Trace(
                name: item.name, x: item.spectrum.xValues, y: item.spectrum.yValues,
                order: SampleOrder.detect(item.spectrum.xValues), styleIndex: style.styleIndex, band: bands[index],
                lineWidth: style.lineWidth, color: style.color, dash: style.dash
            )
            // A project entry's marker, legend text and display offset, as the app draws them.
            trace.marker = style.marker
            trace.markerSize = style.markerSize
            if let entry = savedEntry(item, in: set) {
                trace.legendName = entry.legendText
                trace.displayOffset = entry.displayOffset
            }
            return trace
        }
        let plotStyle = try styleOptions.plotStyle(from: set.projects.first?.project.viewSettings.plotStyle, title: title)
        // Each trace where it is drawn: its display offset, plus the Offset step below.
        let waterfall = try waterfallOptions(set)
        let reversed = drawsXReversed(set, xUnit: xUnit)
        var waterfallShifts: [WaterfallLayout.Shift] = []
        if arrangement == .waterfall {
            // Steps from the spectra's own x span and their drawn y spans, the x shift
            // moving to the right on screen whichever way the axis runs.
            let own = traces.map { TraceTransform(offset: $0.displayOffset) }
            let yRanges = items.indices.map { index -> ClosedRange<Double> in
                let lines = [items[index].spectrum.yValues] + (bands[index].map { [$0.lower, $0.upper] } ?? [])
                return PlotYExtent.of(lines.flatMap { $0 }, transform: own[index]) ?? items[index].spectrum.yRange
            }
            waterfallShifts = WaterfallLayout.shifts(
                xRanges: items.map { $0.spectrum.xRange }, yRanges: yRanges,
                options: waterfall, xReversed: reversed
            )
        }
        let waterfallX = traces.indices.map { waterfallShifts.indices.contains($0) ? waterfallShifts[$0].dx : 0 }
        let displayTransforms = traces.indices.map { TraceTransform(offset: traces[$0].displayOffset, xShift: waterfallX[$0]) }
        let dataX = items.indices.map { displayTransforms[$0].xRange(items[$0].spectrum.xRange) }.reduce(displayTransforms[0].xRange(items[0].spectrum.xRange)) {
            min($0.lowerBound, $1.lowerBound)...max($0.upperBound, $1.upperBound)
        }
        // --view's axis window: a lock's x and y each (keeping a locked y even when
        // --x-range overrides x), or the saved zoom's (whose y applies only with its own x).
        let viewWindow = viewWindow(set, xUnit: xUnit, yUnit: yUnit, arrangement: arrangement, dataX: dataX, overridesX: xRange != nil)
        let visibleX = xRange?.range ?? viewWindow.x ?? dataX
        let viewY = viewWindow.y

        // The fitted y range takes in each trace's band, so the shading is not clipped.
        func lines(_ index: Int) -> [[Double]] {
            [items[index].spectrum.yValues] + (bands[index].map { [$0.lower, $0.upper] } ?? [])
        }
        func visibleYRange(_ index: Int, shift: Double = 0) -> ClosedRange<Double>? {
            let transform = TraceTransform(offset: traces[index].displayOffset, shift: shift, xShift: waterfallX[index])
            let x = items[index].spectrum.xValues
            let window = transform.dataXRange(in: visibleX)
            let inside = x.indices.filter { window.contains(x[$0]) }
            let ys = lines(index).flatMap { y in inside.map { transform.y(y[$0]) } }
            guard let low = ys.min(), let high = ys.max() else { return nil }
            return low...high
        }
        func fullYRange(_ index: Int) -> ClosedRange<Double> {
            PlotYExtent.of(lines(index).flatMap { $0 }, transform: displayTransforms[index]) ?? items[index].spectrum.yRange
        }

        var offsets: [Double] = []
        var xOffsets: [Double] = []
        var viewport: PlotViewport?
        if !(arrangement == .stacked && items.count > 1) {
            if arrangement == .offset {
                // The app's offset step: 60% of the largest y span.
                offsets = PlotStacking.offsets(forYSpans: items.indices.map { fullYRange($0).upperBound - fullYRange($0).lowerBound }, fraction: 0.6)
            } else if arrangement == .waterfall {
                offsets = waterfallShifts.map(\.dy)
                xOffsets = waterfallShifts.map(\.dx)
            }
            let ranges = items.indices.compactMap { index in
                visibleYRange(index, shift: offsets.isEmpty ? 0 : offsets[index])
            }
            // A view's locked axis may lie beside the data; the figure keeps it.
            guard !ranges.isEmpty || viewWindow.x != nil else { throw CLIError("No points fall inside --x-range.") }
            let fitted = ranges.first.map { first in ranges.reduce(first) { min($0.lowerBound, $1.lowerBound)...max($0.upperBound, $1.upperBound) } }
            let y = yRange?.range ?? viewY ?? fitted ?? 0...1
            viewport = yRange == nil && viewY == nil ? PlotViewport.fitting(x: visibleX, y: y) : PlotViewport(x: visibleX, y: y)
        }
        // The app's margins (`PlotLayout`), grown for the style's title and fonts.
        let laidOut = PlotFigureBuilder.plotFrame(width: points.width, height: points.height, plotStyle: plotStyle) { frame in
            guard let viewport else {
                let frames = PlotStacking.panelFrames(count: items.count, in: frame, gap: 10)
                return frames.enumerated().map { index, frame in
                    let y = visibleYRange(index) ?? fullYRange(index)
                    let viewport = PlotViewport.fitting(x: visibleX, y: y, yPadding: 0.08)
                    return PlotFigureBuilder.Panel(mapping: PlotMapping(viewport: viewport, frame: frame, xReversed: reversed), traceIndices: [index])
                }
            }
            return [PlotFigureBuilder.Panel(mapping: PlotMapping(viewport: viewport, frame: frame, xReversed: reversed), traceIndices: Array(items.indices))]
        }
        let frame = laidOut.frame
        let panels = laidOut.panels

        var marks: [PlotFigureBuilder.PeakMark] = []
        if peaks {
            for (index, item) in items.enumerated() {
                let span = item.spectrum.yRange.upperBound - item.spectrum.yRange.lowerBound
                for peak in item.spectrum.findPeaks(PeakSearchOptions(xRange: displayTransforms[index].dataXRange(in: visibleX), minimumProminence: 0.02 * span)) {
                    marks.append(.init(traceIndex: index, x: peak.position, fwhm: peak.width.map { $0.left...$0.right }))
                }
            }
        }

        var builder = PlotFigureBuilder(
            width: points.width, height: points.height, plotFrame: frame,
            panels: panels, traces: traces, offsets: offsets, showsGrid: !noGrid,
            xAxisTitle: Self.axisTitle(xUnit), yAxisTitle: yUnit.label,
            peaks: marks,
            fillsBackground: !transparent
        )
        builder.xOffsets = xOffsets
        builder.fillsUnderTraces = arrangement == .waterfall && waterfall.fillsUnderTraces
        builder.lineWidth = lineThickness.thickness.lineWidth
        builder.showsSamplePoints = samplePoints
        builder.style = style.style
        builder.peakLabelDigits = xUnit.positionFractionDigits
        builder.plotStyle = plotStyle
        // Top-left inside the plot when it fits there, else in columns beside it;
        // after the style, so the box is sized in the legend's font.
        // Stacked panels name their spectra instead, as the app's plot does.
        if legend, !(arrangement == .stacked && items.count > 1) { builder.placeLegend() }
        addSavedLayers(to: &builder, set: set, axisUnit: xUnit, context: context)
        if !noNotes, plotStyle.showsNotes != false {
            builder.textNotes = set.items.enumerated().flatMap { index, item -> [PlotFigureBuilder.TextNote] in
                guard let projectIndex = item.projectIndex, let entryID = item.entryID,
                      set.projects[projectIndex].project.entry(id: entryID) != nil else { return [] }
                return set.projects[projectIndex].project.annotations.compactMap { note in
                    guard note.entryID == entryID,
                          let x = note.plottedX(transform: item.annotationXTransform, axis: xUnit) else { return nil }
                    return .init(traceIndex: index, x: x, text: note.text)
                }
            }
        }
        let scene = builder.build()
        let palette: FigurePalette = dark ? .dark : .light
        let file: Data
        switch format {
        case .svg: file = SVGWriter(palette: palette).data(for: scene, title: title)
        case .pdf: file = PDFWriter(palette: palette).data(for: scene, title: title)
        case .png, .tiff, .jpeg, .bmp:
            if figureSize.isResolutionAdjusted {
                context.warn("Bitmaps are \(Int(FigureSize.dpiRange.lowerBound)) to \(Int(FigureSize.dpiRange.upperBound)) dpi and at most \(FigureSize.maxPixelCount / 1_000_000) megapixels; this one is written at \(Int(figureSize.effectiveDPI.rounded())) dpi.")
            }
            if transparent, !format.hasAlpha { context.warn("\(format.rawValue.uppercased()) has no transparency; the background is white.") }
            file = try FigureRasterizer.data(for: scene, format: format, palette: palette, size: figureSize, transparent: transparent, quality: quality)
        }
        if let output, output != "-" {
            try FileWriting.write(file, to: context.url(for: output))
        } else {
            context.write(file)
        }
    }

    /// The figure size from --size, --aspect, --width and --height. A shape sets the
    /// height from the width, or the width from --height when only that is given.
    /// `rescaled` is true when a shape had to scale the typed side into 72–4000 pt.
    func resolvedSize() throws -> (size: FigureSize, rescaled: Bool) {
        let preset = size.size.converted(to: unit.unit)
        let typed = FigureSize(width: width ?? preset.width, height: height ?? preset.height, unit: unit.unit, dpi: dpi)
        let shape = aspect.map(\.shape) ?? (height == nil ? FigureAspect.default : nil)
        guard let shape else { return (typed, false) }
        if width != nil, height != nil {
            throw CLIError("--aspect sets one side from the other; give --width or --height, not both.")
        }
        let keepsHeight = width == nil && height != nil
        let shaped = keepsHeight ? shape.keepingHeight(of: typed) : shape.keepingWidth(of: typed)
        let kept = keepsHeight ? (typed.height, shaped.height) : (typed.width, shaped.width)
        return (shaped, abs(kept.0 - kept.1) > 1e-9)
    }

    /// The project entry a spectrum was read from, or nil for a file.
    func savedEntry(_ item: LoadedSpectrum, in set: InputSet) -> SpectrumEntry? {
        guard let index = item.projectIndex, let id = item.entryID else { return nil }
        return set.projects[index].project.entry(id: id)
    }

    /// The fit and band labels a project saved for the plotted spectra, as the app
    /// draws the focused spectrum's: the first plotted entry with a fit, and the first
    /// with band assignments, since the plot shows one of each.
    /// Fits and band labels are stored in their spectrum's x unit and in cm⁻¹, so each
    /// is drawn only on an axis in that unit.
    func addSavedLayers(to builder: inout PlotFigureBuilder, set: InputSet, axisUnit: XUnit, context: CLIContext) {
        func saved(_ item: LoadedSpectrum) -> (project: Project, entry: SpectrumEntry)? {
            guard let index = item.projectIndex, let id = item.entryID else { return nil }
            let project = set.projects[index].project
            return project.entry(id: id).map { (project, $0) }
        }
        if !noFit {
            // The project's last fit for an entry is the one the app restores.
            let fits = set.items.enumerated().compactMap { index, item -> (Int, LoadedSpectrum, FitResult, Project)? in
                guard let found = saved(item), let fit = found.project.fitResults.last(where: { $0.entryID == found.entry.id }) else { return nil }
                return (index, item, fit, found.project)
            }
            // Stored coefficients stay in their recorded units after processing.
            // Only an unchanged legacy result can borrow its trace's current units.
            let drawable = fits.compactMap { candidate -> (Int, LoadedSpectrum, FitResult, Project, XUnit, YUnit)? in
                let (index, item, fit, project) = candidate
                let stale = fit.isStale(in: project)
                guard let fitXUnit = fit.xUnit ?? (stale ? nil : item.spectrum.xUnit),
                      let fitYUnit = fit.yUnit ?? (stale ? nil : item.spectrum.yUnit) else {
                    context.warn("The fit of \(item.name) is not drawn: its original units were not recorded and the spectrum has changed.")
                    return nil
                }
                guard fitXUnit == axisUnit else {
                    context.warn("The fit of \(item.name) is not drawn: it is in \(fitXUnit.symbol) and the figure's x axis in \(axisUnit.symbol).")
                    return nil
                }
                guard fitYUnit == item.spectrum.yUnit || YAxisConversion.canConvert(from: fitYUnit, to: item.spectrum.yUnit) else {
                    context.warn("The fit of \(item.name) is not drawn: its \(fitYUnit.exportTitle) values cannot be converted to the trace's \(item.spectrum.yUnit.exportTitle).")
                    return nil
                }
                return (index, item, fit, project, fitXUnit, fitYUnit)
            }
            if let first = drawable.first {
                let (index, item, fit, project, fitXUnit, fitYUnit) = first
                // Convert the stored fit curves to the trace's displayed y unit.
                builder.fit = PlotFigureBuilder.FitLayer(
                    saved: fit, traceIndex: index, xUnit: fitXUnit, fitUnit: fitYUnit, displayUnit: item.spectrum.yUnit
                )
                // Against the effective revision, so a changed Combine operand counts.
                if fit.isStale(in: project) {
                    context.warn("The fit of \(item.name) was made before its latest processing change.")
                }
                if drawable.count > 1 { context.warn("Only the fit of \(item.name) is drawn; a figure shows one fit.") }
            }
        }
        if !noBands {
            let labelled = set.items.enumerated().compactMap { index, item -> (Int, LoadedSpectrum, [BandAssignment], [MarkerSet])? in
                guard let found = saved(item) else { return nil }
                // Under either id: the app saves by spectrum id, the CLI by entry id.
                let assignments = found.project.assignments.filter(found.entry.owns)
                return assignments.isEmpty ? nil : (index, item, assignments, found.project.markerSets)
            }
            if !labelled.isEmpty, axisUnit != .wavenumber {
                context.warn("Band labels are not drawn: they are placed in cm⁻¹ and the figure's x axis is in \(axisUnit.symbol).")
            } else if let first = labelled.first {
                let (index, item, assignments, markerSets) = first
                let visibility = bandVisibility(saved: saved(item)?.project.viewSettings.bandHighlights ?? .allShown,
                                                assignments: assignments, context: context)
                let layers = PlotFigureBuilder.bandLayers(for: assignments, markerSets: markerSets, traceIndex: index, visibility: visibility)
                if layers.labels == nil {
                    context.warn("No band labels of \(item.name) are drawn: every group is hidden. --show-hidden-groups draws them.")
                }
                builder.bandShades = layers.shades
                builder.bandLabels = layers.labels
                builder.showsBandKey = !noBandKey
                if labelled.count > 1 { context.warn("Only the band labels of \(item.name) are drawn; a figure shows one spectrum's.") }
            }
        }
    }

    /// Which band groups are drawn: the project's saved choice (unless
    /// --show-hidden-groups) plus each --hide-group, matched to a rule id or, ignoring
    /// case, to a group name.
    func bandVisibility(saved: BandHighlightVisibility, assignments: [BandAssignment], context: CLIContext) -> BandHighlightVisibility {
        var visibility = showHiddenGroups ? BandHighlightVisibility.allShown : saved
        for name in hideGroups {
            let matches = assignments.filter { row in
                row.ruleID == name || row.groupName.compare(name, options: .caseInsensitive) == .orderedSame
            }
            if matches.isEmpty { context.warn("--hide-group \(name) matches no band group of this spectrum.") }
            for row in matches { visibility.setHidden(true, groupID: row.ruleID ?? row.id.uuidString) }
        }
        return visibility
    }

    /// The band of a mean of replicates, drawn in the spectrum's own y unit (figures
    /// do not convert y) on the figure's x axis. Nil for other spectra and --replicate-band none.
    func replicateBand(of item: LoadedSpectrum, axis: XUnit) -> PlotFigureBuilder.TraceBand? {
        guard let statistics = item.currentReplicates else { return nil }
        let kind: ReplicateBand
        switch replicateBand {
        case .ci: kind = .confidence(level: statistics.confidenceLevel)
        case .sd: kind = .standardDeviation
        case .none: return nil
        }
        return statistics.displayedBand(kind, axis: axis, yUnit: item.spectrum.yUnit)
    }

    static func axisTitle(_ unit: XUnit) -> String {
        switch unit {
        case .wavenumber: "Wavenumber (cm⁻¹)"
        case .wavelengthNanometers: "Wavelength (nm)"
        case .wavelengthMicrometers: "Wavelength (µm)"
        case .ramanShift: "Raman shift (cm⁻¹)"
        case .pixel: "Pixel"
        case .electronVolts: "Energy (eV)"
        case .kiloElectronVolts: "Energy (keV)"
        case .terahertz: "Frequency (THz)"
        }
    }
}
