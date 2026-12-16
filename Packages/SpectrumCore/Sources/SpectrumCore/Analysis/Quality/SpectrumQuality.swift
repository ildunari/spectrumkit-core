import Foundation

extension Spectrum {
    /// Quality indicators for one spectrum: possible saturation or clipping, low
    /// signal-to-noise, CO₂ and water-vapour interference (docs/roadmap.md, "Spectrum
    /// quality panel"). Fit checks are separate (``FitQuality``), since they need a fit.
    ///
    /// How each is measured:
    /// - Noise: the rms of white noise estimated from point-to-point roughness,
    ///   1.4826 × the median absolute deviation of the second differences, over √6.
    ///   Real bands are smooth over several points, so the median ignores them. The
    ///   atmospheric regions and saturated stretches are left out. The signal is the
    ///   spectrum's span (largest absorbance minus smallest).
    /// - Saturation: absorbance at or above `saturationAbsorbance` (2 A = 1 %T), %T at
    ///   or below 0, or a run of identical values at the band top (clipping).
    /// - CO₂: the size of the 2300–2390 cm⁻¹ feature above a straight line drawn
    ///   between 2255–2285 and 2395–2425 cm⁻¹, with its largest point within
    ///   2325–2375 cm⁻¹, both branches (2352–2380 and 2320–2348) at least 40% of it and
    ///   the stretch near 2300 cm⁻¹ back near the line. It must exceed both a multiple
    ///   of the noise and a fraction of the span.
    /// - Water vapour: fine structure (the spectrum minus a 15 cm⁻¹ cubic
    ///   Savitzky–Golay smooth) in 1400–1900 and 3550–3900 cm⁻¹ compared with the fine
    ///   structure elsewhere, by robust spread. Vapour lines are a few cm⁻¹ wide and
    ///   dense there, so they raise the spread of the whole stretch; condensed-phase
    ///   bands, tens of cm⁻¹ wide, mostly cancel. It must also be a set fraction of
    ///   the span: faint vapour is in most real spectra and does not matter.
    ///
    /// %T spectra are checked in absorbance, `A = 2 − log10(%T)`. Spectra on a
    /// wavelength axis are checked at the matching wavenumbers and regions are
    /// reported in their own unit. Arbitrary-unit spectra get no absorbance threshold.
    ///
    /// Without a noise estimate (too few usable points outside the atmospheric regions
    /// and saturated stretches, as on a spectrum covering only the amide region) the
    /// signal-to-noise and atmospheric checks cannot run, and the report says so in
    /// ``QualityReport/notAssessedReason`` instead of reading as clean.
    public func qualityReport(_ options: QualityOptions = QualityOptions()) -> QualityReport {
        let signal = QualitySignal(self)
        var indicators: [QualityIndicator] = []
        indicators += signal.saturation(options)

        let noise = signal.noise(saturationAbsorbance: options.saturationAbsorbance)
        let span = signal.span
        var ratio: Double?
        if let noise {
            // A flat trace has no signal (ratio 0), not infinite signal-to-noise. Flat
            // means every point, atmospheric regions included: a band there leaves
            // `span` at 0 on a noiseless baseline but is still signal.
            let isFlat = signal.fullSpan == 0
            ratio = noise > 0 ? span / noise : (isFlat ? 0 : .infinity)
            if isFlat {
                // A notice, not a warning: the panel no longer reads "Clean", and
                // constant traces used as blanks or test data do not flag a batch.
                indicators.append(QualityIndicator(
                    kind: .noise, severity: .notice,
                    explanation: "The spectrum is flat: every point has the same value, so there is no band to measure.",
                    value: 0))
            } else if let ratio, ratio < options.minimumSignalToNoise {
                indicators.append(QualityIndicator(
                    kind: .noise, severity: .warning,
                    explanation: "Signal-to-noise is about \(Self.round(ratio)): the largest band is \(Self.number(span)) \(signal.unitName) and the rms noise \(Self.number(noise)). Below \(Self.round(options.minimumSignalToNoise)), weak bands, widths and fitted values are unreliable; averaging more scans helps.",
                    value: ratio))
            }
            if let co2 = signal.carbonDioxide(noise: noise, options) { indicators.append(co2) }
            if let water = signal.waterVapor(noise: noise, options) { indicators.append(water) }
        }
        indicators.sort { $0.severity > $1.severity }
        let reason = noise == nil ? signal.noiseUnavailableReason(saturationAbsorbance: options.saturationAbsorbance) : nil
        return QualityReport(indicators: indicators, noise: noise, signalToNoise: ratio, notAssessedReason: reason)
    }

