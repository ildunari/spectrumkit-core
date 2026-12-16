import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit peaks`: pick peaks.
struct PeaksCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "peaks",
        abstract: "Find peaks: position, height, prominence and FWHM.",
        discussion: """
        Peaks point up for absorbance and down for %T unless --direction says otherwise. \
        Without --min-prominence, peaks smaller than 2% of the spectrum's y span are \
        ignored so noise does not count. With a project input and --save, the peak \
        list is stored on each spectrum, replacing its previous one. --spectragryph picks \
        peaks the way Spectragryph 1.2.16.1's Analyze > Peaks & FWHM does instead (bands \
        as maxima of absorbance, --threshold-percent of the y span, a 40-point search \
        window); --range and --limit still apply there, the other filters do not. \
        --near picks one peak per position the way the plot's Pick Peak tool does: the \
        most prominent top within --near-window of it, however small; --direction, \
        --base-reach and --limit apply there, the other filters do not.
        """
    )

    @OptionGroup var input: InputOptions

    @Option(help: "maxima or minima. Default: minima for %T, maxima otherwise.")
    var direction: DirectionArgument?

    @Option(help: "Search only this x range, as low:high.")
    var range: RangeArgument?

    @Option(name: .customLong("min-prominence"), help: "Smallest prominence to keep, in y units. Default: 2% of the y span.")
    var minProminence: Double?

    @Option(name: .customLong("min-distance"), help: "Thin out peaks closer than this in x, keeping the taller.")
    var minDistance: Double?

    @Option(help: "Ignore maxima below (minima above) this y value.")
    var threshold: Double?

    @Option(name: .customLong("half-height-from"), help: "Measure FWHM from this fixed y (e.g. 0 for baseline-corrected absorbance) instead of the prominence base.")
    var halfHeightFrom: Double?

    @Option(name: .customLong("base-reach"), help: "Look for each peak's bases only this far from it in x when measuring prominence, bases and FWHM (the app uses 4% of the x span). Peaks are still picked on the unbounded prominence.")
    var baseReach: Double?

    @Flag(name: .customLong("no-refine"), help: "Report the sampled top point instead of the parabola vertex.")
    var noRefine = false

    @Option(help: "Keep only the N most prominent peaks per spectrum.")
    var limit: Int?

    @Flag(help: "Pick peaks like Spectragryph 1.2.16.1's Analyze > Peaks & FWHM.")
    var spectragryph = false

    @Option(name: .customLong("threshold-percent"), help: "With --spectragryph: keep peaks above this % of the y span. Default: 5.")
    var thresholdPercent: Double?

    @Option(name: .customLong("search-radius"), help: "With --spectragryph: comparison window half-width in points. Default: 40.")
    var searchRadius: Int?

    @Flag(help: "With --spectragryph: Spectragryph's \"inverted\" box. Finds dips instead of peaks, so %T maxima on a transmittance spectrum.")
    var inverted = false

    @Option(help: "Pick the peak at this x, like the app's Pick Peak tool. Repeat for more peaks.")
    var near: [Double] = []

    @Option(name: .customLong("near-window"), help: "With --near: how far either side of each position, in x units, the peak's top may be. Default: 0.5% of the x span.")
    var nearWindow: Double?

    @Flag(help: "Store the peak list in the input project.")
    var save = false

    @OptionGroup var output: OutputOptions

    struct Peak: Encodable {
        var position: Double
        var height: Double
        var prominence: Double
        var fwhm: Double?
        var halfHeightLeft: Double?
        var halfHeightRight: Double?
        var leftBase: Double
        var rightBase: Double
        var direction: PeakDirection
        var index: Int
    }

    struct SpectrumPeaks: Encodable {
        var spectrum: String
        var entryID: UUID?
        var xUnit: XUnit
        var yUnit: YUnit
        var peaks: [Peak]
    }

    func options(for spectrum: Spectrum) -> PeakSearchOptions {
        let span = spectrum.yRange.upperBound - spectrum.yRange.lowerBound
        return PeakSearchOptions(
            direction: direction?.direction,
            xRange: range?.range,
            minimumProminence: minProminence ?? 0.02 * span,
            minimumDistance: minDistance ?? 0,
            threshold: threshold,
            halfHeightReference: halfHeightFrom.map { .baseline($0) } ?? .prominenceBase,
            refinesPosition: !noRefine,
            baseReach: baseReach
        )
    }

    /// One peak per `--near` position, in ascending x; a position with no top in its
    /// window adds nothing, and two positions finding the same top add it once.
    func peaksNear(in spectrum: Spectrum) -> [PeakResult] {
        let half = nearWindow ?? 0.005 * (spectrum.xRange.upperBound - spectrum.xRange.lowerBound)
        var found: [PeakResult] = []
        for x in near {
            guard let peak = spectrum.peak(near: x, within: (x - half)...(x + half), direction: direction?.direction, baseReach: baseReach),
                  !found.contains(where: { $0.index == peak.index }) else { continue }
            found.append(peak)
        }
        return found.sorted { $0.position < $1.position }
    }

    func execute(in context: CLIContext) throws {
        var set = try input.load(in: context)
        if save && set.projects.isEmpty { throw CLIError("--save needs a .spectrumkit project input.") }
        var results: [SpectrumPeaks] = []
        if let limit, limit < 0 {
            throw CLIError("--limit must be 0 or more (0 keeps no peaks); got \(limit).")
        }
        if !near.isEmpty && spectragryph { throw CLIError("--near cannot be combined with --spectragryph.") }
        if !spectragryph, thresholdPercent != nil || searchRadius != nil || inverted {
            throw CLIError("--threshold-percent, --search-radius and --inverted require --spectragryph.")
        }
        if near.isEmpty, nearWindow != nil {
            throw CLIError("--near-window requires --near.")
        }
        if spectragryph, direction != nil || minProminence != nil || minDistance != nil || threshold != nil
            || halfHeightFrom != nil || baseReach != nil || noRefine {
            throw CLIError("--spectragryph only supports --range, --limit, --threshold-percent, --search-radius and --inverted.")
        }
        if !near.isEmpty, range != nil || minProminence != nil || minDistance != nil || threshold != nil
            || halfHeightFrom != nil || noRefine {
            throw CLIError("--near only supports --near-window, --direction, --base-reach and --limit.")
        }
        if let thresholdPercent, !(thresholdPercent.isFinite && (0...100).contains(thresholdPercent)) {
            throw CLIError("--threshold-percent must be a finite number from 0 to 100; got \(Format.number(thresholdPercent)).")
        }
        if let searchRadius, searchRadius < 1 {
            throw CLIError("--search-radius must be at least 1; got \(searchRadius).")
        }
        if let minProminence, !(minProminence.isFinite && minProminence >= 0) {
            throw CLIError("--min-prominence must be a finite number of 0 or more; got \(Format.number(minProminence)).")
        }
        if let minDistance, !(minDistance.isFinite && minDistance >= 0) {
            throw CLIError("--min-distance must be a finite distance of 0 or more; got \(Format.number(minDistance)).")
        }
        if let threshold, !threshold.isFinite {
            throw CLIError("--threshold must be a finite number; got \(Format.number(threshold)).")
        }
        if let halfHeightFrom, !halfHeightFrom.isFinite {
            throw CLIError("--half-height-from must be a finite number; got \(Format.number(halfHeightFrom)).")
        }
        if let baseReach, !(baseReach.isFinite && baseReach >= 0) {
            throw CLIError("--base-reach must be a finite distance of 0 or more; got \(Format.number(baseReach)).")
        }
        if let bad = near.first(where: { !$0.isFinite }) {
            throw CLIError("--near must be a finite x value; got \(Format.number(bad)).")
        }
        if let nearWindow, !(nearWindow > 0 && nearWindow.isFinite) {
            throw CLIError("--near-window must be a finite number greater than 0; got \(Format.number(nearWindow)).")
        }
        for item in set.items {
            var found = if !near.isEmpty {
                peaksNear(in: item.spectrum)
            } else if spectragryph {
                item.spectrum.findPeaksLikeSpectragryph(.init(
                    thresholdPercent: thresholdPercent ?? 5, searchRadius: searchRadius ?? 40, xRange: range?.range,
                    inverted: inverted))
            } else {
                item.spectrum.findPeaks(options(for: item.spectrum))
            }
            if let limit { found = Self.mostProminent(found, limit: limit) }
            results.append(SpectrumPeaks(
                spectrum: item.name, entryID: item.entryID, xUnit: item.spectrum.xUnit, yUnit: item.spectrum.yUnit,
                peaks: found.map {
                    Peak(
                        position: $0.position, height: $0.height, prominence: $0.prominence, fwhm: $0.width?.fwhm,
                        halfHeightLeft: $0.width?.left, halfHeightRight: $0.width?.right,
                        leftBase: $0.leftBase, rightBase: $0.rightBase, direction: $0.direction, index: $0.index
                    )
                }
            ))
        }

        if save {
            for (item, result) in zip(set.items, results) {
                guard let projectIndex = item.projectIndex, let id = item.entryID,
                      let entry = set.projects[projectIndex].project.entries.first(where: { $0.id == id }) else { continue }
                var project = set.projects[projectIndex].project
                project.peakLists.removeAll { $0.entryID == id }
                project.peakLists.append(PeakList(
                    entryID: id, revision: project.effectiveRevision(of: id) ?? EffectiveRevision(historyRevision: entry.historyRevision),
                    peaks: result.peaks.map { PeakList.Peak(position: $0.position, height: $0.height, fwhm: $0.fwhm) },
                    xUnit: result.xUnit, yUnit: result.yUnit
                ))
                set.projects[projectIndex].project = project
            }
            for loaded in set.projects { try ProjectStore.write(loaded.project, to: loaded.url) }
        }

        switch output.format {
        case .csv, .tsv, .xlsx:
            let sources = results.map { result in
                PeakTableExport.Source(
                    spectrumName: result.spectrum, xUnit: result.xUnit, yUnit: result.yUnit,
                    peaks: result.peaks.map { PeakList.Peak(position: $0.position, height: $0.height, fwhm: $0.fwhm) }
                )
            }
            try output.emitTable("Peaks", in: context) { PeakTableExport.table(sources, format: $0) }
        default:
            let table = TextTable(
                header: ["Spectrum", "Position", "Height", "Prominence", "FWHM"],
                numericColumns: [1, 2, 3, 4], rows: results.flatMap { result in
                    result.peaks.map {
                        [result.spectrum, Format.number($0.position), Format.number($0.height), Format.number($0.prominence), Format.optional($0.fwhm)]
                    }
                }
            )
            try output.emit(results, tables: [table], in: context)
        }
    }
}

/// `spectrumkit integrate`: area and centroid over ranges.
struct IntegrateCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "integrate",
        abstract: "Integrate over x ranges: signed area against a zero or linear baseline, and centroid."
    )

    enum Baseline: String, ExpressibleByArgument, CaseIterable {
        case zero, linear

        var value: IntegrationBaseline { self == .zero ? .zero : .linear }
    }

    @OptionGroup var input: InputOptions

    @Option(name: .customLong("range"), help: "x range as low:high (repeatable).")
    var ranges: [RangeArgument] = []

    @Option(help: "zero (y = 0) or linear (straight line between the range ends).")
    var baseline: Baseline = .linear

    @Option(name: .customLong("covered-range"), help: "Acquired x window, low:high (repeatable). Never interpolates across windows.")
    var coveredRanges: [RangeArgument] = []

    @Flag(name: .customLong("measured-only"), help: "Allow partial coverage; sum measured intervals without filling or rescaling gaps.")
    var measuredOnly = false

    @OptionGroup var output: OutputOptions

    struct Row: Encodable {
        var spectrum: String
        var entryID: UUID?
        var requestedRange: [Double]
        var range: [Double]
        var baseline: IntegrationBaseline
        var baselineStart: Double
        var baselineEnd: Double
        var area: Double
        var centroid: Double?
        var coverage: IntegrationCoverage?
    }

    func validate() throws {
        guard !ranges.isEmpty else { throw ValidationError("Give at least one --range low:high.") }
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        var rows: [Row] = []
        for item in set.items {
            for range in ranges {
                let result: IntegrationResult
                do {
                    result = try item.spectrum.integrate(over: range.range, baseline: baseline.value,
                        coverage: coveredRanges.isEmpty ? nil : coveredRanges.map(\.range),
                        gapPolicy: measuredOnly ? .measuredOnly : .requireComplete)
                } catch {
                    throw CLIError("\(item.name): \(ErrorMessages.describe(error))")
                }
                rows.append(Row(
                    spectrum: item.name, entryID: item.entryID,
                    requestedRange: [range.range.lowerBound, range.range.upperBound],
                    range: [result.range.lowerBound, result.range.upperBound], baseline: result.baseline,
                    baselineStart: result.baselineStart, baselineEnd: result.baselineEnd,
                    area: result.area, centroid: result.centroid, coverage: result.coverage
                ))
            }
        }
        let table = TextTable(
            header: ["Spectrum", "From", "To", "Baseline", "Area", "Centroid", "Coverage"],
            numericColumns: [1, 2, 4, 5, 6], rows: rows.map {
                [$0.spectrum, Format.number($0.range[0]), Format.number($0.range[1]), $0.baseline.rawValue, Format.number($0.area), Format.optional($0.centroid), Format.optional($0.coverage?.fraction)]
            }
        )
        try output.emit(rows, tables: [table], in: context)
    }
}

/// `spectrumkit value`: read y at given x positions.
struct ValueCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "value",
        abstract: "Read each spectrum's y value at x positions (straight-line interpolation)."
    )

    @OptionGroup var input: InputOptions

    @Option(name: .customLong("at"), help: "x position (repeatable).")
    var positions: [Double] = []

    @OptionGroup var output: OutputOptions

    struct Row: Encodable {
        var spectrum: String
        var x: Double
        /// nil outside the spectrum.
        var y: Double?
    }

    func validate() throws {
        guard !positions.isEmpty else { throw ValidationError("Give at least one --at <x>.") }
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        var rows: [Row] = []
        for item in set.items {
            let readout = SpectrumReadout(item.spectrum)
            for (x, y) in zip(positions, readout.values(at: positions)) {
                rows.append(Row(spectrum: item.name, x: x, y: y))
            }
        }
        let table = TextTable(
            header: ["Spectrum", "X", "Y"],
            numericColumns: [1, 2], rows: rows.map { [$0.spectrum, Format.number($0.x), Format.optional($0.y)] }
        )
        try output.emit(rows, tables: [table], in: context)
    }
}

/// `spectrumkit similarity`: hit quality against a reference.
struct SimilarityCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "similarity",
        abstract: "Compare spectra with a reference by hit quality (squared correlation, 0 to 1).",
        discussion: "The first spectrum is the reference unless --reference is given."
    )

    @OptionGroup var input: InputOptions

    @Option(help: "Reference spectrum file. Default: the first input spectrum.")
    var reference: String?

    @Option(help: "Points on the shared wavenumber grid.")
    var points: Int = 1_024

    @Option(name: .customLong("min-overlap"), help: "Smallest shared range, in cm-1.")
    var minOverlap: Double = 200

    @OptionGroup var output: OutputOptions

    struct Row: Encodable {
        var reference: String
        var spectrum: String
        /// nil when the spectra overlap too little or one is flat.
        var hitQuality: Double?
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        let referenceSpectrum: Spectrum
        var others = set.items.map(\.spectrum)
        if let reference {
            let loaded = try InputSet.load([reference], entries: [], options: input.importOptions, context: context)
            referenceSpectrum = try loaded.single("--reference").spectrum
        } else {
            guard others.count >= 2 else {
                throw CLIError("Give at least two spectra, or one with --reference.")
            }
            referenceSpectrum = others.removeFirst()
        }
        let rows = others.map {
            Row(
                reference: referenceSpectrum.name, spectrum: $0.name,
                hitQuality: SpectralSimilarity.hitQuality(referenceSpectrum, $0, points: points, minimumOverlap: minOverlap)
            )
        }
        let table = TextTable(
            header: ["Reference", "Spectrum", "Hit quality"],
            numericColumns: [2], rows: rows.map { [$0.reference, $0.spectrum, Format.optional($0.hitQuality, digits: 4)] }
        )
        try output.emit(rows, tables: [table], in: context)
    }
}

extension PeaksCommand {
    /// The `limit` most prominent peaks, still in position order. Equal prominences
    /// keep the earlier one in the list, so the choice does not depend on sort stability.
    static func mostProminent(_ peaks: [PeakResult], limit: Int) -> [PeakResult] {
        guard peaks.count > limit else { return peaks }
        let ranked = peaks.indices.sorted { a, b in
            peaks[a].prominence != peaks[b].prominence ? peaks[a].prominence > peaks[b].prominence : a < b
        }
        return ranked.prefix(limit).sorted().map { peaks[$0] }
    }
}
