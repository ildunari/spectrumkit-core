import Foundation

// Scoring: turns picked peaks into ranked, explained band-rule matches.
// The method, its constants and its limits are written out in SCORING.md next to
// this file. Confidence starts from how likely the group is before looking, and each
// expected band found or missing moves it, by how unlikely that band is to turn up by
// chance. On the labelled benchmark the percentages are calibrated (groups shown above
// 80% were present 93% of the time); for a new sample they remain an estimate, not a
// measured probability.

/// Scores every rule in a catalog against a list of peaks.
public struct BandRuleScorer: Sendable {
    public var catalog: BandRuleCatalog
    public var options: BandScoringOptions

    public init(catalog: BandRuleCatalog, options: BandScoringOptions = BandScoringOptions()) {
        self.catalog = catalog
        self.options = options
    }

    /// Scores the peaks.
    /// - Parameters:
    ///   - peaks: Peaks in cm⁻¹.
    ///   - coveredRange: The wavenumber range the spectrum was measured over. Bands
    ///     outside it count as not measured instead of missing. `nil` assumes the
    ///     spectrum covers every band.
    public func score(_ peaks: [ObservedBand], coveredRange: ClosedRange<Double>? = nil) -> BandRuleReport {
        let peaks = peaks.filter { $0.position.isFinite }.sorted { $0.position < $1.position }
        let strongest = referenceStrength(peaks)
        var matches = catalog.rules.compactMap { rule in
            evaluate(rule, peaks: peaks, strongest: strongest, coveredRange: coveredRange)
        }
        explainAway(&matches)
        resolveConflicts(&matches)
        matches.removeAll { $0.confidence < options.minimumConfidence }
        matches.sort {
            ($0.confidence, $0.explainedWeight, $1.rule.id) > ($1.confidence, $1.explainedWeight, $0.rule.id)
        }

        let used = Set(matches.flatMap { $0.evidence.compactMap(\.peak) })
        return BandRuleReport(
            matches: matches,
            peaks: peaks,
            unassignedPeaks: peaks.filter { !used.contains($0) },
            catalogVersion: catalog.catalogVersion
        )
    }

    /// The strongest peak inside ``BandScoringOptions/referenceRange`` and outside
    /// ``BandScoringOptions/referenceExclusion``, or the strongest of all when none is.
    func referenceStrength(_ peaks: [ObservedBand]) -> Double {
        let reference = peaks.filter {
            options.referenceRange.contains($0.position) && !options.referenceExclusion.contains($0.position)
        }
        return (reference.isEmpty ? peaks : reference).map(\.strength).max() ?? 0
    }

    // MARK: - One rule

    func evaluate(
        _ rule: BandRule,
        peaks: [ObservedBand],
        strongest: Double,
        coveredRange: ClosedRange<Double>?
    ) -> BandRuleMatch? {
        // Primary bands first, so the strongest evidence gets first pick of the peaks;
        // within a rule each peak serves at most one band.
        let order = rule.bands.indices.sorted { (rule.bands[$0].role == .primary ? 0 : 1, $0) < (rule.bands[$1].role == .primary ? 0 : 1, $1) }
        var evidence = [BandEvidence?](repeating: nil, count: rule.bands.count)
        var taken: Set<ObservedBand> = []

        for index in order {
            let band = rule.bands[index]
            if let covered = coveredRange, !covered.overlaps(band.range) {
                if band.role == .primary { return nil }
                evidence[index] = notMeasured(band)
                continue
            }
            let best = peaks
                .filter { !taken.contains($0) }
                .map { candidate(band, $0, strongest: strongest) }
                .filter { $0.score >= options.minimumBandScore }
                .max { Self.ranking($0, band) < Self.ranking($1, band) }
            if let best {
                taken.insert(best.peak!)
                evidence[index] = best
            } else {
                if band.role == .primary { return nil }
                evidence[index] = missing(band)
            }
        }

        let all = evidence.compactMap { $0 }.map(weigh)
        var match = BandRuleMatch(
            rule: rule,
            confidence: 0,
            baseConfidence: 0,
            explainedWeight: all.filter { $0.status != .notMeasured }.reduce(0) { $0 + $1.band.weight * $1.score },
            evidence: all,
            alternatives: [],
            isPenalized: false,
            explanation: []
        )
        settle(&match)
        return match
    }