    static func number(_ value: Double) -> String { String(format: "%.3g", value) }
    static func round(_ value: Double) -> String { String(format: "%.0f", value) }
}

/// A spectrum prepared for the checks: ascending x, absorbance-like values and
/// wavenumbers for the band regions.
struct QualitySignal {
    let spectrum: Spectrum
    /// The spectrum's own x and y, in ascending x.
    let x: [Double]
    let y: [Double]
    /// Absorbance for A and %T spectra (%T at or below 0 becomes +∞); y otherwise.
    let a: [Double]
    /// cm⁻¹ at each point, or nil when x is not a wavenumber or wavelength.
    let wavenumber: [Double]?
    /// Points the checks treat as saturated (not finite in `a`).
    let saturated: [Bool]

    init(_ spectrum: Spectrum) {
        self.spectrum = spectrum
        let samples = SortedSamples(spectrum)
        x = samples.x
        y = samples.y
        switch spectrum.yUnit {
        case .transmittancePercent: a = samples.y.map { $0 > 0 ? 2 - log10($0) : .infinity }
        case .absorbance, .arbitrary, .reflectancePercent, .kubelkaMunk: a = samples.y
        }
        saturated = a.map { !$0.isFinite }
        switch spectrum.xUnit {
        case .wavenumber: wavenumber = x
        case .wavelengthNanometers: wavenumber = x.allSatisfy { $0 > 0 } ? x.map { 1e7 / $0 } : nil
        case .wavelengthMicrometers: wavenumber = x.allSatisfy { $0 > 0 } ? x.map { 1e4 / $0 } : nil
        case .electronVolts, .kiloElectronVolts, .terahertz:
            wavenumber = XAxisConversion.convert(x, from: spectrum.xUnit, to: .wavenumber)
        // Raman shifts are not IR wavenumbers; the atmospheric checks do not apply.
        case .ramanShift, .pixel: wavenumber = nil
        }
    }

    /// Absorbance or %T. Intensity, reflectance and Kubelka–Munk values have no
    /// absorbance scale for the saturation and level checks.
    var hasAbsorbanceScale: Bool { YAxisConversion.canConvert(from: spectrum.yUnit, to: .absorbance) }

    var unitName: String {
        hasAbsorbanceScale ? "A" : (spectrum.yUnit == .reflectancePercent ? "%R" : "a.u.")
    }

    /// Largest minus smallest finite value, outside the atmospheric regions.
    var span: Double {
        let values = indices(excludingAtmosphere: true).map { a[$0] }
        guard let low = values.min(), let high = values.max() else { return 0 }
        return high - low
    }

    /// Like ``span`` but over every finite, unsaturated point.
    var fullSpan: Double {
        let values = indices(excludingAtmosphere: false).map { a[$0] }
        guard let low = values.min(), let high = values.max() else { return 0 }
        return high - low
    }

    /// Indices of finite points, optionally leaving out the CO₂ and water regions.
    func indices(excludingAtmosphere: Bool) -> [Int] {
        a.indices.filter { i in
            guard !saturated[i] else { return false }
            guard excludingAtmosphere, let wavenumber else { return true }
            return !Self.atmosphericRegions.contains { $0.contains(wavenumber[i]) }
        }
    }

    /// CO₂ and water-vapour regions in cm⁻¹, left out of the noise estimate.
    static let atmosphericRegions: [ClosedRange<Double>] = [1400...1900, 2255...2425, 3550...3900]

    // MARK: Noise

    /// Robust rms noise from second differences of consecutive kept points, in the
    /// units of `a`, or of `y` with `inOwnUnits` (what a fit residual is in).
    /// Points at or above `saturationAbsorbance` are left out as well: near total
    /// absorption the detector noise is not the spectrum's.
    func noise(saturationAbsorbance: Double? = nil, inOwnUnits: Bool = false) -> Double? {
        var kept = indices(excludingAtmosphere: true)
        if let saturationAbsorbance, hasAbsorbanceScale {
            kept = kept.filter { a[$0] < saturationAbsorbance }
        }
        return Self.roughness(inOwnUnits ? y : a, at: kept)
    }

