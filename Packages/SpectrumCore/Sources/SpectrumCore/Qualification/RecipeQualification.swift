import Foundation

/// Qualifies recipes against a declared objective instead of choosing the
/// best-looking spectrum (docs/research/automation-opportunities.md, rank 1).
///
/// Each spectrum runs through every candidate recipe with ``RecipeRunner`` (the
/// same engine as a batch) and through an implicit unchanged control. Each target
/// band is measured on every result, and the report gives each value, its change
/// from the control, the signal each recipe removed, and, for replicate groups,
/// the between-replicate SD and RSD. The verdict per band is ``QualificationVerdict``:
/// consistent when the recipes other than the control agree within the tolerance,
/// otherwise it abstains. Smoothness and roughness are never scored. The recipes'
/// own measurement stages (peaks, integrations, fits, quantification) are not run:
/// only their processing steps are being qualified.
///
/// Pure functions over values; nothing is written to the spectra or the recipes.
public enum RecipeQualification {
    /// The name the unchanged control is listed under.
    public static let controlName = "Unchanged (control)"

    /// Runs the qualification. `groups` are replicate groups whose member ids are
    /// ids of `spectra`; members not among them are ignored. `confidenceLevel` is the
    /// level of their Student-t intervals.
    public static func run(
        spectra: [Spectrum],
        recipes: [Recipe],
        objective: QualificationObjective,
        groups: [ReplicateGroup] = [],
        confidenceLevel: Double = 0.95,
        applier: some StepApplier = ProcessingStepApplier()
    ) -> RecipeQualificationResult {
        let candidates = candidateInfo(recipes)
        var problems = objective.problems
        if spectra.isEmpty { problems.append("no spectra were given") }
        if recipes.isEmpty { problems.append("no recipes were given besides the control") }
        if !(confidenceLevel > 0 && confidenceLevel < 1) { problems.append("the confidence level must be between 0 and 1") }
        // One recipe given twice would agree with itself and pass as consistent.
        var seen = Set<String>()
        for recipe in recipes where !seen.insert("\(recipe.id)|\(recipe.version)").inserted {
            problems.append("\(recipe.name) v\(recipe.version) is given more than once; each candidate must be a different recipe")
        }
        guard problems.isEmpty else {
            let outcomes = objective.bands.map { band in
                Decision.notAssessed(band, objective: objective, reasons: problems)
            }
            return RecipeQualificationResult(
                formatVersion: RecipeQualificationResult.currentFormatVersion, objective: objective,
                candidates: candidates, spectra: [], outcomes: outcomes, replicates: [], problems: problems
            )
        }
        // Only the processing is qualified; the recipes' measurement stages would
        // add flags and time without bearing on the comparison.
        let stripped = recipes.map { recipe -> Recipe in
            var copy = recipe
            copy.analysis = RecipeAnalysis()
            return copy
        }
        let results = spectra.map { spectrum in
            qualify(spectrum, recipes: stripped, names: candidates.map(\.name), objective: objective, applier: applier)
        }
        return RecipeQualificationResult(
            formatVersion: RecipeQualificationResult.currentFormatVersion,
            objective: objective,
            candidates: candidates,
            spectra: results,
            outcomes: objective.bands.map { Decision.combine($0, results: results, objective: objective) },
            replicates: Decision.replicates(results, groups: groups, candidates: candidates.map(\.name), bands: objective.bands,
                                              confidenceLevel: confidenceLevel),
            problems: []
        )
    }

    /// The control first, then each recipe as "name vN"; a repeated label gets its
    /// position added so every candidate has its own name.
    static func candidateInfo(_ recipes: [Recipe]) -> [QualificationCandidateInfo] {
        var infos = [QualificationCandidateInfo(name: controlName, isControl: true, recipeID: nil, recipeVersion: nil, steps: [])]
        let labels = recipes.map { "\($0.name) v\($0.version)" }
        for (index, recipe) in recipes.enumerated() {
            let label = labels[index]
            let repeated = labels.filter { $0 == label }.count > 1 || label == controlName
            infos.append(QualificationCandidateInfo(
                name: repeated ? "\(label) (#\(index + 1))" : label, isControl: false,
                recipeID: recipe.id, recipeVersion: recipe.version, steps: recipe.activeSteps.map(\.kind.rawValue)
            ))
        }
        return infos
    }

