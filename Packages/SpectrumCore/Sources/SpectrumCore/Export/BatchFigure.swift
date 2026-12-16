import Foundation

/// The figure a batch writes for its results: one processed spectrum with its
/// picked peaks marked, or every processed spectrum overlaid. Built with
/// ``PlotFigureBuilder``, so it looks like the app's exported figures.
public enum BatchFigure {
    /// A figure of `spectra` on one pair of axes, in the first one's units. Spectra
    /// in another x unit are converted onto that axis when they can be and left out
    /// otherwise. Spectra in another y unit (transmittance beside absorbance) are
    /// left out: one y axis cannot be labelled for both (``overlaid(_:)``). `peaks` marks positions on the first spectrum only: marks on an
    /// overlay of many spectra cannot be told apart. Nil when there is nothing to draw.
    public static func scene(
        _ spectra: [Spectrum],
        peaks: [PeakList.Peak] = [],
        title: String? = nil,
        size: FigureSize = .singleColumn,
        showsLegend: Bool? = nil
    ) -> FigureScene? {
        guard let first = spectra.first(where: { $0.pointCount > 1 }) else { return nil }
        let xUnit = first.xUnit
        let drawn = spectra.compactMap { spectrum -> Spectrum? in
            guard spectrum.pointCount > 1, spectrum.yValues.contains(where: \.isFinite) else { return nil }
            return compatibleOverlaySpectrum(spectrum, matching: first)
        }
        guard !drawn.isEmpty else { return nil }
        let traces = drawn.enumerated().map { index, spectrum in
            PlotFigureBuilder.Trace(name: spectrum.name, x: spectrum.xValues, y: spectrum.yValues,
                                    order: SampleOrder.detect(spectrum.xValues), styleIndex: index)
        }
        let finite = drawn.flatMap { $0.yValues.filter(\.isFinite) }
        guard let low = finite.min(), let high = finite.max() else { return nil }
        let x = drawn.dropFirst().reduce(drawn[0].xRange) { min($0.lowerBound, $1.xRange.lowerBound)...max($0.upperBound, $1.xRange.upperBound) }
        let points = size.points
        var plotStyle = PlotStyleSettings()
        if let title, !title.isEmpty {
            plotStyle.title = title
            plotStyle.showsTitle = true
        }
        let laidOut = PlotFigureBuilder.plotFrame(width: points.width, height: points.height, plotStyle: plotStyle) { frame in
            // A peak's marker and label need about 32 pt beyond the curve, above a
            // band or below a dip, or the tallest one would go unlabelled.
            let room = min(32 / max(frame.height, 1), 0.3)
            let viewport = PlotViewport.fitting(x: x, y: low...high, yPadding: peaks.isEmpty ? 0.05 : room / (1 - 2 * room))
            return [PlotFigureBuilder.Panel(
                mapping: PlotMapping(viewport: viewport, frame: frame, xReversed: xUnit.isConventionallyReversed),
                traceIndices: Array(traces.indices)
            )]
        }
        var builder = PlotFigureBuilder(
            width: points.width, height: points.height, plotFrame: laidOut.frame,
            panels: laidOut.panels, traces: traces,
            xAxisTitle: PlotXDisplay.axisTitle(for: xUnit), yAxisTitle: first.yUnit.label,
            peaks: drawn[0].id == first.id ? peaks.map { .init(traceIndex: 0, x: $0.position) } : [],
            fillsBackground: true
        )
        builder.style = .publication
        builder.peakLabelDigits = xUnit.positionFractionDigits
        builder.plotStyle = plotStyle
        // A legend of one name says nothing; a crowded one hides the spectra.
        if showsLegend ?? (drawn.count > 1 && drawn.count <= 12) { builder.placeLegend() }
        return builder.build()
    }

    /// How many of `spectra` an overlay leaves out because their y unit differs from
    /// the first drawable one's or their x unit cannot convert onto its axis, so the
    /// caller can say so.
    public static func leftOutOfOverlay(_ spectra: [Spectrum]) -> Int {
        guard let first = spectra.first(where: { $0.pointCount > 1 }) else { return 0 }
        return spectra.filter { compatibleOverlaySpectrum($0, matching: first) == nil }.count
    }

    private static func compatibleOverlaySpectrum(_ spectrum: Spectrum, matching first: Spectrum) -> Spectrum? {
        guard spectrum.yUnit == first.yUnit else { return nil }
        guard spectrum.xUnit != first.xUnit else { return spectrum }
        guard let resolved = PlotXDisplay.resolve(x: spectrum.xValues, y: spectrum.yValues, from: spectrum.xUnit, to: first.xUnit) else { return nil }
        return try? Spectrum(id: spectrum.id, name: spectrum.name, xValues: resolved.x, yValues: resolved.y, xUnit: first.xUnit, yUnit: spectrum.yUnit)
    }

    /// A file name for `name` that is safe in any folder: path separators and
    /// control characters become "_", and an empty name becomes "spectrum".
    public static func fileStem(for name: String) -> String {
        let cleaned = String(name.map { character -> Character in
            if character == "/" || character == "\\" || character == ":" { return "_" }
            if character.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return "_" }
            return character
        }).trimmingCharacters(in: .whitespaces)
        // "." and ".." name folders, and a leading dot hides the file.
        let stem = cleaned.drop { $0 == "." }
        return stem.isEmpty ? "spectrum" : String(stem)
    }
}
