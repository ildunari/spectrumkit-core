import Foundation

// Automatic starting components (D06: suggestions the user then edits). Seeds come
// from the peak picker: each picked peak becomes one component at its position,
// with its height and measured FWHM. Shoulders that do not form their own maximum
// are not suggested yet; the user adds those by hand (a second-derivative shoulder
// finder is a planned follow-up).

public struct FitSeedOptions: Sendable, Hashable {
    public var model: PeakModel
    /// Keep at most this many components, the most prominent first.
    public var maximumCount: Int
    /// Smallest prominence to seed from, in y units. `nil` uses 5 % of the y span
    /// inside the range.
    public var minimumProminence: Double?
    public var direction: PeakDirection?
    /// Match the baseline the fit will use. With `.none` on maxima, heights are
    /// measured from y = 0; on minima (such as %T or %R dips) or with a fitted
    /// baseline, heights are measured from each peak's prominence base so dips
    /// always seed with negative heights.
    public var baseline: FitBaseline

    public init(
        model: PeakModel = .gaussian,
        maximumCount: Int = 8,
        minimumProminence: Double? = nil,
        direction: PeakDirection? = nil,
        baseline: FitBaseline = .none
    ) {
        self.model = model
        self.maximumCount = maximumCount
        self.minimumProminence = minimumProminence
        self.direction = direction
        self.baseline = baseline
    }
}

extension PeakFitter {
    /// Suggested starting components for a fit of `spectrum` over `range`, sorted by
    /// position. Each has no locks and no bounds of its own.
    public static func suggestComponents(
        for spectrum: Spectrum,
        in range: ClosedRange<Double>,
        options: FitSeedOptions = FitSeedOptions()
    ) -> [FitComponent] {
        let inRange = zip(spectrum.xValues, spectrum.yValues).filter { range.contains($0.0) }
        guard inRange.count >= 3, options.maximumCount > 0 else { return [] }
        let ys = inRange.map(\.1)
        let span = (ys.max() ?? 0) - (ys.min() ?? 0)
        let spacing = medianSpacing(inRange.map(\.0)) ?? 1
        let direction = options.direction ?? .natural(for: spectrum.yUnit)

        let peaks = spectrum.findPeaks(
            PeakSearchOptions(
                direction: direction,
                xRange: range,
                minimumProminence: options.minimumProminence ?? 0.05 * span,
                minimumDistance: 2 * spacing,
                halfHeightReference: .prominenceBase
            )
        )
        let chosen = peaks
            .sorted { $0.prominence > $1.prominence }
            .prefix(options.maximumCount)
            .sorted { $0.position < $1.position }

        return chosen.map { peak in
            let height: Double
            if options.baseline == .none {
                height = (direction == .maxima || peak.height <= 0) ? peak.height : peak.height - peak.baseHeight
            } else {
                height = peak.height - peak.baseHeight
            }
            let fwhm = max(peak.width?.fwhm ?? 4 * spacing, 2 * spacing)
            var values: [FitParameter: Double] = [.center: peak.position, .height: height, .fwhm: fwhm]
            if options.model == .pseudoVoigt {
                values[.mixing] = 0.5
            }
            return FitComponent(model: options.model, values: values)
        }
    }
}
