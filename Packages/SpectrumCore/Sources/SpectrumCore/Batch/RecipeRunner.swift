import Foundation

/// Runs recipes. Pure functions over values, so the app can run them off the main
/// actor and tests can check them on any platform.
public enum RecipeRunner {
    /// Applies `recipe`'s enabled steps to `spectrum` in order, then takes its
    /// measurements. Never throws: a failure becomes a flag on the result, listed
    /// before any quality warning so the failed row shows it. `measured` is the
    /// spectrum as imported, which the quality checks run on, when `spectrum`
    /// already carries processing (a project spectrum replayed through its history);
    /// nil means `spectrum` is the measurement. A recipe
    /// saved by a newer build (``Recipe/newerSchemaVersion``) is not run at all:
    /// every run path (app batch, preview, CLI) goes through here, so none of them
    /// can run it with the settings this build could not decode silently dropped.
    ///
    /// Fits, band assignment and quantifications run after peaks and integrations,
    /// in that order. `catalog` is the
    /// band-rule catalog from ``catalog(for:)``, loaded once for a whole batch; nil
    /// loads it here when the recipe assigns bands.
    ///
    /// When the task running it is cancelled, it stops between stages (steps, fits,
    /// quantifications) and returns what it has so far. That result is incomplete:
    /// a caller that cancels must drop it, as the app's batch and preview do.
    public static func run(
        _ recipe: Recipe,
        on spectrum: Spectrum,
        measured: Spectrum? = nil,
        inputPreprocessing: QuantPreprocessing? = nil,
        name: String? = nil,
        id: UUID? = nil,
        override: RecipeOverride? = nil,
        applier: some StepApplier = ProcessingStepApplier(),
        catalog: Result<BandRuleCatalog, BandRuleCatalogError>? = nil,
        library: BatchLibrary? = nil,
        group: BatchGroupInput? = nil
    ) -> BatchItemResult {
        runLogged(recipe, on: spectrum, measured: measured, inputPreprocessing: inputPreprocessing, name: name, id: id,
                  override: override, applier: applier, catalog: catalog, library: library, group: group).result
    }

    /// ``run(_:on:measured:inputPreprocessing:name:id:override:applier:catalog:)``,
    /// also returning the spectrum's log: each step with its time and outcome, the
    /// time of each measurement stage, and the flags. `entryID`, `sourceFile` and
    /// `chunk` are copied into the log only; the run itself does not use them.
    public static func runLogged(
        _ recipe: Recipe,
        on spectrum: Spectrum,
        measured: Spectrum? = nil,
        inputPreprocessing: QuantPreprocessing? = nil,
        name: String? = nil,
        id: UUID? = nil,
        override: RecipeOverride? = nil,
        applier: some StepApplier = ProcessingStepApplier(),
        catalog: Result<BandRuleCatalog, BandRuleCatalogError>? = nil,
        library: BatchLibrary? = nil,
        group: BatchGroupInput? = nil,
        entryID: UUID? = nil,
        sourceFile: String? = nil,
        chunk: Int? = nil
    ) -> (result: BatchItemResult, log: BatchItemLog) {
        var recorder = BatchLogRecorder(id: id ?? spectrum.id, name: name ?? spectrum.name)
        recorder.log.entryID = entryID
        recorder.log.sourceFile = sourceFile
        recorder.log.chunk = chunk
        let result = perform(recipe, on: spectrum, measured: measured, inputPreprocessing: inputPreprocessing, name: name, id: id,
                             override: override, applier: applier, catalog: catalog, library: library, group: group, recorder: &recorder)
        // A result cut short by a stop is incomplete; the log says so rather than
        // reading as a clean run.
        return (result, recorder.finish(result, stopped: Task.isCancelled))
    }

