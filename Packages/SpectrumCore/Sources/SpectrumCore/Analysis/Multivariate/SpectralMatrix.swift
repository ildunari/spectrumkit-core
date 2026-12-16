import Foundation

/// Spectra read onto one grid of channels, one row per spectrum, for a whole-spectrum
/// multivariate method (PCA now; mixture fitting later).
///
/// The grid is the first spectrum's x values inside the range and outside every
/// exclusion, ascending. Other spectra must have exactly those x values unless
/// interpolation was asked for (``PCAGridPolicy``); units are never converted.
struct SpectralMatrix {
    let grid: [Double]
    let rows: [[Double]]
    /// For each row, whether its spectrum was interpolated onto the grid.
    let interpolated: [Bool]

    struct Selection: Sendable, Hashable {
        var range: ClosedRange<Double>
        var excluded: [ClosedRange<Double>]

        func contains(_ x: Double) -> Bool {
            range.contains(x) && !excluded.contains { $0.contains(x) }
        }
    }

    init(
        _ spectra: [(name: String, spectrum: Spectrum)], selection: Selection, policy: PCAGridPolicy,
        pretreatment: PCARowPretreatment
    ) throws(PCAError) {
        let first = spectra[0].spectrum
        let grid = try Self.grid(from: first, name: spectra[0].name, selection: selection)
        var rows: [[Double]] = []
        var interpolated: [Bool] = []
        for item in spectra {
            if Task.isCancelled { throw .cancelled }
            let read = try Self.row(
                item.spectrum, name: item.name, grid: grid, selection: selection, policy: policy,
                xUnit: first.xUnit, yUnit: first.yUnit, pretreatment: pretreatment)
            rows.append(read.row)
            interpolated.append(read.interpolated)
        }
        self.grid = grid
        self.rows = rows
        self.interpolated = interpolated
    }

    /// The spectrum's x values inside `selection`, ascending; a repeated x is refused.
    static func grid(from spectrum: Spectrum, name: String, selection: Selection) throws(PCAError) -> [Double] {
        let sorted = SortedSamples(spectrum)
        var grid: [Double] = []
        for x in sorted.x where selection.contains(x) {
            if let last = grid.last, last == x { throw .duplicateX(name: name, x: x) }
            grid.append(x)
        }
        guard !grid.isEmpty else { throw .noChannels }
        return grid
    }

