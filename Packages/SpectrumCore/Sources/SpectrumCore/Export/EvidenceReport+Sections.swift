import Foundation

// The evidence report's quantification, replicate, exclusion and run-log
// sections, and the completeness check over all of them.

extension EvidenceReport {
    // MARK: Quantification

    static func quantification(in project: Project) -> [QuantificationMethod] {
        project.quantMethods.map { method in
            var notes = ["No independent validation of this method is recorded: its statistics come from its own standards or cross-validation."]
            var record = QuantificationMethod(
                methodID: method.id, name: method.name, version: method.version, analyte: method.analyte,
                concentrationUnit: method.concentrationUnit, model: "", calibratedRange: nil, standards: 0,
                limitOfDetection: nil, limitOfQuantitation: nil, components: nil, hotellingLimit: nil, residualLimit: nil,
                preprocessingRecorded: method.preprocessing != nil, state: .computed, notes: []
            )
            switch method.model {
            case let .calibration(_, line):
                record.model = "calibration"
                record.calibratedRange = finite(line.concentrationRange)
                record.standards = line.standards.count
                record.limitOfDetection = finite(line.limitOfDetection)
                record.limitOfQuantitation = finite(line.limitOfQuantitation)
            case let .pls(calibration):
                record.model = "pls"
                record.calibratedRange = calibration.concentrations.isEmpty ? nil : finite(calibration.concentrationRange)
                record.standards = calibration.concentrations.count
                record.components = calibration.model.componentCount
                record.hotellingLimit = calibration.model.hotellingLimit.flatMap(finite)
                record.residualLimit = calibration.model.residualLimit.flatMap(finite)
                if calibration.sampleIDs == nil {
                    notes.append("Cross-validation did not record independent sample groups.")
                }
            }
            if method.preprocessing == nil {
                record.state = .notAssessed
                notes.append("Legacy method: its preprocessing was not recorded, so whether standards and unknowns were processed alike cannot be checked.")
            }
            record.notes = notes
            return record
        }
    }

    // MARK: Replicates

    static func replicateGroups(in project: Project, names: [UUID: String]) -> [ReplicateGroup] {
        project.entries.compactMap { entry in
            guard case let .combined(parameters) = entry.origin,
                  parameters.operation == .average || parameters.operation == .median else { return nil }
            let members = parameters.operandEntryIDs
            var notes = ["Whether the members are independent samples or technical replicates is not recorded."]
            let missing = members.filter { names[$0] == nil }.count
            if missing > 0 { notes.append("\(missing) member(s) are no longer in the project.") }
            return ReplicateGroup(
                entryID: entry.id, name: names[entry.id] ?? entry.spectrum.name, operation: parameters.operation.rawValue,
                memberIDs: members, memberNames: members.map { names[$0] }, state: missing > 0 ? .unavailable : .computed,
                notes: notes
            )
        }
    }

    // MARK: Exclusions and run log

    static func exclusions(in project: Project, names: [UUID: String], runLog: BatchRunLog?, shared: Bool) -> [Exclusion] {
        var result: [Exclusion] = []
        for entry in project.entries {
            let subject = names[entry.id] ?? entry.spectrum.name
            for (position, step) in entry.history.enumerated() where !step.isEnabled {
                result.append(Exclusion(
                    kind: "disabledStep", subject: subject, entryID: entry.id,
                    detail: "Step \(position + 1) (\(step.kind.rawValue)) is turned off and not applied."
                ))
            }
            if entry.isFlagged {
                result.append(Exclusion(
                    kind: "flaggedSpectrum", subject: subject, entryID: entry.id,
                    detail: "Flagged in the project; the flag's meaning is not recorded."
                ))
            }
        }
        for item in runLog?.items ?? [] {
            let name = label(item.name, shared: shared)
            if item.status == BatchItemResult.Status.failed.rawValue {
                result.append(Exclusion(kind: "runFailed", subject: name, entryID: item.entryID, detail: item.flags.joined(separator: "; ")))
            } else if item.status == BatchItemResult.Status.flagged.rawValue {
                result.append(Exclusion(kind: "runFlagged", subject: name, entryID: item.entryID, detail: item.flags.joined(separator: "; ")))
            }
            if item.stopped {
                result.append(Exclusion(kind: "runStopped", subject: name, entryID: item.entryID, detail: "The run was stopped while this spectrum was running; its result is incomplete."))
            }
            for step in item.steps where step.outcome == .skippedByOverride {
                result.append(Exclusion(
                    kind: "runSkippedStep", subject: name, entryID: item.entryID,
                    detail: "Recipe step \(step.position) (\(step.kind)) was skipped by an override."
                ))
            }
        }
        return result
    }

    /// The parts of flag messages that mean a result lies outside its method's
    /// validated domain, taken from the messages themselves so they stay in step.
    static let outsideDomainMarkers: [String] = [
        QuantWarning.outsideCalibrationRange.message(quantification: ""),
        QuantWarning.unlikeCalibrationSpectra.message(quantification: ""),
        BatchFlag.belowDetectionLimit(name: "").message,
        BatchFlag.belowQuantitationLimit(name: "").message
    ]

    static func isOutsideDomain(_ flag: String) -> Bool {
        outsideDomainMarkers.contains { flag.contains($0) }
    }

