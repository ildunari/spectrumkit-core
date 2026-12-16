import Foundation

extension SeriesTable {
    /// Measures every band on every spectrum and summarizes each band over the series.
    ///
    /// Measurements reuse the existing analyses rather than repeating them: areas and
    /// centroids come from ``Spectrum/integrate(over:baseline:coverage:gapPolicy:)``
    /// (as the batch recipe's integrations), heights from ``Spectrum/measure(_:)``
    /// (as quantification), and positions and FWHM from ``Spectrum/findPeaks(_:)``
    /// restricted to the band, keeping its most prominent peak (as the batch
    /// recipe's strongest peak).
    ///
    /// - Throws: ``SeriesTableError`` when there is nothing to measure, a coordinate
    ///   or band is not finite, or the spectra mix x or y units.
    public static func build(
        _ members: [SeriesMember],
        axis: SeriesAxis,
        bands: [SeriesBand],
        options: SeriesTableOptions = SeriesTableOptions()
    ) throws(SeriesTableError) -> SeriesTable {
        guard let first = members.first else { throw .noSpectra }
        guard !bands.isEmpty else { throw .noBands }
        for band in bands {
            guard band.range.lowerBound.isFinite, band.range.upperBound.isFinite,
                  band.range.lowerBound < band.range.upperBound else { throw .invalidBand(name: band.name) }
        }
        for member in members where !member.coordinate.isFinite { throw .nonFiniteCoordinate(name: member.name) }
        let xUnits = uniqueInOrder(members.map(\.spectrum.xUnit.rawValue))
        let yUnits = uniqueInOrder(members.map(\.spectrum.yUnit.rawValue))
        guard xUnits.count == 1, yUnits.count == 1 else { throw .mixedUnits(x: xUnits, y: yUnits) }

        // Sort by coordinate; ties keep their input order.
        let ordered = members.enumerated()
            .sorted { ($0.element.coordinate, $0.offset) < ($1.element.coordinate, $1.offset) }
            .map(\.element)
        let rows = ordered.map { member in
            SeriesRow(
                spectrum: member.name, coordinate: member.coordinate,
                cells: bands.map { measure($0, on: member.spectrum, options: options) })
        }

        let summaries = bands.indices.map { index in
            summarize(band: bands[index], cells: rows.map { ($0.coordinate, $0.cells[index]) })
        }
        let duplicates = duplicateCoordinates(rows.map(\.coordinate))
        let spacing = spacing(of: rows.map(\.coordinate), tolerance: options.spacingTolerance)
        var flags: [SeriesFlag] = []
        if spacing.assessment == .nonUniform { flags.append(.nonUniformSpacing) }
        if !duplicates.isEmpty { flags.append(.duplicateCoordinates) }
        if first.spectrum.yUnit == .transmittancePercent || first.spectrum.yUnit == .reflectancePercent {
            flags.append(.transmittanceOrReflectance)
        }
        return SeriesTable(
            axis: axis, xUnit: first.spectrum.xUnit, yUnit: first.spectrum.yUnit, bands: bands, options: options,
            rows: rows, summaries: summaries, duplicateCoordinates: duplicates, spacing: spacing, flags: flags)
    }

    /// One band on one spectrum.
    static func measure(_ band: SeriesBand, on spectrum: Spectrum, options: SeriesTableOptions) -> SeriesCell {
        let available = spectrum.xRange
        guard band.range.overlaps(available) else { return .notAssessed(.bandOutsideData) }
        // A band only partly covered would give a clipped value that does not compare
        // with the whole band on other rows.
        guard available.lowerBound <= band.range.lowerBound, band.range.upperBound <= available.upperBound else {
            return .notAssessed(.bandPartlyOutsideData)
        }
        switch band.metric {
        case .area, .centroid:
            guard let integration = try? spectrum.integrate(over: band.range, baseline: band.baseline) else {
                return .notAssessed(.bandOutsideData)
            }
            guard integration.range == band.range else { return .notAssessed(.bandPartlyOutsideData) }
            if band.metric == .area { return .measured(integration.area) }
            return integration.centroid.map(SeriesCell.measured) ?? .notAssessed(.centroidUndefined)
        case .height:
            let quant = QuantBand(name: band.name, range: band.range, baseline: band.baseline, kind: .height, direction: band.direction)
            guard let measured = try? spectrum.measure(quant) else { return .notAssessed(.bandOutsideData) }
            guard !measured.clipped else { return .notAssessed(.bandPartlyOutsideData) }
            return .measured(measured.value)
        case .position, .fwhm:
            let percent = options.peakProminencePercent.isFinite ? max(options.peakProminencePercent, 0) : 5
            let peaks = spectrum.findPeaks(PeakSearchOptions(
                direction: band.direction,
                xRange: band.range,
                minimumProminence: RecipeRunner.ySpan(spectrum) * percent / 100,
                halfHeightReference: .prominenceBase,
                baseReach: PeakSearchOptions.defaultBaseReach(for: spectrum)
            ))
            guard let peak = peaks.max(by: { $0.prominence < $1.prominence }) else { return .notAssessed(.noPeakInBand) }
            if band.metric == .position { return .measured(peak.position) }
            return peak.width.map { .measured($0.fwhm) } ?? .notAssessed(.widthUndefined)
        }
    }

    private static func uniqueInOrder(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}
