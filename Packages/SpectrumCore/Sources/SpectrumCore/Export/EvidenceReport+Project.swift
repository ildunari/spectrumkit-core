import Foundation

// Builds an EvidenceReport from a project as saved: inputs, software, processing
// histories, fits and references here; quantification, replicates, exclusions,
// the run log and the completeness check in EvidenceReport+Sections.swift.
// Nothing is recomputed: every number comes from the saved result objects.

extension EvidenceReport {
    public init(project: Project, options: EvidenceOptions) {
        let shared = options.disclosure == .shared
        let entryIDs = project.entries.map(\.id)
        let snapshot = project.manifestSnapshot(for: entryIDs, includingOperands: true)
        // Spectrum names can be file paths; share mode keeps only the file name.
        let names = Dictionary(project.entries.map { ($0.id, Self.label($0.spectrum.name, shared: shared)) }, uniquingKeysWith: { first, _ in first })

        // Inputs: the stored originals, then the project file and run log when given.
        var inputs = snapshot.inputs
        var bundled: [String: String] = [:]
        if !shared {
            for input in inputs { if let id = input.id { bundled[id] = EvidenceBundle.inputPath(for: input) } }
        }
        if let json = options.projectJSON {
            let path = options.projectPath.map { ($0 as NSString).appendingPathComponent(ProjectArchive.projectFileName) }
            let input = ExportManifest.Input(fileName: ProjectArchive.projectFileName, data: json, path: shared ? nil : path, format: "spectrumkitProject")
            inputs.append(input)
            if !shared, let id = input.id { bundled[id] = EvidenceBundle.inputPath(for: input) }
        }
        var runLogInputID: String?
        if let run = options.runLog {
            let input = ExportManifest.Input(fileName: run.fileName, data: run.data, path: shared ? nil : run.path, format: "batchRunLog")
            runLogInputID = input.id
            inputs.append(input)
            if !shared, let id = input.id { bundled[id] = EvidenceBundle.inputPath(for: input) }
        }
        if shared { inputs = inputs.map(Self.scrubbed) }

        let sourceNames = Dictionary(project.sourceFiles.map { ($0.id, $0.fileName) }, uniquingKeysWith: { first, _ in first })
        let records = project.entries.map { entry in
            ExportManifest.SpectrumRecord(
                name: names[entry.id] ?? entry.spectrum.name, entryID: entry.id, sourceFile: entry.sourceFileID.flatMap { sourceNames[$0] },
                history: entry.history
            )
        }

        let linked = snapshot.linked(records)
        evidenceVersion = Self.currentVersion
        generatedAt = ExportManifest.timestamp(options.generatedAt)
        software = Software(tool: options.tool, build: options.build, algorithms: Self.algorithms(in: project))
        disclosure = Disclosure(mode: options.disclosure.rawValue, omitted: shared ? Self.sharedOmissions : [])
        self.project = ProjectInfo(
            name: options.projectName, path: shared ? nil : options.projectPath,
            formatVersion: Project.currentFormatVersion, spectrumCount: project.entries.count
        )
        self.inputs = inputs
        bundledInputs = bundled
        spectra = shared ? linked.map { record in
            var record = record
            record.sourceFile = record.sourceFile.map(Self.fileNameOnly)
            record.combinedFrom = record.combinedFrom.map(Self.sharedOrigin)
            return record
        } : linked
        fits = Self.fits(in: project, names: names)
        references = Self.references(in: project, library: options.library, shared: shared)
        identifications = (project.identifications ?? []).map { record in
            Identification(
                entryID: record.entryID, spectrum: names[record.entryID], date: record.date,
                methods: record.methods, hits: record.hits, state: .computed
            )
        }
        quantification = Self.quantification(in: project)
        replicateGroups = Self.replicateGroups(in: project, names: names)
        exclusions = Self.exclusions(in: project, names: names, runLog: options.runLog?.log, shared: shared)
        runLog = options.runLog.map { Self.runLog($0.log, inputID: runLogInputID, shared: shared) }
        limitations = Self.limitations
        completeness = []
        completeness = completenessSections(projectHasSources: !project.sourceFiles.isEmpty)
    }

    /// What a shared report leaves out, as written in its disclosure.
    public static let sharedOmissions = [
        "Absolute paths: the project, project file and run log paths are left out, and metadata values that look like absolute paths are replaced with \"[omitted: path]\".",
        "Raw spectra: the original files, the project file and the run log are not included in the bundle. Their SHA-256 hashes are listed, so whoever holds the files can check them (`spectrumkit project evidence --verify <bundle> --project <project>`).",
        "Run log source files are reduced to their file names."
    ]

    // MARK: Inputs and software

    static func scrubbed(_ input: ExportManifest.Input) -> ExportManifest.Input {
        var input = input
        input.path = nil
        input.fileName = fileNameOnly(input.fileName)
        input.importOptions = input.importOptions?.mapValues(scrubbedValue)
        input.metadata = input.metadata?.mapValues(scrubbedValue)
        return input
    }

    static func looksLikeAbsolutePath(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("/") || text.hasPrefix("~/") || text.hasPrefix("\\\\") || text.hasPrefix("file:") { return true }
        // C:\… or C:/…
        let characters = Array(text)
        return characters.count >= 3 && characters[0].isLetter && characters[1] == ":" && (characters[2] == "\\" || characters[2] == "/")
    }