    /// Turns a match's band evidence into its confidence and explanation: the prior
    /// odds times each band's odds factor, as a probability, held at
    /// ``BandScoringOptions/singleBandCap`` when only one band was found.
    func settle(_ match: inout BandRuleMatch) {
        let prior = match.rule.prior ?? options.prior
        let logOdds = log(prior / (1 - prior)) + match.evidence.reduce(0) { $0 + $1.evidence }
        var base = 1 / (1 + exp(-logOdds))
        let capped = match.foundCount <= 1 && base > options.singleBandCap
        if capped { base = options.singleBandCap }
        match.baseConfidence = base
        match.confidence = base
        match.explanation = [summary(match)] + match.evidence.map(\.explanation)
        if capped {
            match.explanation.append("Only one expected band was found, so confidence is held at \(Self.pct(options.singleBandCap)) however well it fits.")
        }
    }

    // MARK: - Explaining away

    /// A peak that a more confident group already uses says less about this one.
    /// For each found supporting band whose peak a match with higher confidence also
    /// uses (for any band), the band's positive evidence is multiplied by 1 − that
    /// match's confidence. Shared primary bands are left to conflicts. Confidences from before this step are used throughout, so the
    /// order of rules does not matter. Negative evidence (a poorly fitting band) is
    /// left as it is.
    func explainAway(_ matches: inout [BandRuleMatch]) {
        let snapshot = matches
        for i in matches.indices {
            let own = snapshot[i].baseConfidence
            var changed = false
            for b in matches[i].evidence.indices {
                let band = matches[i].evidence[b]
                guard band.band.role == .supporting, band.status == .found, band.evidence > 0, let peak = band.peak else { continue }
                let better = snapshot.enumerated()
                    .filter { $0.offset != i && $0.element.baseConfidence > own && $0.element.evidence.contains { $0.peak == peak } }
                    .max { $0.element.baseConfidence < $1.element.baseConfidence }?.element
                guard let better else { continue }
                matches[i].evidence[b].evidence *= 1 - better.baseConfidence
                matches[i].evidence[b].explainedBy = better.rule.id
                matches[i].evidence[b].explanation += " \(better.rule.group) (\(Self.pct(better.baseConfidence))) already accounts for this peak, so it counts for less here."
                changed = true
            }
            if changed { settle(&matches[i]) }
        }
    }

    /// Sets how much a band counts. A group's band is seen with probability
    /// q = 0.5 + 0.4 × weight (0.9 for a primary band, 0.7 for a default supporting
    /// one); a peak turns up there by chance with probability p from the background.
    /// A found band multiplies the odds by (q + p − qp) / p, a missing one by 1 − q, and
    /// a partly fitting one (band score s) by the first to the power s and the second to
    /// the power 1 − s.
    func weigh(_ evidence: BandEvidence) -> BandEvidence {
        var evidence = evidence
        guard evidence.status != .notMeasured else { return evidence }
        let p = options.background.chance(of: evidence.band, strength: evidence.relativeStrength.map { min($0, options.strengthCreditCap) }, positionTolerance: options.positionTolerance)
        let q = min(0.95, max(0.05, 0.5 + 0.4 * evidence.band.weight))
        let foundOdds = log((q + p - q * p) / p)
        let missingOdds = log(1 - q)
        evidence.chance = p
        if evidence.status == .found {
            evidence.evidence = evidence.score * foundOdds + (1 - evidence.score) * missingOdds
            evidence.explanation += " A peak like this turns up by chance in about \(Self.pct(p)) of spectra"
                + (evidence.evidence >= 0 ? "." : ", and this one fits poorly, so it counts against the group.")
        } else {
            evidence.evidence = missingOdds
        }
        return evidence
    }

    func candidate(_ band: ExpectedBand, _ peak: ObservedBand, strongest: Double) -> BandEvidence {
        let distance = band.range.distance(to: peak.position)
        let positionScore = max(0, 1 - distance / options.positionTolerance)
        let relative = strongest > 0 ? peak.strength / strongest : nil
        let strengthScore = strengthFactor(band.strength, relative: relative)
        let widthScore = widthFactor(band.width, fwhm: peak.fwhm)
        let score = positionScore * strengthScore * widthScore

        var parts: [String] = []
        if distance == 0 {
            parts.append("peak at \(Self.wn(peak.position)) cm⁻¹ is inside the range")
        } else {
            let side = peak.position < band.range.lowerBound ? "below" : "above"
            parts.append("peak at \(Self.wn(peak.position)) cm⁻¹ is \(Self.wn(distance)) cm⁻¹ \(side) the range (position \(Self.pct(positionScore)))")
        }
        if let relative, band.strength != .variable {
            let fits = strengthScore >= 1 ? "fits" : "is weak for"
            parts.append("strength \(Self.pct(relative)) of the strongest peak \(fits) \(band.strength.rawValue)")
        }
        if band.width != .any {
            if let fwhm = peak.fwhm {
                let fits = widthScore >= 1 ? "fits" : "does not look"
                parts.append("width \(Self.wn(fwhm)) cm⁻¹ \(fits) \(band.width.rawValue)")
            } else {
                parts.append("width not measured")
            }
        }
        return BandEvidence(
            band: band,
            status: .found,
            peak: peak,
            positionScore: positionScore,
            strengthScore: strengthScore,
            widthScore: widthScore,
            relativeStrength: relative,
            score: score,
            chance: 0,
            evidence: 0,
            explainedBy: nil,
            explanation: "\(Self.header(band)): " + parts.joined(separator: "; ") + " (band score \(Self.pct(score)))."
        )
    }

