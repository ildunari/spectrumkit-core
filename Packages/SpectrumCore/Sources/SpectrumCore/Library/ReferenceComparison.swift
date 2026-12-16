import Foundation

/// A library search written up with its evidence (docs/research/automation-opportunities.md,
/// opportunity 5): technique and resolution compatibility, shared coverage,
/// per-method scores, residual regions and an outcome for the top of the list.
///
/// Scoring is `ReferenceSearch`'s, unchanged; this adds the context a person needs
/// to judge a hit. The outcome thresholds are uncalibrated (`ComparisonPolicy`).
public enum ReferenceComparison {
    public static func compare(
        _ query: Spectrum,
        against entries: [ReferenceEntry],
        options: ReferenceComparisonOptions = ReferenceComparisonOptions(),
        software: String? = nil
    ) -> ReferenceComparisonResult {
        var search = options.search
        search.minimumScore = 0
        search.limit = nil
        let terms = ReferenceSearch.normalizedTerms(options.resolvedMethods)
        let sampled = SpectralSimilarity.Sampled(query)
        let queryWindow = window(of: sampled.wavenumberRange, within: search.range)
        let queryWidth = queryWindow.map { comparedWidth($0, excluding: search.excludedRanges) } ?? 0

        struct Scored {
            var entry: ReferenceEntry
            var family: TechniqueFamily
            var compatibility: TechniqueCompatibility
            var score: Double
            var overlap: ClosedRange<Double>
            var methodScores: [String: Double]
        }
        var scored: [Scored] = []
        var excludedByPolicy: [String] = [], unscored: [String] = []
        for entry in entries {
            let family = TechniqueFamily(technique: entry.provenance.technique)
            let compatibility = TechniqueCompatibility.of(query: options.queryTechnique, reference: family)
            guard options.techniquePolicy.keeps(compatibility) else {
                excludedByPolicy.append(entry.id)
                continue
            }
            let reference = SpectralSimilarity.Sampled(entry.spectrum)
            guard !terms.isEmpty,
                  let match = ReferenceSearch.weightedScore(sampled, reference, terms: terms, options: search) else {
                unscored.append(entry.id)
                continue
            }
            var methodScores: [String: Double] = [:]
            for method in ReferenceMatchMethod.allCases {
                var single = search
                single.method = method
                if let result = ReferenceSearch.score(sampled, reference, options: single) {
                    methodScores[method.identifier] = result.score
                }
            }
            scored.append(Scored(
                entry: entry, family: family, compatibility: compatibility,
                score: match.score, overlap: match.overlap, methodScores: methodScores
            ))
        }
        // Ties break by id, so the library's order never changes the result.
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.entry.id < $1.entry.id }

        let policy = options.policy
        var candidates: [ReferenceCandidate] = scored.enumerated().map { rank, item in
            let excluded = clipped(search.excludedRanges, to: item.overlap)
            let width = comparedWidth(item.overlap, excluding: search.excludedRanges)
            let coverage = Coverage(
                shared: item.overlap, excluded: excluded, comparedWidth: width,
                fractionOfQuery: queryWidth > 0 ? min(width / queryWidth, 1) : 0
            )
            var reasons: [String] = []
            if coverage.fractionOfQuery < policy.minimumCoverage {
                reasons.append("covers \(percent(coverage.fractionOfQuery)) of the query's compared range, below \(percent(policy.minimumCoverage))")
            }
            if item.compatibility == .different {
                reasons.append("measured by \(item.family.displayName), the query by \(options.queryTechnique.displayName)")
            }
            return ReferenceCandidate(
                rank: rank + 1, entryID: item.entry.id, name: item.entry.name, contentHash: item.entry.contentHash,
                score: item.score, eligible: reasons.isEmpty, ineligibleReasons: reasons,
                techniqueFamily: item.family, techniqueCompatibility: item.compatibility, coverage: coverage, evidence: nil
            )
        }
        for position in candidates.indices.prefix(max(options.evidenceCount, 0)) {
            let item = scored[position]
            let step = (item.overlap.upperBound - item.overlap.lowerBound) / Double(max(search.points - 1, 1))
            candidates[position].evidence = ReferenceEvidence(
                methodScores: item.methodScores,
                resolution: ResolutionComparison(query: options.queryResolution, reference: item.entry.provenance.resolution, gridStep: step),
                residual: ResidualAnalysis.summary(
                    sampled, SpectralSimilarity.Sampled(item.entry.spectrum), options: search, regions: options.residualRegionCount
                ),
                provenance: CandidateProvenance(item.entry.provenance)
            )
        }