    /// The last component of a path written with either separator, so a Windows
    /// path such as `C:\Users\Alice\sample.csv` keeps only `sample.csv` on
    /// every platform (`lastPathComponent` splits on "/" only).
    /// A name as the report shows it: in share mode a path-like name keeps only
    /// its file name.
    static func label(_ name: String, shared: Bool) -> String {
        shared && looksLikeAbsolutePath(name) ? fileNameOnly(name) : name
    }

    /// A combined origin with path-like member names reduced, at every level.
    static func sharedOrigin(_ origin: ExportManifest.CombinedOrigin) -> ExportManifest.CombinedOrigin {
        var origin = origin
        origin.members = origin.members.map { member in
            var member = member
            member.name = member.name.map { label($0, shared: true) }
            member.combinedFrom = member.combinedFrom.map(sharedOrigin)
            return member
        }
        return origin
    }

    static func fileNameOnly(_ path: String) -> String {
        let parts = path.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true)
        return parts.last.map(String.init) ?? path
    }

    static func scrubbedValue(_ value: String) -> String {
        looksLikeAbsolutePath(value) ? "[omitted: path]" : value
    }

    static func algorithms(in project: Project) -> [AlgorithmVersion] {
        var set = Set<AlgorithmVersion>()
        for source in project.sourceFiles {
            set.insert(AlgorithmVersion(component: "decoder", version: source.decoderVersion, origin: "recorded"))
        }
        for fit in project.fitResults {
            if let d = fit.diagnostics {
                set.insert(AlgorithmVersion(component: "fit solver \(d.solver)", version: String(d.solverVersion), origin: "recorded"))
            }
        }
        for entry in project.entries {
            for step in entry.history {
                set.insert(AlgorithmVersion(
                    component: "processing step \(step.kind.rawValue) parameters", version: String(step.parameters.version), origin: "thisBuild"
                ))
            }
        }
        set.insert(AlgorithmVersion(component: "project format", version: String(Project.currentFormatVersion), origin: "thisBuild"))
        set.insert(AlgorithmVersion(component: "export manifest", version: String(ExportManifest.currentVersion), origin: "thisBuild"))
        set.insert(AlgorithmVersion(component: "fit diagnostics", version: String(FitDiagnostics.currentVersion), origin: "thisBuild"))
        set.insert(AlgorithmVersion(component: "evidence report", version: String(currentVersion), origin: "thisBuild"))
        return set.sorted()
    }

    // MARK: Fits and references

    static func fits(in project: Project, names: [UUID: String]) -> [Fit] {
        let dependencies = project.dependencies
        return project.fitResults.map { result in
            let upToDate = !result.isStale(in: dependencies)
            var notes: [String] = []
            // No diagnostics: unavailable, whatever else holds. A stale fit describes
            // earlier data, so it is not assessed against the current spectrum.
            let state: EvidenceState = result.diagnostics == nil ? .unavailable : (upToDate ? .computed : .notAssessed)
            if !upToDate {
                notes.append("Stale: the spectrum's processing changed after this fit, so it describes an earlier version of the data.")
            }
            if let d = result.diagnostics {
                if !d.converged { notes.append("The solver did not converge (\(d.termination)).") }
                notes += d.warnings.map(\.message)
            }
            notes.append("Residual compared with the spectrum's noise was not assessed in this report.")
            let finite = result.residual.filter(\.isFinite)
            let rms = finite.isEmpty ? nil : (finite.reduce(0) { $0 + $1 * $1 } / Double(finite.count)).squareRoot()
            return Fit(
                fitID: result.id, entryID: result.entryID, spectrum: names[result.entryID], range: result.range,
                xUnit: result.xUnit, yUnit: result.yUnit, baseline: result.baseline, components: result.components,
                rSquared: result.rSquared.flatMap { $0.isFinite ? $0 : nil }, residualPoints: result.residual.count,
                residualRMS: rms, upToDate: upToDate, diagnostics: result.diagnostics,
                diagnosticsNote: result.diagnostics == nil ? FitResult.diagnosticsUnavailableMessage : nil,
                state: state, notes: notes
            )
        }
    }

    static func references(in project: Project, library: [ReferenceEntry]?, shared: Bool = false) -> [Reference] {
        let byID = Dictionary((library ?? []).map { ($0.spectrum.id, $0) }, uniquingKeysWith: { first, _ in first })
        return project.referencesUsed.map { use in
            var reference = Reference(
                referenceID: use.referenceID, recordedHash: use.contentHash, name: nil, source: nil, license: nil,
                attribution: nil, libraryHashMatches: nil, state: .notAssessed, notes: []
            )
            guard library != nil else {
                reference.notes.append("No reference library was given, so its name, source and license were not looked up.")
                return reference
            }
            guard let entry = byID[use.referenceID] else {
                reference.notes.append("The given library does not hold this reference.")
                return reference
            }
            // Library text is free-form, so a shared report scrubs path-like values.
            func text(_ value: String?) -> String? { shared ? value.map(scrubbedValue) : value }
            reference.name = shared ? label(entry.name, shared: true) : entry.name
            reference.source = text(entry.provenance.source)
            reference.license = text(entry.provenance.license)
            reference.attribution = text(entry.provenance.attribution)
            let matches = entry.contentHash == use.contentHash
            reference.libraryHashMatches = matches
            if matches {
                reference.state = .computed
            } else {
                reference.notes.append("The library's copy changed after the project used it; the source and license shown are the current copy's.")
            }
            if entry.provenance.license == nil { reference.notes.append("The library records no license for this reference.") }
            return reference
        }
    }
}