    private static func qualify(
        _ raw: Spectrum, recipes: [Recipe], names: [String], objective: QualificationObjective, applier: some StepApplier
    ) -> QualificationSpectrumResult {
        let rawSamples = SortedSamples(raw)
        let interval = Measuring.samplingInterval(rawSamples)
        // Problems with the raw data or the declaration make a band unmeasurable for
        // every candidate, so they are found once, by band position (ids need not be unique here).
        let bandProblems = objective.bands.map { band in
            Measuring.rawProblem(band, raw: raw, samples: rawSamples, interval: interval, objective: objective)
        }

        var runs: [QualificationCandidateRun] = []
        var control: QualificationCandidateRun?
        for (index, name) in names.enumerated() {
            var run: QualificationCandidateRun
            var processed: Spectrum?
            if index == 0 {
                processed = raw
                run = QualificationCandidateRun(candidate: name, failed: false, failureReason: nil, notes: [],
                                                xUnit: raw.xUnit, yUnit: raw.yUnit, pointCount: raw.pointCount,
                                                measurements: [], removedSignal: nil, removedSignalNotAssessed: nil, referenceRegions: [])
            } else {
                let result = RecipeRunner.run(recipes[index - 1], on: raw, applier: applier)
                let fatal = result.flags.filter(\.failsResult).map(\.message)
                let notes = result.flags.filter { flag in
                    switch flag {
                    case .quality, .qualityNotAssessed: false
                    default: !flag.failsResult
                    }
                }.map(\.message)
                processed = fatal.isEmpty ? result.processed : nil
                let reason = fatal.isEmpty ? (processed == nil ? "the recipe produced no spectrum" : nil) : fatal.joined(separator: "; ")
                run = QualificationCandidateRun(candidate: name, failed: processed == nil, failureReason: reason, notes: notes,
                                                xUnit: processed?.xUnit, yUnit: processed?.yUnit, pointCount: processed?.pointCount,
                                                measurements: [], removedSignal: nil, removedSignalNotAssessed: nil, referenceRegions: [])
            }
            run.measurements = objective.bands.enumerated().map { bandIndex, band in
                if let problem = bandProblems[bandIndex] {
                    return QualificationMeasurement(band: band.name, value: nil, notAssessedReason: problem)
                }
                guard let processed else {
                    return QualificationMeasurement(band: band.name, value: nil, notAssessedReason: "the recipe failed")
                }
                return Measuring.measure(band, on: processed, raw: raw, rawInterval: interval, objective: objective)
            }
            if let unit = objective.xUnit, unit != raw.xUnit {
                // The declared ranges are in another unit, so nothing range-based applies.
                let reason = "the ranges are in \(unit.symbol) but the spectrum is in \(raw.xUnit.symbol)"
                run.referenceRegions = objective.referenceRegions.map {
                    QualificationRegionResidual(region: $0.name, points: 0, mean: nil, rmsAboutMean: nil, notAssessedReason: reason)
                }
                if index > 0, processed != nil { run.removedSignalNotAssessed = reason }
            } else if let processed {
                run.referenceRegions = objective.referenceRegions.map { Measuring.residual($0, in: processed, raw: raw) }
                if index > 0 {
                    switch Measuring.removedSignal(raw: raw, rawSamples: rawSamples, processed: processed, objective: objective) {
                    case let .success(removed): run.removedSignal = removed
                    case let .failure(reason): run.removedSignalNotAssessed = reason.message
                    }
                }
            }
            if let control { addDeltas(to: &run, control: control, bands: objective.bands) } else { control = run }
            runs.append(run)
        }
        return QualificationSpectrumResult(
            id: raw.id, name: raw.name, xUnit: raw.xUnit, yUnit: raw.yUnit, samplingInterval: interval,
            rawQuality: raw.qualityReport(), candidates: runs,
            outcomes: objective.bands.map { Decision.decide($0, runs: runs, interval: interval, objective: objective) }
        )
    }

    /// Fills each measurement's change from the control's value of the same band.
    private static func addDeltas(to run: inout QualificationCandidateRun, control: QualificationCandidateRun, bands: [QualificationBand]) {
        guard run.yUnit == control.yUnit, run.xUnit == control.xUnit else { return }
        for (index, band) in bands.enumerated() {
            guard let value = run.measurements[index].value, let base = control.measurements[index].value else { continue }
            let delta = value - base
            run.measurements[index].deltaVsControl = delta
            if !band.measurement.isPosition, base != 0 {
                run.measurements[index].deltaVsControlPercent = 100 * delta / abs(base)
            }
        }
    }
}

/// Why removed signal was not computed.
struct QualificationReason: Error {
    var message: String
}