    /// Why ``noise(saturationAbsorbance:inOwnUnits:)`` found no estimate, for the report.
    func noiseUnavailableReason(saturationAbsorbance: Double) -> String {
        var kept = indices(excludingAtmosphere: true)
        if hasAbsorbanceScale { kept = kept.filter { a[$0] < saturationAbsorbance } }
        let left = wavenumber == nil ? "unsaturated points" : "unsaturated points outside the CO₂ and water-vapour regions (1400–1900, 2255–2425 and 3550–3900 cm⁻¹)"
        let points = kept.count == 1 ? "1 point" : "\(kept.count) points"
        let checks = wavenumber == nil ? "signal-to-noise was not checked" : "signal-to-noise, CO₂ and water vapour were not checked"
        return "Only \(points) of \(a.count) are \(left), too few to estimate the noise (it needs at least ten in runs of consecutive points), so \(checks)."
    }

    /// `span` in the spectrum's own y unit.
    var ownSpan: Double {
        let values = indices(excludingAtmosphere: true).map { y[$0] }
        guard let low = values.min(), let high = values.max() else { return 0 }
        return high - low
    }

    /// 1.4826 · MAD(second differences) / √6 over runs of consecutive indices.
    static func roughness(_ values: [Double], at indices: [Int]) -> Double? {
        var differences: [Double] = []
        differences.reserveCapacity(indices.count)
        for k in 1..<max(1, indices.count - 1) {
            let (i, j, l) = (indices[k - 1], indices[k], indices[k + 1])
            guard j == i + 1, l == j + 1 else { continue }
            differences.append(values[i] - 2 * values[j] + values[l])
        }
        guard differences.count >= 8 else { return nil }
        let center = median(differences)
        let deviation = median(differences.map { abs($0 - center) })
        return 1.4826 * deviation / 6.0.squareRoot()
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    // MARK: Saturation

    func saturation(_ options: QualityOptions) -> [QualityIndicator] {
        var found: [QualityIndicator] = []
        if hasAbsorbanceScale {
            let over = a.map { !$0.isFinite || $0 >= options.saturationAbsorbance }
            let runs = Self.runs(over, joiningGaps: 2)
            if !runs.isEmpty {
                let finite = a.filter(\.isFinite)
                let top = finite.max() ?? 0
                let place = a.indices.max { (a[$0].isFinite ? a[$0] : .greatestFiniteMagnitude) < (a[$1].isFinite ? a[$1] : .greatestFiniteMagnitude) }!
                let reachesZero = saturated.contains(true)
                let level = reachesZero
                    ? "%T falls to 0 or below near \(position(place)): no light reached the detector there."
                    : "Absorbance reaches \(Spectrum.number(top)) (\(Spectrum.number(pow(10, 2 - top))) %T) near \(position(place))."
                found.append(QualityIndicator(
                    kind: .saturation, severity: .warning,
                    explanation: "\(level) At \(Spectrum.number(options.saturationAbsorbance)) A and above, less than \(Spectrum.number(pow(10, 2 - options.saturationAbsorbance))) % of the light gets through, so band tops flatten or turn noisy and their heights and areas are unreliable. A thinner sample or lower concentration avoids it.",
                    regions: runs.map(range(of:)),
                    value: reachesZero ? nil : top))
            }
        }
        if let clip = clippedTop(minimumRun: max(2, options.flatTopPoints)) {
            found.append(QualityIndicator(
                kind: .saturation, severity: .warning,
                explanation: "\(clip.count) points in a row sit at exactly \(Spectrum.number(y[clip.lowerBound])) \(spectrum.yUnit == .transmittancePercent ? "%T" : unitName) at the band top near \(position(clip.lowerBound)): the signal was probably clipped by the detector or by the export.",
                regions: [range(of: clip)],
                value: Double(clip.count)))
        }
        return found
    }

    /// Values oriented so absorption bands point upward: absorbance for A and %T,
    /// negated %R for reflectance (without converting %R to transmission or an A scale).
    private var bandOrientedValues: [Double] {
        spectrum.yUnit == .reflectancePercent ? y.map { -$0 } : a
    }

    /// The longest run of identical values at the top of the bands (the largest
    /// absorbance, the smallest %T or %R), when it has at least `minimumRun` points and
    /// the top stands at least half the span above the median.
    func clippedTop(minimumRun: Int) -> ClosedRange<Int>? {
        let values = bandOrientedValues
        let finite = values.indices.filter { !saturated[$0] }.map { values[$0] }
        guard let top = finite.max(), let bottom = finite.min(), top > bottom else { return nil }
        // A band top stands well above the typical level; a flat line or a plateau
        // filling most of the spectrum is not clipping.
        guard top - Self.median(finite) >= 0.5 * (top - bottom) else { return nil }
        var best: ClosedRange<Int>?
        var start: Int?
        for i in a.indices {
            let atTop = !saturated[i] && values[i] == top
            if atTop, start == nil { start = i }
            if !atTop || i == a.count - 1, let first = start {
                let last = atTop ? i : i - 1
                if last - first + 1 >= minimumRun, (best.map { last - first > $0.upperBound - $0.lowerBound } ?? true) {
                    best = first...last
                }
                start = nil
            }
        }
        return best
    }

    // MARK: Atmosphere

    func carbonDioxide(noise: Double, _ options: QualityOptions) -> QualityIndicator? {
        guard let wavenumber else { return nil }
        let values = bandOrientedValues
        func points(in range: ClosedRange<Double>) -> [Int] {
            values.indices.filter { range.contains(wavenumber[$0]) && !saturated[$0] }
        }
        let left = points(in: 2255...2285), right = points(in: 2395...2425), band = points(in: 2290...2390)
        guard left.count >= 3, right.count >= 3, band.count >= 5 else { return nil }
        let (x0, y0) = (Self.median(left.map { wavenumber[$0] }), Self.median(left.map { values[$0] }))
        let (x1, y1) = (Self.median(right.map { wavenumber[$0] }), Self.median(right.map { values[$0] }))
        let slope = (y1 - y0) / (x1 - x0)
        let residual = band.map { values[$0] - (y0 + slope * (wavenumber[$0] - x0)) }
        let peak = residual.indices.max { abs(residual[$0]) < abs(residual[$1]) }!
        let amplitude = abs(residual[peak])
        let at = wavenumber[band[peak]]
        let span = self.span
        let needed = max(options.atmosphericNoiseMultiple * noise, options.atmosphericFractionOfSignal * span)
        guard (2325...2375).contains(at), amplitude >= needed, amplitude > 0 else { return nil }
        // The CO₂ shape: both branches (R near 2360, P near 2340) and a return to the
        // line by 2300 cm⁻¹. A curved baseline bulges over the whole stretch instead.
        let sign: Double = residual[peak] > 0 ? 1 : -1
        func strongest(_ range: ClosedRange<Double>) -> Double {
            band.indices.filter { range.contains(wavenumber[band[$0]]) }.map { sign * residual[$0] }.max() ?? 0
        }
        let edge = band.indices.filter { (2290...2305).contains(wavenumber[band[$0]]) }.map { abs(residual[$0]) }
        guard strongest(2352...2380) >= 0.4 * amplitude, strongest(2320...2348) >= 0.4 * amplitude,
              edge.isEmpty || Self.median(edge) <= 0.35 * amplitude else { return nil }
        let direction = residual[peak] > 0
            ? "The beam held more CO₂ for the sample than for the background."
            : "The beam held less CO₂ for the sample than for the background, so it shows as a negative band."
        let fraction = span > 0 ? " and \(Spectrum.round(100 * amplitude / span))% of the largest band" : ""
        let noiseMultiple = noise > 0 ? " (\(Spectrum.round(amplitude / noise))× the noise\(fraction))" : ""
        return QualityIndicator(
            kind: .carbonDioxide,
            severity: span > 0 && amplitude >= 0.05 * span ? .warning : .notice,
            explanation: "A feature of \(Spectrum.number(amplitude)) \(unitName) sits near 2350 cm⁻¹\(noiseMultiple). \(direction) Bands overlapping 2300–2390 cm⁻¹ are affected; a fresh background or purging removes it. P–H and B–H stretches also absorb here.",
            regions: [ownUnits(2290...2390)],
            value: amplitude)
    }

    func waterVapor(noise: Double, _ options: QualityOptions) -> QualityIndicator? {
        guard let wavenumber, let fine = highPass(width: 15) else { return nil }
        let reference = fine.indices.filter { i in
            fine[i].isFinite && !Self.atmosphericRegions.contains { $0.contains(wavenumber[i]) }
        }
        guard reference.count >= 30, let base = Self.robustSpread(reference.map { fine[$0] }), base > 0 else { return nil }
        let span = self.span
        var flagged: [(range: ClosedRange<Double>, ratio: Double, size: Double)] = []
        for region in Self.waterRegions {
            let inside = fine.indices.filter { region.contains(wavenumber[$0]) && fine[$0].isFinite }
            guard inside.count >= 30, let spread = Self.robustSpread(inside.map { fine[$0] }) else { continue }
            let ratio = spread / base
            let size = span > 0 ? spread / span : 0
            if ratio >= options.waterRoughnessRatio, size >= options.waterFractionOfSignal {
                flagged.append((region, ratio, size))
            }
        }
        guard let worst = flagged.max(by: { $0.ratio < $1.ratio }) else { return nil }
        let names = flagged.map { "\(Spectrum.round($0.range.lowerBound))–\(Spectrum.round($0.range.upperBound)) cm⁻¹" }
            .joined(separator: " and ")
        return QualityIndicator(
            kind: .waterVapor,
            severity: worst.size >= 5 * options.waterFractionOfSignal ? .warning : .notice,
            explanation: "Fine structure in \(names) is \(String(format: "%.1f", worst.ratio))× what the rest of the spectrum shows, about \(String(format: "%.1f", 100 * worst.size))% of the largest band: the pattern of water-vapour lines. They put sharp spikes on bands there (amide I and II, C=O, O–H); a fresh background, purging, or subtracting a vapour spectrum removes them.",
            regions: flagged.map { ownUnits($0.range) },
            value: worst.ratio)
    }

    /// Water-vapour bending and stretching regions, in cm⁻¹.
    static let waterRegions: [ClosedRange<Double>] = [1400...1900, 3550...3900]

    /// 1.4826 × median absolute deviation: the standard deviation for normal data,
    /// unmoved by a minority of outliers.
    static func robustSpread(_ values: [Double]) -> Double? {
        guard values.count >= 8 else { return nil }
        let center = median(values)
        return 1.4826 * median(values.map { abs($0 - center) })
    }

    // MARK: Positions

    /// A cm⁻¹ range in the spectrum's own x unit.
    func ownUnits(_ range: ClosedRange<Double>) -> ClosedRange<Double> {
        switch spectrum.xUnit {
        // Only reached with `wavenumber` set, which these units never have.
        case .wavenumber, .ramanShift, .pixel: range
        case .wavelengthNanometers: (1e7 / range.upperBound)...(1e7 / range.lowerBound)
        case .wavelengthMicrometers: (1e4 / range.upperBound)...(1e4 / range.lowerBound)
        case .electronVolts, .kiloElectronVolts, .terahertz:
            XAxisConversion.convert(range, from: .wavenumber, to: spectrum.xUnit) ?? range
        }
    }

    func range(of run: ClosedRange<Int>) -> ClosedRange<Double> { x[run.lowerBound]...x[run.upperBound] }

    func position(_ index: Int) -> String {
        String(format: "%.\(spectrum.xUnit.positionFractionDigits)f", x[index]) + " " + spectrum.xUnit.symbol
    }

    /// Runs of `true`, with gaps of up to `joiningGaps` false points closed.
    static func runs(_ flags: [Bool], joiningGaps gap: Int) -> [ClosedRange<Int>] {
        var runs: [ClosedRange<Int>] = []
        for i in flags.indices where flags[i] {
            if let last = runs.last, i - last.upperBound <= gap + 1 {
                runs[runs.count - 1] = last.lowerBound...i
            } else {
                runs.append(i...i)
            }
        }
        return runs
    }
}
