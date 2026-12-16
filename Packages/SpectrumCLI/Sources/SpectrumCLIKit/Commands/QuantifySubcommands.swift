import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit quantify measure`: one band or band ratio per spectrum.
struct QuantifyMeasureCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "measure",
        abstract: "Measure a band's area or height, or the ratio of two bands, on each spectrum."
    )

    @OptionGroup var input: InputOptions
    @OptionGroup var feature: FeatureOptions
    @OptionGroup var output: OutputOptions

    struct Row: Encodable {
        var spectrum: String
        var value: Double
        var bandValues: [Double]
        var bandPositions: [Double?]
        var warnings: [QuantWarning]
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        let feature = try feature.feature()
        let rows = try set.items.map { item in
            let measured = try QuantifyHelpers.run(item.name) { () throws(QuantificationError) in try item.spectrum.measure(feature) }
            return Row(spectrum: item.name, value: measured.value, bandValues: measured.bandValues,
                       bandPositions: measured.bandPositions, warnings: measured.warnings)
        }
        let ratio = feature.bands.count == 2
        let table = TextTable(
            header: ["Spectrum", ratio ? "Ratio" : "Value"] + (ratio ? ["Numerator", "Denominator"] : []) + ["Warnings"],
            numericColumns: ratio ? [1, 2, 3] : [1], rows: rows.map { row in
                [row.spectrum, Format.number(row.value)] + (ratio ? row.bandValues.map { Format.number($0) } : [])
                    + [row.warnings.map(\.rawValue).joined(separator: " ")]
            }
        )
        try output.emit(rows, tables: [table], in: context)
    }
}

/// `spectrumkit quantify calibrate`: a straight calibration line from standards.
struct QuantifyCalibrateCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "calibrate",
        abstract: "Fit a calibration line (response = intercept + slope × concentration) to standards.",
        discussion: """
        Prints slope, intercept, their standard errors and confidence intervals, R², \
        the residual standard deviation s, and LOD = 3.3·s/slope and LOQ = 10·s/slope \
        (ICH Q2), plus each standard's residual. Needs 3 standards, or 2 with --through-origin.
        """
    )

    @OptionGroup var input: InputOptions
    @OptionGroup var feature: FeatureOptions
    @OptionGroup var concentrations: ConcentrationOptions

    @Flag(name: .customLong("through-origin"), help: "Force the line through zero (no intercept).")
    var throughOrigin = false

    @Option(help: "Confidence level for intervals.")
    var confidence: Double = 0.95

    @OptionGroup var method: MethodOptions
    @OptionGroup var output: OutputOptions

    struct Report: Encodable {
        var method: QuantMethod
        var line: LinearCalibration
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        let feature = try feature.feature()
        let standards = try concentrations.standards(set, in: context)
        let line = try QuantifyHelpers.run("Calibration") { () throws(QuantificationError) in
            try LinearCalibration(feature: feature, standards: standards, throughOrigin: throughOrigin, confidenceLevel: confidence)
        }
        var prepared = method.method(.calibration(feature: feature, line: line))
        prepared.preprocessing = try QuantifyPreprocessing.common(set)
        let stored = try method.store(prepared, set: set, in: context)
        try output.emit(Report(method: stored, line: line), tables: QuantifyHelpers.tables(line), in: context)
    }
}

/// `spectrumkit quantify pls`: a PLS model from standards.
struct QuantifyPLSCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "pls",
        abstract: "Build a PLS model from standards, choosing the number of components by cross-validation.",
        discussion: """
        Prints RMSEC, RMSECV, R² and Q² for each number of components, and the count \
        Haaland and Thomas's F-test suggests (the fewest components not significantly \
        worse than the best). Every spectrum must share the first one's x and y units \
        and cover its --range values.
        """
    )

    enum ScalingArgument: String, ExpressibleByArgument, CaseIterable {
        case meanCenter = "mean-center", autoscale
        var scaling: PLSScaling { self == .meanCenter ? .meanCenter : .autoscale }
    }

    @OptionGroup var input: InputOptions
    @OptionGroup var concentrations: ConcentrationOptions

    @Option(name: .customLong("range"), help: "x range the model reads, low:high (repeatable). Default: the whole spectrum.")
    var ranges: [RangeArgument] = []

    @Option(help: "Number of components. Default: the suggested count.")
    var components: Int?

    @Option(name: .customLong("max-components"), help: "Most components to try.")
    var maxComponents: Int = 10

    @Option(help: "mean-center or autoscale.")
    var scaling: ScalingArgument = .meanCenter

    @Option(name: .customLong("cv"), help: "Cross-validation by independent sample: loo or blinds:K. Replicates with the same --sample-group are always held out together.")
    var crossValidation: String?

    @Option(name: .customLong("sample-group"), help: "spectrum-name=independent-sample-ID (repeatable). Give replicates the same ID. Unlisted spectra use their UUID.")
    var sampleGroups: [String] = []

    @OptionGroup var method: MethodOptions
    @OptionGroup var output: OutputOptions

    struct Report: Encodable {
        var method: QuantMethod
        var suggestedComponents: Int
        var components: Int
        var componentScores: [PLSComponentScore]
        var standards: [Standard]
    }

    struct Standard: Encodable {
        var name: String
        var concentration: Double
        var sampleID: String
        var fitted: Double
        var crossValidated: Double
    }

    func scheme() throws -> CrossValidationScheme? {
        guard let crossValidation else { return nil }
        if crossValidation == "loo" { return .leaveOneOut }
        if crossValidation.hasPrefix("blinds:"), let k = Int(crossValidation.dropFirst(7)), k >= 2 {
            return .venetianBlinds(folds: k)
        }
        throw CLIError("--cv expects loo or blinds:K (K ≥ 2); got \"\(crossValidation)\".")
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        let groups = try QuantifyPreprocessing.sampleGroups(sampleGroups, items: set.items)
        let standards = try concentrations.standards(set, in: context).map {
            PLSStandard(name: $0.name, spectrum: $0.spectrum, concentration: $0.concentration, sampleID: groups[$0.name])
        }
        let scheme = try scheme()
        let calibration = try QuantifyHelpers.run("PLS") { () throws(QuantificationError) in
            try PLSCalibration(
                standards: standards, ranges: ranges.map(\.range), scaling: scaling.scaling, components: components,
                maxComponents: maxComponents, crossValidation: scheme)
        }
        var prepared = method.method(.pls(calibration))
        prepared.preprocessing = try QuantifyPreprocessing.common(set)
        let stored = try method.store(prepared, set: set, in: context)
        let report = Report(
            method: stored, suggestedComponents: calibration.suggestedComponents,
            components: calibration.model.componentCount, componentScores: calibration.componentScores,
            standards: standards.indices.map {
                Standard(name: standards[$0].name, concentration: standards[$0].concentration, sampleID: standards[$0].sampleID,
                         fitted: calibration.fittedConcentrations[$0],
                         crossValidated: calibration.crossValidatedConcentrations[$0])
            })
        let scores = TextTable(
            header: ["Components", "RMSEC", "RMSECV", "R²", "Q²", ""],
            numericColumns: [0, 1, 2, 3, 4], rows: calibration.componentScores.map {
                [String($0.components), Format.number($0.rmsec), Format.number($0.rmsecv), Format.number($0.rSquared, digits: 5),
                 Format.number($0.qSquared, digits: 5),
                 [$0.components == calibration.suggestedComponents ? "suggested" : "",
                  $0.components == calibration.model.componentCount ? "used" : ""].filter { !$0.isEmpty }.joined(separator: ", ")]
            })
        let table = TextTable(
            header: ["Standard", "Sample group", "Known", "Fitted", "Cross-validated"],
            numericColumns: [2, 3, 4], rows: report.standards.map {
                [$0.name, $0.sampleID, Format.number($0.concentration), Format.number($0.fitted), Format.number($0.crossValidated)]
            })
        try output.emit(report, tables: [scores, table], in: context)
    }
}

/// `spectrumkit quantify predict`: apply a saved method to spectra.
struct QuantifyPredictCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "predict",
        abstract: "Predict concentrations with a method from --method-file, or one saved in a project input."
    )

    @OptionGroup var input: InputOptions

    @Option(name: .customLong("method-file"), help: "Method JSON written by `quantify calibrate` or `quantify pls`.")
    var methodFile: String?

    @Option(help: "Name or id of a method saved in the project input (its newest version unless --version).")
    var method: String?

    @Option(help: "With --method: use this saved version.")
    var version: Int?

    @Option(help: "For calibration lines: how many spectra of the sample were averaged into each input.")
    var replicates: Int?

    @Flag(name: .customLong("apply-preprocessing"), help: "Treat inputs as raw and run the saved method's frozen preprocessing before prediction. Refuses inputs already carrying history.")
    var applyPreprocessing = false

    @OptionGroup var output: OutputOptions

    func validate() throws {
        if let replicates, replicates < 1 {
            throw ValidationError("--replicates must be at least 1; got \(replicates).")
        }
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        let chosen = try resolve(set, in: context)
        try QuantifyHelpers.run(chosen.name) { () throws(QuantificationError) in try chosen.validate() }
        let isPLS = if case .pls = chosen.model { true } else { false }
        if isPLS, replicates != nil {
            throw CLIError("--replicates only applies to linear calibration methods, not PLS.")
        }
        let replicateCount = replicates ?? 1
        let results = try set.items.map { item in
            try QuantifyHelpers.run(item.name) { () throws(QuantificationError) in
                if applyPreprocessing {
                    guard item.history.isEmpty, let contract = chosen.preprocessing else {
                        throw .preprocessingMismatch("raw replay needs a recorded contract and inputs without applied history")
                    }
                    let processed = try contract.apply(to: item.spectrum)
                    return try chosen.predict(processed, replicates: replicateCount, appliedPreprocessing: contract)
                }
                return try chosen.predict(item.spectrum, replicates: replicateCount,
                                          appliedPreprocessing: QuantifyPreprocessing.contract(item))
            }
        }
        let unit = chosen.concentrationUnit.isEmpty ? "" : " (\(chosen.concentrationUnit))"
        // A line gives a confidence interval; PLS gives the two distance checks
        // (Hotelling T², residual Q) that say whether a spectrum is like the standards.
        let table = TextTable(
            header: ["Spectrum", "Concentration\(unit)"] + (isPLS ? ["T²", "Q"] : ["Lower", "Upper"]) + ["Flags"],
            numericColumns: [1, 2, 3], rows: results.map { result in
                var flags = result.warnings.map(\.rawValue)
                if result.belowDetectionLimit == true { flags.insert("below-LOD", at: 0) }
                else if result.belowQuantitationLimit == true { flags.insert("below-LOQ", at: 0) }
                let middle = isPLS
                    ? [Format.optional(result.hotellingT2), Format.optional(result.residualQ)]
                    : [Format.optional(result.interval?.lowerBound), Format.optional(result.interval?.upperBound)]
                return [result.spectrum, Format.number(result.concentration)] + middle + [flags.joined(separator: " ")]
            })
        try output.emit(results, tables: [table], in: context)
    }

    func resolve(_ set: InputSet, in context: CLIContext) throws -> QuantMethod {
        try Self.resolve(methodFile: methodFile, method: method, version: version, set: set, in: context)
    }

    /// The method a `--method-file`, or `--method` (and `--version`) from a project input, names.
    static func resolve(
        methodFile: String?, method: String?, version: Int?, set: InputSet, in context: CLIContext
    ) throws -> QuantMethod {
        if let methodFile {
            guard method == nil else { throw CLIError("Give --method-file or --method, not both.") }
            guard version == nil else { throw CLIError("--version only applies with --method, not --method-file.") }
            let data = try Data(contentsOf: context.url(for: methodFile))
            do {
                return try JSONOutput.decoder().decode(QuantMethod.self, from: data)
            } catch {
                throw CLIError("\(methodFile) is not a SpectrumKit method file (\(error.localizedDescription)).")
            }
        }
        guard let method else { throw CLIError("Give --method-file, or --method with a project input.") }
        // Look in every project, so input order never decides which method is used.
        var matches: [(project: LoadedProject, method: QuantMethod)] = []
        for loaded in set.projects {
            if let found = try QuantifyMethodsCommand.find(method, in: loaded.project) { matches.append((loaded, found)) }
        }
        guard let match = matches.first else { throw CLIError("No method \"\(method)\" in the project inputs.") }
        guard matches.count == 1 else {
            throw CLIError("\(matches.count) project inputs have a method \"\(method)\" ("
                + matches.map { "\($0.project.name): \($0.method.id.uuidString)" }.joined(separator: ", ")
                + "); give its id, or pass only one of those projects.")
        }
        guard let version else { return match.method }
        guard let exact = match.project.project.quantMethod(id: match.method.id, version: version) else {
            throw CLIError("\(match.project.name) has no version \(version) of \"\(match.method.name)\".")
        }
        return exact
    }
}

/// `spectrumkit quantify methods`: list the methods saved in projects.
struct QuantifyMethodsCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "methods",
        abstract: "List the quantification methods saved in projects, with every version."
    )

    @Argument(help: ".spectrumkit projects.")
    var projects: [String]

    @OptionGroup var output: OutputOptions

    struct Row: Encodable {
        var project: String
        var id: UUID
        var name: String
        var version: Int
        var kind: String
        var analyte: String
        var unit: String
        var date: Date
    }

    /// A method by id, or by name (newest version).
    /// The newest version of the method with this id, or the only current method
    /// with this name. Two methods sharing a name must be picked by id.
    static func find(_ key: String, in project: Project) throws -> QuantMethod? {
        if let id = UUID(uuidString: key), let method = project.latestQuantMethod(id: id) { return method }
        let named = project.currentQuantMethods.filter { $0.name == key }
        guard named.count <= 1 else {
            throw CLIError("\(named.count) methods are named \"\(key)\"; give one of their ids instead: "
                + named.map(\.id.uuidString).joined(separator: ", ") + ".")
        }
        return named.first
    }

    func execute(in context: CLIContext) throws {
        var rows: [Row] = []
        for path in projects {
            let url = context.url(for: path)
            let project = try ProjectStore.read(url)
            for method in project.quantMethods {
                let kind: String
                switch method.model {
                case .calibration(let feature, _): kind = feature.bands.count == 2 ? "ratio line" : "band line"
                case .pls(let pls): kind = "PLS, \(pls.model.componentCount) components"
                }
                rows.append(Row(project: url.lastPathComponent, id: method.id, name: method.name, version: method.version,
                                kind: kind, analyte: method.analyte, unit: method.concentrationUnit, date: method.date))
            }
        }
        let table = TextTable(
            header: ["Project", "Name", "Version", "Kind", "Analyte", "Unit", "Id"],
            numericColumns: [2], rows: rows.map { [$0.project, $0.name, String($0.version), $0.kind, $0.analyte, $0.unit, $0.id.uuidString] })
        try output.emit(rows, tables: [table], in: context)
    }
}

enum QuantifyHelpers {
    /// Runs a quantification step, prefixing its error with what it was working on.
    static func run<T>(_ label: String, _ body: () throws(QuantificationError) -> T) throws -> T {
        do {
            return try body()
        } catch {
            throw CLIError("\(label): \(error.description)")
        }
    }

    static func tables(_ line: LinearCalibration) -> [TextTable] {
        let percent = Format.number(line.confidenceLevel * 100)
        let summary = TextTable(
            header: ["Statistic", "Value", "\(percent) % interval"],
            numericColumns: [1], rows: [
                ["Slope", Format.number(line.slope), Format.range(line.slopeInterval)],
                ["Intercept", Format.number(line.intercept), line.interceptInterval.map(Format.range) ?? "fixed at 0"],
                ["Slope SE", Format.number(line.slopeStandardError), ""],
                ["Intercept SE", Format.optional(line.interceptStandardError), ""],
                ["R²", Format.number(line.rSquared, digits: 6), line.throughOrigin ? "uncentered" : ""],
                ["Adjusted R²", Format.number(line.adjustedRSquared, digits: 6), ""],
                ["Residual SD (s)", Format.number(line.residualStandardDeviation), "df \(line.degreesOfFreedom)"],
                ["LOD (3.3 s/slope)", Format.number(line.limitOfDetection), ""],
                ["LOQ (10 s/slope)", Format.number(line.limitOfQuantitation), ""],
            ])
        let standards = TextTable(
            header: ["Standard", "Concentration", "Response", "Residual"],
            numericColumns: [1, 2, 3], rows: zip(line.standards, line.residuals).map {
                [$0.0.name, Format.number($0.0.concentration), Format.number($0.0.response), Format.number($0.1)]
            })
        return [summary, standards]
    }
}