    func strengthFactor(_ expected: ExpectedBand.Strength, relative: Double?) -> Double {
        guard let relative else { return 1 }
        let needed: Double = switch expected {
        case .strong: options.strongFraction
        case .medium: options.mediumFraction
        case .weak, .variable: 0
        }
        guard needed > 0, relative < needed else { return 1 }
        return options.factorFloor + (1 - options.factorFloor) * relative / needed
    }

    func widthFactor(_ expected: ExpectedBand.Width, fwhm: Double?) -> Double {
        guard let fwhm, fwhm > 0 else { return 1 }
        switch expected {
        case .any:
            return 1
        case .broad:
            guard fwhm < options.broadMinimumWidth else { return 1 }
            return options.factorFloor + (1 - options.factorFloor) * fwhm / options.broadMinimumWidth
        case .sharp:
            guard fwhm > options.sharpMaximumWidth else { return 1 }
            return max(options.factorFloor, options.sharpMaximumWidth / fwhm)
        }
    }

    private func missing(_ band: ExpectedBand) -> BandEvidence {
        BandEvidence(
            band: band, status: .missing, peak: nil,
            positionScore: 0, strengthScore: 0, widthScore: 0, relativeStrength: nil, score: 0, chance: 0, evidence: 0, explainedBy: nil,
            explanation: "\(Self.header(band)): no fitting peak found, which lowers confidence."
        )
    }

    private func notMeasured(_ band: ExpectedBand) -> BandEvidence {
        BandEvidence(
            band: band, status: .notMeasured, peak: nil,
            positionScore: 0, strengthScore: 0, widthScore: 0, relativeStrength: nil, score: 0, chance: 0, evidence: 0, explainedBy: nil,
            explanation: "\(Self.header(band)): outside the measured range, so not counted."
        )
    }

    private func summary(_ match: BandRuleMatch) -> String {
        "\(match.rule.group): confidence \(Self.pct(match.confidence)), \(match.supportSummary) expected bands found."
    }

    // MARK: - Conflicts

    /// Two rules conflict when either lists the other and they share a peak that at
    /// least one of them uses for a primary band. The weaker rule (see
    /// ``strength(of:against:)``) is multiplied by
    /// ``BandScoringOptions/ambiguityPenalty``, once however many conflicts it loses.
    /// On a full tie neither is lowered. Both are told about each other either way,
    /// so the report can show the alternative instead of hiding it.
    func resolveConflicts(_ matches: inout [BandRuleMatch]) {
        let snapshot = matches
        for i in matches.indices {
            for j in snapshot.indices where j != i {
                let a = snapshot[i]
                let b = snapshot[j]
                guard a.rule.conflicts.contains(b.rule.id) || b.rule.conflicts.contains(a.rule.id),
                      let shared = Self.sharedPrimaryPeak(a, b) else { continue }

                matches[i].alternatives.append(b.rule.id)
                let other = "\(b.rule.group) (\(Self.pct(b.baseConfidence)))"
                let at = "The peak at \(Self.wn(shared.position)) cm⁻¹ also fits \(other)"
                let (sa, sb) = (Self.strength(of: a, against: b), Self.strength(of: b, against: a))
                if sa < sb {
                    if !matches[i].isPenalized {
                        matches[i].isPenalized = true
                        matches[i].confidence = a.baseConfidence * options.ambiguityPenalty
                    }
                    matches[i].explanation.append("\(at), which the rest of the spectrum supports better, so this rule's confidence is lowered.")
                } else if sa == sb {
                    matches[i].explanation.append("\(at) equally well; the two cannot be told apart from these bands.")
                } else {
                    matches[i].explanation.append("\(at), which the rest of the spectrum supports less.")
                }
            }
            matches[i].explanation[0] = summary(matches[i])
        }
    }

