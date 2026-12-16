import Foundation

extension RecipeQualification {
    /// The decision policy. A band is ``QualificationVerdict/consistent`` only when
    /// every recipe other than the control measured it and every pair agrees within
    /// the tolerance; any pair outside it makes the qualification abstain
    /// (``QualificationVerdict/candidatesDisagree``); anything missing otherwise
    /// leaves it ``QualificationVerdict/notAssessed``. Nothing here looks at how
    /// smooth a result is.
    enum Decision {
        static func tolerance(_ band: QualificationBand, objective: QualificationObjective) -> (value: Double, unit: String) {
            band.measurement.isPosition
                ? (objective.positionToleranceIntervals, "sampling intervals")
                : (objective.tolerancePercent, "percent")
        }

        static func notAssessed(_ band: QualificationBand, objective: QualificationObjective, reasons: [String]) -> QualificationOutcome {
            let (tolerance, unit) = tolerance(band, objective: objective)
            return QualificationOutcome(band: band.name, verdict: .notAssessed, reasons: reasons, disagreements: [],
                                        largestDifference: nil, tolerance: tolerance, toleranceUnit: unit)
        }

        /// The difference between two values in the tolerance's unit.
        static func difference(_ a: Double, _ b: Double, kind: QualificationMeasurementKind, interval: Double) -> Double {
            if kind.isPosition { return abs(a - b) / interval }
            let scale = max(abs(a), abs(b))
            return scale == 0 ? 0 : 100 * abs(a - b) / scale
        }

        /// The outcome for one band on one spectrum.
        static func decide(_ band: QualificationBand, runs: [QualificationCandidateRun], interval: Double?,
                           objective: QualificationObjective) -> QualificationOutcome {
            guard let bandIndex = objective.bands.firstIndex(where: { $0.id == band.id }) else {
                return notAssessed(band, objective: objective, reasons: ["unknown band"])
            }
            let recipes = runs.dropFirst()
            guard recipes.count >= 2 else {
                return notAssessed(band, objective: objective, reasons: [
                    "agreement needs at least two recipes besides the control; only the change from the control is reported",
                ])
            }
            guard let interval, interval > 0 else {
                return notAssessed(band, objective: objective, reasons: ["the grid spacing could not be found"])
            }
            var reasons: [String] = []
            var measured: [(name: String, value: Double, yUnit: YUnit?)] = []
            for run in recipes {
                let measurement = run.measurements[bandIndex]
                if let value = measurement.value {
                    measured.append((run.candidate, value, run.yUnit))
                } else if run.failed {
                    reasons.append("\(run.candidate) failed: \(run.failureReason ?? "no reason given")")
                } else {
                    reasons.append("\(run.candidate): \(measurement.notAssessedReason ?? "not measured")")
                }
            }
            if Set(measured.map { $0.yUnit?.rawValue ?? "" }).count > 1 {
                return notAssessed(band, objective: objective, reasons: reasons + ["the recipes give different y units, so their values do not compare"])
            }
            let (tolerance, unit) = tolerance(band, objective: objective)
            var disagreements: [QualificationDisagreement] = []
            var largest: Double?
            for i in measured.indices {
                for j in measured.indices where j > i {
                    let gap = difference(measured[i].value, measured[j].value, kind: band.measurement, interval: interval)
                    largest = max(largest ?? gap, gap)
                    if gap > tolerance {
                        disagreements.append(QualificationDisagreement(first: measured[i].name, second: measured[j].name, difference: gap, spectrum: nil))
                    }
                }
            }
            // A disagreement among those that ran stands even if others are missing:
            // more recipes cannot make two that differ agree.
            let verdict: QualificationVerdict = !disagreements.isEmpty ? .candidatesDisagree
                : (!reasons.isEmpty || measured.count < 2) ? .notAssessed : .consistent
            if verdict == .notAssessed, measured.count < 2, reasons.isEmpty { reasons.append("fewer than two recipes measured the band") }
            return QualificationOutcome(band: band.name, verdict: verdict, reasons: reasons, disagreements: disagreements,
                                        largestDifference: largest, tolerance: tolerance, toleranceUnit: unit)
        }

        /// One band's outcome over every spectrum.
        static func combine(_ band: QualificationBand, results: [QualificationSpectrumResult], objective: QualificationObjective) -> QualificationOutcome {
            let (tolerance, unit) = tolerance(band, objective: objective)
            var reasons: [String] = []
            var disagreements: [QualificationDisagreement] = []
            var largest: Double?
            var verdicts: [QualificationVerdict] = []
            for spectrum in results {
                guard let outcome = spectrum.outcomes.first(where: { $0.band == band.name }) else { continue }
                verdicts.append(outcome.verdict)
                reasons += outcome.reasons.map { "\(spectrum.name): \($0)" }
                disagreements += outcome.disagreements.map {
                    var pair = $0
                    pair.spectrum = spectrum.name
                    return pair
                }
                if let gap = outcome.largestDifference { largest = max(largest ?? gap, gap) }
            }
            let verdict: QualificationVerdict = verdicts.contains(.candidatesDisagree) ? .candidatesDisagree
                : (verdicts.isEmpty || verdicts.contains(.notAssessed)) ? .notAssessed : .consistent
            if verdicts.isEmpty { reasons.append("no spectrum was qualified") }
            return QualificationOutcome(band: band.name, verdict: verdict, reasons: reasons, disagreements: disagreements,
                                        largestDifference: largest, tolerance: tolerance, toleranceUnit: unit)
        }

        /// Between-replicate statistics per group, candidate and band.
        static func replicates(_ results: [QualificationSpectrumResult], groups: [ReplicateGroup], candidates: [String],
                               bands: [QualificationBand], confidenceLevel: Double) -> [QualificationReplicateSummary] {
            let byID = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var summaries: [QualificationReplicateSummary] = []
            for group in groups {
                let members = group.memberIDs.compactMap { byID[$0] }
                guard !members.isEmpty else { continue }
                for (candidateIndex, candidate) in candidates.enumerated() {
                    for (bandIndex, band) in bands.enumerated() {
                        let runs = members.compactMap { member -> QualificationCandidateRun? in
                            guard candidateIndex < member.candidates.count else { return nil }
                            let run = member.candidates[candidateIndex]
                            return run.measurements[bandIndex].value == nil ? nil : run
                        }
                        let values = runs.compactMap { $0.measurements[bandIndex].value }
                        // Members in different units (absorbance and %T, nm and cm⁻¹) give
                        // numbers that do not average.
                        let mixed = Set(runs.map { "\($0.xUnit?.symbol ?? "")|\($0.yUnit?.rawValue ?? "")" }).count > 1
                        summaries.append(QualificationReplicateSummary(
                            group: group.name, candidate: candidate, band: band.name,
                            measuredCount: values.count, memberCount: members.count,
                            statistics: mixed ? nil : SummaryStatistics(values, confidenceLevel: confidenceLevel),
                            notAssessedReason: mixed ? "the members' outputs are in different units, so their values do not combine" : nil
                        ))
                    }
                }
            }
            return summaries
        }
    }
}
