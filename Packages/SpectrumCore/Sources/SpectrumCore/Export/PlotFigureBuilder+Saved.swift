import Foundation

// Fit and band layers built from what a project saved (`FitResult`,
// `BandAssignment`) rather than from the app's live Fit tab and band report, so
// `spectrumkit figure` draws a project's fit and band labels like the app's export.

extension PlotFigureBuilder.FitLayer {
    /// A saved fit drawn as the plot draws a finished one: components in plot order
    /// (`FitTableExport.ordered`), its fitted baseline, components and residual shown.
    public init(saved result: FitResult, traceIndex: Int, xUnit: XUnit, fitUnit: YUnit, displayUnit: YUnit) {
        self.init(
            traceIndex: traceIndex, fitUnit: fitUnit, displayUnit: displayUnit, range: result.range,
            components: FitTableExport.ordered(result.components, unit: xUnit), baseline: result.baseline,
            isFitted: true
        )
    }
}

extension PlotFigureBuilder.BandLabels {
    /// The letter a group goes by on the plot and in the groups card: A for the
    /// first, past Z its number (`BandLabelling.letter` in the app).
    public static func letter(_ index: Int) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return index < letters.count ? String(letters[index]) : "\(index + 1)"
    }
}

extension PlotFigureBuilder {
    /// Shading, lettered badges and numbered peaks for saved band assignments, as
    /// the plot shows a band report: groups lettered from high to low wavenumber,
    /// and the peaks they rest on (each assignment's location and supporting bands)
    /// numbered the same way. Each group takes the color of the marker set it was
    /// saved in (appears, unchanged, overlaps or a set the user made), looked up in
    /// `markerSets`; one with no set, or a set the project no longer has, takes the
    /// "found" marker. A peak takes the marker of the highest group resting on it.
    /// A range location stands for its midpoint. Groups `visibility` hides are left
    /// out; the others keep the letters and peak numbers they have with all shown.
    public static func bandLayers(
        for assignments: [BandAssignment], markerSets: [MarkerSet] = MarkerSet.defaults, traceIndex: Int?,
        visibility: BandHighlightVisibility = .allShown
    ) -> (shades: [BandShade], labels: BandLabels?) {
        func place(_ location: BandLocation) -> (extent: ClosedRange<Double>?, position: Double) {
            switch location {
            case .position(let x): (nil, x)
            case .range(let range): (range.upperBound > range.lowerBound ? range : nil, (range.lowerBound + range.upperBound) / 2)
            }
        }
        func marker(_ assignment: BandAssignment) -> FigureMarker {
            guard let set = markerSets.first(where: { $0.id == assignment.markerSetID }) else { return BandChange.found.figureMarker }
            return FigureMarker(set.color)
        }
        let ordered = assignments
            .map { (assignment: $0, id: $0.ruleID ?? $0.id.uuidString, place: place($0.location), marker: marker($0)) }
            .sorted { ($0.place.position, $1.id) > ($1.place.position, $0.id) }
        guard !ordered.isEmpty else { return ([], nil) }

        // Letters and peak numbers are given over every group, then hidden groups
        // are left out, so a figure names the groups the plot and the card do.
        let lettered = ordered.enumerated().map { index, item in (item: item, letter: BandLabels.letter(index)) }
        let peakNumbers = Dictionary(uniqueKeysWithValues: Set(ordered.flatMap { item in
            [item.place.position] + item.assignment.supportingBands.map { place($0).position }
        }).sorted(by: >).enumerated().map { ($0.element, $0.offset + 1) })
        let visible = lettered.filter { visibility.shows($0.item.id) }
        guard !visible.isEmpty else { return ([], nil) }

        let shades = visible.map { BandShade(extent: $0.item.place.extent, position: $0.item.place.position, marker: $0.item.marker) }
        let bands = visible.map { item, letter in
            BandLabels.Band(
                id: item.id, letter: letter, name: item.assignment.groupName, extent: item.place.extent,
                position: item.place.position, marker: item.marker, confidence: item.assignment.confidence ?? 1
            )
        }
        var peakMarkers: [Double: FigureMarker] = [:]
        for (item, _) in visible {
            let positions = [item.place.position] + item.assignment.supportingBands.map { place($0).position }
            for position in positions where peakMarkers[position] == nil { peakMarkers[position] = item.marker }
        }
        let peaks = peakMarkers.keys.sorted(by: >).map { position in
            BandLabels.Peak(number: peakNumbers[position] ?? 0, position: position, marker: peakMarkers[position])
        }
        return (shades, BandLabels(traceIndex: traceIndex, bands: bands, peaks: peaks))
    }
}