    /// One spectrum's values on `grid`, after the declared row pretreatment.
    static func row(
        _ spectrum: Spectrum, name: String, grid: [Double], selection: Selection, policy: PCAGridPolicy,
        xUnit: XUnit, yUnit: YUnit, pretreatment: PCARowPretreatment
    ) throws(PCAError) -> (row: [Double], interpolated: Bool) {
        guard spectrum.xUnit == xUnit, spectrum.yUnit == yUnit else {
            throw .unitMismatch(
                name: name, expected: "\(xUnit.symbol), \(yUnit.label)",
                found: "\(spectrum.xUnit.symbol), \(spectrum.yUnit.label)")
        }
        // Every step below (normalization, exact read, interpolation) wants ascending x,
        // so sort once here; a spectrum may store its points in any order.
        let sortedInput = SortedSamples(spectrum)
        let ascending: Spectrum
        do {
            ascending = try Spectrum(
                name: spectrum.name, xValues: sortedInput.x, yValues: sortedInput.y,
                xUnit: spectrum.xUnit, yUnit: spectrum.yUnit)
        } catch {
            throw .pretreatmentFailed(name: name, reason: "\(error)")
        }
        var source = ascending
        if case let .normalize(method) = pretreatment {
            // The normalization helpers clip their window to the spectrum, so a spectrum
            // that stops short of the window would get a different factor than the rest.
            if let window = normalizationWindow(method) {
                let have = spectrum.xRange
                let slack = max(have.upperBound - have.lowerBound, abs(have.lowerBound)) * 1e-12
                guard have.lowerBound <= window.lowerBound + slack, have.upperBound >= window.upperBound - slack else {
                    throw .pretreatmentFailed(
                        name: name,
                        reason: "it covers \(have.lowerBound)...\(have.upperBound), not the whole normalization range \(window.lowerBound)...\(window.upperBound)")
                }
            }
            do { source = try ascending.normalizedStoredValues(method) }
            catch { throw .pretreatmentFailed(name: name, reason: "\(error)") }
        }
        let needed = grid[0]...grid[grid.count - 1]
        let available = source.xRange
        // Rounding slack as Resample allows, so a grid end computed elsewhere still counts.
        let slack = max(available.upperBound - available.lowerBound, abs(available.lowerBound)) * 1e-12
        guard available.lowerBound <= needed.lowerBound + slack, available.upperBound >= needed.upperBound - slack else {
            throw .outsideModelGrid(name: name, needed: needed, available: available)
        }

        var row: [Double]
        var wasInterpolated = false
        if let exact = try exactRow(source, name: name, grid: grid, selection: selection) {
            row = exact
        } else {
            guard policy == .interpolate else {
                throw .gridMismatch(name: name, detail: mismatchDetail(source, grid: grid, selection: selection))
            }
            let resampled: Spectrum
            do { resampled = try source.resampled(onto: grid, method: .linear) }
            catch { throw .gridMismatch(name: name, detail: "it could not be interpolated: \(error)") }
            guard resampled.pointCount == grid.count else {
                throw .outsideModelGrid(name: name, needed: needed, available: available)
            }
            row = resampled.yValues
            wasInterpolated = true
        }
        if case .snv = pretreatment {
            do {
                let selected = try Spectrum(name: name, xValues: grid, yValues: row, xUnit: xUnit, yUnit: yUnit)
                row = try selected.standardNormalVariate().yValues
            } catch {
                throw .pretreatmentFailed(name: name, reason: "\(error)")
            }
        }
        guard row.allSatisfy(\.isFinite) else { throw .nonFiniteValue(name: name) }
        return (row, wasInterpolated)
    }

    /// The x interval a normalization measures over, or nil when it uses the whole spectrum.
    static func normalizationWindow(_ method: NormalizationMethod) -> ClosedRange<Double>? {
        switch method {
        case let .peak(range, _): range
        case let .peakNear(_, window, _): window
        case let .area(range, _, _): range
        case let .value(x, _): x...x
        }
    }

    /// The y values when the spectrum's points inside `selection` are exactly `grid`
    /// (each x within 1e-9 of the smallest grid spacing), else nil.
    private static func exactRow(
        _ spectrum: Spectrum, name: String, grid: [Double], selection: Selection
    ) throws(PCAError) -> [Double]? {
        let sorted = SortedSamples(spectrum)
        let tolerance = tolerance(grid)
        var values: [Double] = []
        var index = 0
        var previous: Double?
        for (x, y) in zip(sorted.x, sorted.y) where selection.contains(x) {
            if previous == x { throw .duplicateX(name: name, x: x) }
            previous = x
            guard index < grid.count, abs(grid[index] - x) <= tolerance else { return nil }
            values.append(y)
            index += 1
        }
        return index == grid.count ? values : nil
    }

    static func tolerance(_ grid: [Double]) -> Double {
        var spacing = Double.infinity
        for k in grid.indices.dropFirst() { spacing = min(spacing, grid[k] - grid[k - 1]) }
        return spacing.isFinite ? spacing * 1e-9 : max(abs(grid[0]), 1) * 1e-12
    }

    private static func mismatchDetail(_ spectrum: Spectrum, grid: [Double], selection: Selection) -> String {
        let inside = SortedSamples(spectrum).x.filter(selection.contains)
        if inside.count != grid.count {
            return "\(inside.count) points in the selected channels; the grid has \(grid.count)"
        }
        let tolerance = tolerance(grid)
        if let k = inside.indices.first(where: { abs(inside[$0] - grid[$0]) > tolerance }) {
            return "x = \(inside[k]) where the grid has \(grid[k])"
        }
        return "its x values differ from the grid"
    }
}