        // Cross-method agreement among the eligible references; ties break by id.
        let eligible = scored.indices.filter { candidates[$0].eligible }
        func top(_ method: ReferenceMatchMethod) -> (id: String, score: Double)? {
            eligible.compactMap { i in scored[i].methodScores[method.identifier].map { (scored[i].entry.id, $0) } }
                .min { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        }
        let absorbanceTop = top(.absorbance), derivativeTop = top(.firstDerivative)
        let agreement: CrossMethodAgreement.Status = if let a = absorbanceTop, let d = derivativeTop {
            a.id == d.id ? .agree : .disagree
        } else { .notAssessed }

        let strata = TechniqueFamily.allCases.compactMap { family -> TechniqueSummary.Stratum? in
            let members = scored.filter { $0.family == family }
            guard !members.isEmpty else { return nil }
            return TechniqueSummary.Stratum(family: family, count: members.count, bestEntryID: members.first?.entry.id, bestScore: members.first?.score)
        }

        return ReferenceComparisonResult(
            formatVersion: ReferenceComparisonResult.currentFormatVersion,
            software: software,
            queryHash: ReferenceEntry.hash(of: query),
            queryName: query.name,
            queryRange: queryWindow,
            library: LibraryFingerprint(entries: entries),
            options: options,
            outcome: outcome(candidates, scoredCount: scored.count, policy: policy),
            candidates: candidates,
            crossMethod: CrossMethodAgreement(
                status: agreement,
                absorbanceTop: absorbanceTop?.id, absorbanceScore: absorbanceTop?.score,
                firstDerivativeTop: derivativeTop?.id, firstDerivativeScore: derivativeTop?.score
            ),
            technique: TechniqueSummary(
                query: options.queryTechnique, policy: options.techniquePolicy, strata: strata,
                excludedByPolicy: excludedByPolicy, unscored: unscored
            ),
            notes: ReferenceComparisonResult.standardNotes
        )
    }

    /// The outcome rule: only eligible candidates count; below the floor is no
    /// confident match; within the margin of the top is ambiguous.
    static func outcome(_ candidates: [ReferenceCandidate], scoredCount: Int, policy: ComparisonPolicy) -> ComparisonOutcome {
        func make(_ kind: ComparisonOutcome.Kind, _ ids: [String], _ margin: Double?, _ reason: String) -> ComparisonOutcome {
            ComparisonOutcome(kind: kind, entryIDs: ids, topMargin: margin, reason: reason, calibrated: policy.calibrated)
        }
        guard scoredCount > 0 else {
            return make(.notAssessed, [], nil, "No reference overlaps the query enough to be scored.")
        }
        let eligible = candidates.filter(\.eligible)
        guard let best = eligible.first else {
            return make(.notAssessed, [], nil, "Every scored reference covers too little of the query or was measured with another technique.")
        }
        let margin = eligible.count > 1 ? best.score - eligible[1].score : nil
        guard best.score >= policy.floor else {
            return make(.noConfidentMatch, [], margin, "The best eligible score, \(format(best.score)), is below the floor of \(format(policy.floor)).")
        }
        let close = eligible.filter { best.score - $0.score < policy.margin }
        if close.count > 1 {
            return make(.ambiguous, close.map(\.entryID), margin,
                        "\(close.count) references score within \(format(policy.margin)) of the best; the list does not single one out.")
        }
        let next = margin.map { "beats the next by \(format($0))" } ?? "is the only eligible reference"
        return make(.candidate, [best.entryID], margin,
                    "\(best.name) scores \(format(best.score)) and \(next); a candidate to confirm, not an identification.")
    }

    // MARK: Ranges

    static func window(of range: ClosedRange<Double>?, within limit: ClosedRange<Double>?) -> ClosedRange<Double>? {
        guard let range else { return nil }
        guard let limit else { return range }
        let low = max(range.lowerBound, limit.lowerBound), high = min(range.upperBound, limit.upperBound)
        return high > low ? low...high : nil
    }

    /// The parts of `ranges` inside `bounds`, merged where they overlap, low to high.
    static func clipped(_ ranges: [ClosedRange<Double>], to bounds: ClosedRange<Double>) -> [ClosedRange<Double>] {
        let inside = ranges.compactMap { window(of: $0, within: bounds) }.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Double>] = []
        for range in inside {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    static func comparedWidth(_ range: ClosedRange<Double>, excluding excluded: [ClosedRange<Double>]) -> Double {
        let cut = clipped(excluded, to: range).reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
        return max(range.upperBound - range.lowerBound - cut, 0)
    }

    static func format(_ value: Double) -> String { String(format: "%.3f", value) }
    static func percent(_ value: Double) -> String { String(format: "%.0f %%", value * 100) }
}