    /// A peak one match uses for a primary band and the other uses for any band.
    static func sharedPrimaryPeak(_ a: BandRuleMatch, _ b: BandRuleMatch) -> ObservedBand? {
        func peaks(_ m: BandRuleMatch, primaryOnly: Bool) -> [ObservedBand] {
            m.evidence.filter { !primaryOnly || $0.band.role == .primary }.compactMap(\.peak)
        }
        let usedB = Set(peaks(b, primaryOnly: false))
        if let hit = peaks(a, primaryOnly: true).first(where: usedB.contains) { return hit }
        let usedA = Set(peaks(a, primaryOnly: false))
        return peaks(b, primaryOnly: true).first(where: usedA.contains)
    }

    /// What a conflict between two matches is settled on: first whether a match has
    /// any evidence of its own (a found band, with positive evidence, on a peak the
    /// other does not use), so a rule whose every band the other also explains cannot
    /// win; then base confidence; then explained weight.
    static func strength(of match: BandRuleMatch, against other: BandRuleMatch) -> (Int, Double, Double) {
        let theirs = Set(other.evidence.compactMap(\.peak))
        let hasOwn = match.evidence.contains { $0.status == .found && $0.evidence > 0 && !theirs.contains($0.peak!) }
        return (hasOwn ? 1 : 0, match.baseConfidence, match.explainedWeight)
    }

    /// Order for choosing among candidate peaks for one band: best score, then the
    /// stronger peak, then the one nearer the middle of the range.
    static func ranking(_ evidence: BandEvidence, _ band: ExpectedBand) -> (Double, Double, Double) {
        let peak = evidence.peak!
        return (evidence.score, peak.strength, -abs(peak.position - band.range.center))
    }

    // MARK: - Formatting

    static func header(_ band: ExpectedBand) -> String {
        var traits: [String] = []
        if band.strength != .variable { traits.append(band.strength.rawValue) }
        if band.width != .any { traits.append(band.width.rawValue) }
        let trait = traits.isEmpty ? "" : ", " + traits.joined(separator: ", ")
        return "\(band.label) (\(band.role.rawValue), expected \(wn(band.range.lowerBound))–\(wn(band.range.upperBound)) cm⁻¹\(trait))"
    }

    static func wn(_ value: Double) -> String { String(Int(value.rounded())) }
    static func pct(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
}

// MARK: - Spectrum convenience

extension Spectrum {
    /// Picks peaks and scores them against the band rules.
    ///
    /// Peak picking defaults to a minimum prominence of 2% of the spectrum's y span, so
    /// noise does not create matches, keeps peaks at least 4 cm⁻¹ apart, and measures
    /// widths within ``PeakSearchOptions/defaultBaseReach(for:)`` as Analyze does. The
    /// default picks on the x axis converted to cm⁻¹, so a wavelength spectrum gives
    /// the same bands as the same data in wavenumbers. Pass your own options when the
    /// spectrum is noisier or the bands of interest are smaller; their `xRange` and
    /// `minimumDistance` are in the spectrum's own x unit. Pixel and Raman shift axes
    /// match no rules: the catalog is infrared, and pixels need calibrating first.
    public func assignBands(
        catalog: BandRuleCatalog,
        peakOptions: PeakSearchOptions? = nil,
        scoring: BandScoringOptions = BandScoringOptions()
    ) -> BandRuleReport {
        let peaks: [ObservedBand]
        if xUnit == .pixel || xUnit == .ramanShift {
            // Detector pixels are not positions until calibrated, and the catalog's
            // rules are infrared bands and strengths, which Raman spectra do not
            // share, so nothing is matched on either axis.
            peaks = []
        } else if let peakOptions {
            // Convert %T to absorbance (masking <= 0%T dead pixels) while retaining self.xUnit
            // so caller-supplied xRange and minimumDistance keep their x-unit semantics.
            guard let picked = bandPickingSpectrum() else {
                return BandRuleScorer(catalog: catalog, options: scoring).score([], coveredRange: wavenumberRange)
            }
            peaks = picked.findPeaks(peakOptions).map { ObservedBand(peak: $0, xUnit: picked.xUnit) }
        } else {
            // Thinning compares x distances, so pick in cm⁻¹: 4 µm would swallow most
            // of the mid-IR. Convert %T to absorbance first so prominence ratios and
            // band FWHM are not distorted by the exponential %T scale, masking <= 0%T
            // dead pixels instead of clamping them to an artificial A = 6.0 spike that
            // would inflate the 2% prominence threshold.
            let wavenumberSpectrum = inWavenumbers ?? self
            guard let picked = wavenumberSpectrum.bandPickingSpectrum() else {
                return BandRuleScorer(catalog: catalog, options: scoring).score([], coveredRange: wavenumberRange)
            }
            let span = picked.yRange.upperBound - picked.yRange.lowerBound
            // The same base window as Analyze, so both report the same widths.
            let options = PeakSearchOptions(
                minimumProminence: 0.02 * span,
                minimumDistance: 4,
                baseReach: PeakSearchOptions.defaultBaseReach(for: picked)
            )
            peaks = picked.findPeaks(options).map { ObservedBand(peak: $0, xUnit: picked.xUnit) }
        }
        let covered = wavenumberRange
        return BandRuleScorer(catalog: catalog, options: scoring).score(peaks, coveredRange: covered)
    }