    private static func perform(
        _ recipe: Recipe,
        on spectrum: Spectrum,
        measured: Spectrum?,
        inputPreprocessing: QuantPreprocessing?,
        name: String?,
        id: UUID?,
        override: RecipeOverride?,
        applier: some StepApplier,
        catalog: Result<BandRuleCatalog, BandRuleCatalogError>?,
        library: BatchLibrary?,
        group: BatchGroupInput?,
        recorder: inout BatchLogRecorder
    ) -> BatchItemResult {
        var result = BatchItemResult(
            id: id ?? spectrum.id,
            name: name ?? spectrum.name,
            recipeID: recipe.id,
            recipeVersion: recipe.version,
            processed: nil,
            peaks: [],
            strongestPeak: nil,
            integrations: [:],
            flags: [],
            override: override?.isEmpty == false ? override : nil
        )
        if let schema = recipe.newerSchemaVersion {
            result.flags.append(.newerRecipeSchema(found: schema))
            return result
        }
        if let group {
            result.group = group.summary
            if group.summary.members.count > 1 {
                recorder.log.notes.append("Average of \(group.summary.members.count) replicates: \(group.summary.members.joined(separator: ", "))")
            }
            if !group.summary.blanks.isEmpty {
                recorder.log.notes.append("Blank subtracted: \(group.summary.blanks.joined(separator: ", "))")
            }
            // A sample that could not be put together is not run on one of its
            // replicates instead: that row would look like the sample's result.
            if let failure = group.failure {
                result.flags.append(.groupFailed(message: failure))
                return result
            }
        } else if let grouping = recipe.analysis.grouping, !grouping.isEmpty {
            // A run path that does not put the batch's spectra together must not
            // measure single replicates, or unsubtracted spectra, as if it had.
            result.flags.append(.groupFailed(message: "the recipe has group steps (\(grouping.descriptions.joined(separator: "; "))), which this run does not apply"))
            return result
        }
        // Quality is a property of the measurement, so it is judged before processing
        // (a derivative or normalization would change what the thresholds mean).
        let quality = recorder.stage("quality") { (measured ?? spectrum).qualityReport() }
        result.flags += quality.indicators.filter { $0.severity == .warning }.map(BatchFlag.quality)
        if let reason = quality.notAssessedReason { result.flags.append(.qualityNotAssessed(reason: reason)) }
        let steps: [ProcessingStep]
        let integrations: [RecipeIntegration]
        switch result.override.map({ $0.apply(to: recipe) }) ?? .success((recipe.activeSteps, recipe.analysis.integrations)) {
        case let .success(resolved):
            steps = resolved.steps
            integrations = resolved.integrations
        case let .failure(mismatch):
            result.flags.insert(.invalidOverride(message: mismatch.message), at: 0)
            // The log still lists every step, none reached, rather than reading as "no steps ran".
            logSteps(of: recipe, running: [], in: &recorder.log)
            recorder.log.steps = recorder.log.steps.map { step in
                var step = step
                if step.outcome == .skippedByOverride { step.outcome = .notReached }
                return step
            }
            recorder.log.notes.removeAll { $0.hasSuffix("skipped by this spectrum's override") }
            return result
        }
        logSteps(of: recipe, running: steps, in: &recorder.log)
        let operands = recipe.operands
        var current = spectrum
        for step in steps {
            if Task.isCancelled { return result }
            // Number the step as the recipe lists it, whatever was skipped.
            let index = recipe.steps.firstIndex { $0.id == step.id }
            let (outcome, seconds) = recorder.timedResult { try applier.apply(step, to: current, operands: operands) }
            if let index { recorder.log.steps[index].seconds = seconds }
            switch outcome {
            case let .success(output):
                current = output
                if let index { recorder.log.steps[index].outcome = .ran }
            case let .failure(error):
                let message = describe(error)
                if let index {
                    recorder.log.steps[index].outcome = .failed
                    recorder.log.steps[index].message = message
                }
                result.flags.insert(.stepFailed(position: (index ?? 0) + 1, kind: step.kind, message: message), at: 0)
                return result
            }
        }
        if Task.isCancelled { return result }
        result.processed = current
        if current.yValues.contains(where: { !$0.isFinite }) {
            result.flags.append(.nonFiniteValues)
        }

        if let settings = recipe.analysis.peaks {
            let (peaks, seconds) = recorder.timed { () -> [PeakResult] in
                let span = ySpan(current)
                return current.findPeaks(PeakSearchOptions(
                    direction: settings.direction,
                    minimumProminence: span * settings.prominencePercent / 100,
                    minimumDistance: current.xUnit.peakDistance(fromSetting: settings.minimumDistance),
                    halfHeightReference: .prominenceBase
                ))
            }
            recorder.log.stages.append(BatchItemLog.Stage(name: "peaks", seconds: seconds))
            func listed(_ peak: PeakResult) -> PeakList.Peak {
                PeakList.Peak(position: peak.position, height: peak.height, fwhm: peak.width?.fwhm)
            }
            result.peaks = peaks.map(listed)
            // Rank by prominence while it is still known: the raw height of a %T dip
            // is larger for a weaker band, and any baseline offset shifts every height.
            result.strongestPeak = peaks.max { $0.prominence < $1.prominence }.map(listed)
            if peaks.isEmpty { result.flags.append(.noPeaks) }
        }

        let (measuredIntegrations, integrationSeconds) = recorder.timed {
            integrations.map { integration -> (integration: RecipeIntegration, outcome: IntegrationOutcome) in
                guard let range = Self.convertRange(integration.range, from: integration.xUnit, to: current.xUnit) else {
                    let from = integration.xUnit ?? current.xUnit
                    let reason = Self.rangeConversionFailureReason(from: from, to: current.xUnit)
                    return (integration, .incompatibleUnits(reason: reason))
                }
                if let value = try? current.integrate(over: range, baseline: integration.baseline) {
                    return (integration, .measured(value, requested: range))
                }
                return (integration, .outsideData)
            }
        }
        if !integrations.isEmpty { recorder.log.stages.append(BatchItemLog.Stage(name: "integrations", seconds: integrationSeconds)) }
        for (integration, outcome) in measuredIntegrations {
            switch outcome {
            case let .measured(value, requested):
                result.integrations[integration.id] = value
                if value.range != requested {
                    result.flags.append(.partialRange(name: integration.name, requested: requested, actual: value.range))
                }
                if current.yUnit == .transmittancePercent {
                    result.flags.append(.transmittanceArea(name: integration.name))
                } else if value.area < 0 {
                    result.flags.append(.negativeArea(name: integration.name))
                }
            case .outsideData:
                result.flags.append(.rangeOutsideData(name: integration.name))
            case let .incompatibleUnits(reason):
                result.flags.append(.integrationFailed(name: integration.name, reason: reason))
            }
        }

        for fit in recipe.analysis.fits {
            if Task.isCancelled { return result }
            let (summary, flags) = recorder.stage("fit \(fit.name)") { runFit(fit, on: current, measured: measured ?? spectrum) }
            result.fits[fit.id] = summary
            result.flags += flags
        }

        if Task.isCancelled { return result }
        if let settings = recipe.analysis.bandAssignment, let catalog = catalog ?? Self.catalog(for: recipe) {
            let (bands, flags) = recorder.stage("bands") { assignBands(settings, on: current, catalog: catalog) }
            result.bandAssignment = bands
            result.flags += flags
        }

        if let settings = recipe.analysis.librarySearch {
            if Task.isCancelled { return result }
            let (hits, flags) = recorder.stage("library search") { searchLibrary(settings, on: current, library: library) }
            result.libraryHits = hits
            result.flags += flags
        }

        let provenance = groupProvenance(group, input: inputPreprocessing, rawInput: measured == nil)
        let preprocessing = quantPreprocessing(
            input: provenance.input, rawInput: provenance.rawInput,
            rawInputXUnit: provenance.rawInput ? spectrum.xUnit : nil,
            steps: steps, references: recipe.references, output: current
        )
        for quantification in recipe.analysis.quantifications {
            if Task.isCancelled { return result }
            let (prediction, flags) = recorder.stage("quantify \(quantification.name)") {
                runQuantification(quantification, on: current, preprocessing: preprocessing)
            }
            result.quantifications[quantification.id] = prediction
            result.flags += flags
        }
        return result
    }