    static func runLog(_ log: BatchRunLog, inputID: String?, shared: Bool) -> RunLog {
        let counts = log.counts
        let items = log.items.map { item -> RunLog.Item in
            let state: EvidenceState
            if item.stopped || item.status == BatchItemResult.Status.failed.rawValue {
                state = .unavailable
            } else if item.flags.contains(where: isOutsideDomain) {
                state = .outsideValidatedDomain
            } else {
                state = .computed
            }
            let source = shared ? item.sourceFile.map(fileNameOnly) : item.sourceFile
            let name = label(item.name, shared: shared)
            return RunLog.Item(
                name: name, entryID: item.entryID, sourceFile: source, status: item.status,
                flags: item.flags, notes: item.notes, stopped: item.stopped, state: state
            )
        }
        return RunLog(
            inputID: inputID, tool: log.tool, recipe: log.recipe, startedAt: log.startedAt, finishedAt: log.finishedAt,
            planned: log.planned, stopped: log.stopped,
            counts: RunLog.Counts(ok: counts.ok, flagged: counts.flagged, failed: counts.failed), items: items
        )
    }

    // MARK: Completeness

    func completenessSections(projectHasSources: Bool) -> [EvidenceSection] {
        var sections: [EvidenceSection] = []
        let originals = inputs.filter { $0.sourceFileID != nil }
        sections.append(EvidenceSection.summarizing(
            "inputs", originals.map { _ in .computed },
            empty: projectHasSources ? .unavailable : .notAssessed,
            emptyNote: projectHasSources ? "The project lists source files but holds none of their bytes." : "The project holds no imported files.",
            notes: ["SHA-256 shows each file is the one described; it does not validate the measurement."]
        ))
        var softwareNotes: [String] = []
        if software.build == nil { softwareNotes.append("No build identifier was given; only the version is recorded.") }
        softwareNotes.append("Processing steps carry parameter-format versions only; their numerical implementation is identified by the software version.")
        sections.append(EvidenceSection(section: "software", state: .computed, notes: softwareNotes))
        sections.append(EvidenceSection.summarizing(
            "processing", spectra.map { _ in .computed }, emptyNote: "The project holds no spectra."
        ))
        let unavailableFits = fits.filter { $0.diagnostics == nil }.count
        let warnedFits = fits.filter { !($0.diagnostics?.warnings.isEmpty ?? true) }.count
        var fitNotes: [String] = []
        if unavailableFits > 0 { fitNotes.append("\(unavailableFits) fit(s): \(FitResult.diagnosticsUnavailableMessage).") }
        if warnedFits > 0 { fitNotes.append("\(warnedFits) fit(s) carry solver warnings (not converged, a parameter on a bound, or parameters not determined); see each fit.") }
        sections.append(EvidenceSection.summarizing(
            "fits", fits.map(\.state), emptyNote: "The project holds no saved fits.", notes: fitNotes
        ))
        sections.append(EvidenceSection.summarizing(
            "references", references.map(\.state), emptyNote: "The project records no library references used."
        ))
        sections.append(EvidenceSection.summarizing(
            "identifications", identifications.map(\.state), emptyNote: "The project holds no saved library searches.",
            notes: identifications.isEmpty ? [] : ["Scores are similarities, not probabilities; a top hit is a candidate, not a confirmed identity."]
        ))
        // Predictions live only in a run log; one flagged outside the calibrated
        // domain marks the section, whatever the methods' own state.
        let outside = runLog?.items.filter { $0.state == .outsideValidatedDomain }.count ?? 0
        var quantNotes: [String] = []
        if outside > 0 {
            quantNotes.append("\(outside) run-log spectrum(s) have a prediction outside the calibrated range, below LOD/LOQ, or unlike the calibration spectra (T²/Q).")
        } else if runLog == nil, !quantification.isEmpty {
            quantNotes.append("Predictions are not stored in a project; without a run log, whether any lay outside the calibrated domain is not assessed.")
        }
        sections.append(EvidenceSection.summarizing(
            "quantification", quantification.map(\.state) + Array(repeating: .outsideValidatedDomain, count: outside),
            emptyNote: "The project holds no quantification methods.", notes: quantNotes
        ))
        sections.append(EvidenceSection.summarizing(
            "replicates", replicateGroups.map(\.state), emptyNote: "The project holds no averaged or median entries."
        ))
        sections.append(EvidenceSection(
            section: "exclusions", state: runLog == nil ? .notAssessed : .computed,
            counts: ["listed": exclusions.count],
            notes: runLog == nil
                ? ["Turned-off steps and flagged spectra are listed; batch failures are not assessed without a run log."]
                : ["Turned-off steps, flagged spectra and the run log's failed, flagged, stopped and skipped items are listed."]
        ))
        if let runLog {
            sections.append(EvidenceSection.summarizing("runLog", runLog.items.map(\.state), emptyNote: "The run log lists no spectra."))
        } else {
            sections.append(EvidenceSection(section: "runLog", state: .notAssessed, notes: ["No recipe run log was given."]))
        }
        sections.append(EvidenceSection(
            section: "review", state: .notAssessed,
            notes: ["SpectrumKit records no review sign-off, so nothing in this report is marked reviewed."]
        ))
        return sections
    }

    static func finite(_ value: Double) -> Double? { value.isFinite ? value : nil }

    static func finite(_ range: ClosedRange<Double>) -> ClosedRange<Double>? {
        range.lowerBound.isFinite && range.upperBound.isFinite ? range : nil
    }
}