    /// Spectrum prepared for infrared band-rule peak picking: non-`%T` spectra are
    /// returned unchanged; `%T` spectra mask `<= 0%T` dead pixels and convert strictly
    /// positive samples to absorbance (`2 − log10(%T)`), returning `nil` when no positive
    /// `%T` points remain. Preserves `xUnit` so caller-supplied `PeakSearchOptions`
    /// (`xRange`, `minimumDistance`) keep their x-unit semantics.
    public func bandPickingSpectrum() -> Spectrum? {
        guard yUnit == .transmittancePercent else { return self }
        var validX: [Double] = []
        var validY: [Double] = []
        validX.reserveCapacity(pointCount)
        validY.reserveCapacity(pointCount)
        for (x, t) in zip(xValues, yValues) where t > 0 {
            validX.append(x)
            validY.append(2 - log10(t))
        }
        guard !validX.isEmpty else { return nil }
        return try? Spectrum(
            id: id,
            name: name,
            xValues: validX,
            yValues: validY,
            xUnit: xUnit,
            yUnit: .absorbance
        )
    }

    /// This spectrum with x in cm⁻¹ (points in the same order), or nil when an x value
    /// has no finite wavenumber. Use it to give ``assignBands(catalog:peakOptions:scoring:)``
    /// options in cm⁻¹ for a wavelength spectrum.
    public var inWavenumbers: Spectrum? {
        let convert: (Double) -> Double
        // Wavelengths are reciprocal, so need a positive x; energy and frequency are proportional, so zero is fine.
        var allowsZero = false
        switch xUnit {
        case .wavenumber: return self
        case .wavelengthNanometers: convert = { 1e7 / $0 }
        case .wavelengthMicrometers: convert = { 1e4 / $0 }
        case .electronVolts, .kiloElectronVolts, .terahertz:
            let unit = xUnit
            allowsZero = true
            convert = { XAxisConversion.wavenumber($0, from: unit) ?? .nan }
        case .ramanShift, .pixel: return nil
        }
        let x = xValues.map(convert)
        guard x.allSatisfy({ $0.isFinite && ($0 > 0 || (allowsZero && $0 == 0)) }) else { return nil }
        return try? Spectrum(id: id, name: name, xValues: x, yValues: yValues, xUnit: .wavenumber, yUnit: yUnit)
    }

    /// The x range in cm⁻¹ for a wavenumber or wavelength axis; nil for Raman shift
    /// and pixel axes, which are not IR wavenumbers.
    var wavenumberRange: ClosedRange<Double>? {
        let range = xRange
        let ends: (Double, Double)
        switch xUnit {
        case .wavenumber: ends = (range.lowerBound, range.upperBound)
        case .wavelengthNanometers: ends = (1e7 / range.upperBound, 1e7 / range.lowerBound)
        case .wavelengthMicrometers: ends = (1e4 / range.upperBound, 1e4 / range.lowerBound)
        case .electronVolts, .kiloElectronVolts, .terahertz:
            guard let low = XAxisConversion.wavenumber(range.lowerBound, from: xUnit),
                  let high = XAxisConversion.wavenumber(range.upperBound, from: xUnit) else { return nil }
            ends = (low, high)
        case .ramanShift, .pixel: return nil
        }
        guard ends.0.isFinite, ends.1.isFinite, ends.0 <= ends.1 else { return nil }
        return ends.0...ends.1
    }
}

extension ClosedRange<Double> {
    var center: Double { (lowerBound + upperBound) / 2 }

    /// 0 inside the range, otherwise the distance to the nearer end.
    func distance(to value: Double) -> Double {
        if value < lowerBound { return lowerBound - value }
        if value > upperBound { return value - upperBound }
        return 0
    }
}