    /// One log line per recipe step, in the recipe's order: turned off, skipped by
    /// the override, or waiting to run (its time is filled in as it runs).
    private static func logSteps(of recipe: Recipe, running steps: [ProcessingStep], in log: inout BatchItemLog) {
        let running = Dictionary(steps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        log.steps = recipe.steps.enumerated().map { index, step in
            let ran = running[step.id]
            let outcome: BatchItemLog.Step.Outcome = !step.isEnabled ? .disabled : ran == nil ? .skippedByOverride : .notReached
            return BatchItemLog.Step(position: index + 1, kind: step.kind.rawValue, outcome: outcome,
                                     overridden: ran.map { $0.parameters != step.parameters } ?? false)
        }
        for line in log.steps {
            if line.outcome == .skippedByOverride { log.notes.append("Step \(line.position) (\(line.kind)) skipped by this spectrum's override") }
            if line.overridden { log.notes.append("Step \(line.position) (\(line.kind)) ran with this spectrum's override settings") }
        }
    }

    private enum IntegrationOutcome {
        case measured(IntegrationResult, requested: ClosedRange<Double>)
        case outsideData
        case incompatibleUnits(reason: String)
    }

    /// Converts `range` from `from` (when known) into `target`, refusing
    /// unconvertible unit pairs and open-ended reciprocal conversions (a range
    /// reaching zero has no finite upper wavelength).
    static func convertRange(_ range: ClosedRange<Double>, from: XUnit?, to target: XUnit) -> ClosedRange<Double>? {
        guard let from, from != target else { return range }
        guard let converted = XAxisConversion.convert(range, from: from, to: target),
              converted.lowerBound.isFinite, converted.upperBound.isFinite,
              converted.upperBound < .greatestFiniteMagnitude,
              converted.lowerBound < converted.upperBound
        else { return nil }
        return converted
    }

    /// Readable x-unit label for flag messages, disambiguating units that share a
    /// symbol (such as wavenumber and Raman shift, both `cm⁻¹`).
    static func unitLabel(_ unit: XUnit, distinctFrom other: XUnit) -> String {
        unit.symbol == other.symbol ? "\(unit.quantity.lowercased()) (\(unit.symbol))" : unit.symbol
    }

    /// Explains why ``convertRange(_:from:to:)`` returned `nil`: either the two
    /// units cannot be converted at all, or the range has no finite interval in
    /// `target` (such as a reciprocal conversion reaching zero or a zero-width span).
    static func rangeConversionFailureReason(from: XUnit, to target: XUnit) -> String {
        let fromLabel = unitLabel(from, distinctFrom: target)
        let targetLabel = unitLabel(target, distinctFrom: from)
        if XAxisConversion.canConvert(from: from, to: target) {
            return "range in \(fromLabel) cannot be converted to a finite interval in \(targetLabel)"
        }
        return "range in \(fromLabel) cannot be converted to \(targetLabel)"
    }

    static func ySpan(_ spectrum: Spectrum) -> Double {
        guard let low = spectrum.yValues.min(), let high = spectrum.yValues.max() else { return 0 }
        return high - low
    }

    static func describe(_ error: any Error) -> String {
        if let error = error as? ProcessingError {
            switch error {
            case let .invalidParameter(text): return "invalid setting (\(text))"
            case let .tooFewPoints(needed, available): return "needs \(needed) points, has \(available)"
            case .xNotMonotonic: return "x values are not in order"
            case .nonUniformSpacing: return "x values are not evenly spaced"
            case let .outsideRange(x): return "\(x) is outside the spectrum"
            default: return "\(error)"
            }
        }
        return "\(error)"
    }
}
