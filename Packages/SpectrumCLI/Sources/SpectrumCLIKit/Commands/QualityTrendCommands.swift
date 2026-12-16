import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit quality`: the per-spectrum indicators (`check`, the default) and
/// check-standard drift monitoring (`baseline`, `trend`).
struct QualityCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "quality",
        abstract: "Flag quality problems in spectra, or follow a check standard against a frozen baseline.",
        subcommands: [QualityCheckCommand.self, QualityBaselineCommand.self, QualityTrendCommand.self],
        defaultSubcommand: QualityCheckCommand.self
    )
}

/// A declared band metric, `low:high:position|centroid|area`.
struct BandMetricArgument: ExpressibleByArgument {
    var metric: CheckStandardMetric

    init?(argument: String) {
        let parts = argument.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let a = Double(parts[0]), let b = Double(parts[1]), a.isFinite, b.isFinite, a != b,
              let kind = CheckStandardMetricKind(rawValue: parts[2].lowercased()), kind != .noise else { return nil }
        metric = CheckStandardMetric(kind: kind, range: min(a, b)...max(a, b))
    }
}

/// Input spectra with their acquisition dates.
struct QCInputs: ParsableArguments {
    @OptionGroup var input: InputOptions

    @Option(help: "CSV of file,date lines (ISO dates such as 2026-10-17 or 2026-10-17T09:30) naming each input by path, file name or spectrum name. Overrides the files' own date metadata.")
    var dates: String?

    /// Measures `metrics` on each input spectrum (as measured: a project entry as imported).
    func runs(_ metrics: [CheckStandardMetric], in context: CLIContext) throws -> [CheckStandardRun] {
        let set = try input.load(in: context)
        var dates = try QCDates.load(self.dates, in: context)
        let runs = set.items.map { item -> CheckStandardRun in
            let (acquired, source) = dates.date(for: item, in: set)
            return CheckStandardRun(measuring: set.measured(item), metrics: metrics, name: item.name, acquired: acquired, dateSource: source)
        }
        if !dates.unused.isEmpty {
            context.warn("\(self.dates ?? "--dates") names no input for: \(dates.unused.joined(separator: ", ")).")
        }
        return runs
    }
}

/// `spectrumkit quality baseline`: freeze a check-standard reference period.
struct QualityBaselineCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "baseline",
        abstract: "Freeze a check-standard baseline: mean and SD of declared band and noise metrics over a reference period.",
        discussion: """
        Give the reference runs of one check standard on one instrument and \
        protocol. Each --band is low:high:position, centroid or area (x units); each \
        --noise-region is low:high over a stretch you know is flat. The baseline \
        stores every run's values, their mean and SD, the date range and a lag-1 \
        autocorrelation, and is never updated afterwards: to start again, freeze a \
        new one with --replaces and --reason. Write it with -o baseline.json. The \
        limits it supports are for drift on this setup, not a pass threshold, a \
        calibration or an instrument qualification.
        """
    )

    @OptionGroup var inputs: QCInputs

    @Option(name: .customLong("band"), help: "A band metric low:high:kind, kind position, centroid or area (repeatable).")
    var bands: [BandMetricArgument] = []

    @Option(name: .customLong("noise-region"), help: "A flat region low:high whose rms noise is tracked (repeatable).")
    var noiseRegions: [RangeArgument] = []

    @Option(help: "Technique, as you describe it (e.g. \"FTIR-ATR diamond\"). Default: unknown.")
    var technique: String?
    @Option(help: "Your label for the instrument. Default: unknown.")
    var instrument: String?
    @Option(help: "Nominal resolution as you state it (e.g. \"4 cm-1\"). Default: unknown.")
    var resolution: String?
    @Option(help: "What the check guards (e.g. \"daily polystyrene check\"). Default: unknown.")
    var purpose: String?

    @Option(name: .customLong("min-runs"), help: "Reference runs a metric needs before a trend judges it. Default: 5.")
    var minimumRuns: Int = CheckStandardBaseline.defaultMinimumRuns

    @Option(help: "An earlier baseline JSON this one replaces (a reset). Needs --reason.")
    var replaces: String?
    @Option(help: "Why the baseline is reset, recorded in it.")
    var reason: String?

    @OptionGroup var output: OutputOptions

    func validate() throws {
        guard !bands.isEmpty || !noiseRegions.isEmpty else {
            throw ValidationError("Declare at least one --band low:high:position|centroid|area or --noise-region low:high.")
        }
        guard minimumRuns >= 2 else { throw ValidationError("--min-runs must be 2 or more.") }
        if replaces != nil, reason?.trimmingCharacters(in: .whitespaces).isEmpty ?? true {
            throw ValidationError("--replaces needs --reason, recorded in the new baseline.")
        }
        if replaces == nil, reason != nil { throw ValidationError("--reason applies only with --replaces.") }
    }

    func execute(in context: CLIContext) throws {
        let metrics = bands.map(\.metric) + noiseRegions.map { CheckStandardMetric(kind: .noise, range: $0.range) }
        let runs = try inputs.runs(metrics, in: context)
        let previous = try replaces.map { try CheckStandardBaselineFile.read($0, in: context) }
        let profile = QCProfile(technique: QCProfileValue(technique), instrument: QCProfileValue(instrument),
                                resolution: QCProfileValue(resolution), purpose: QCProfileValue(purpose))
        let baseline: CheckStandardBaseline
        do {
            baseline = try CheckStandardBaseline.freeze(runs: runs, metrics: metrics, profile: profile, minimumRuns: minimumRuns,
                                                         replacing: previous, resetReason: reason)
        } catch { throw CLIError(error.description) }
        baseline.warnings.forEach { context.warn($0) }
        let table = TextTable(
            header: ["Metric", "Runs", "Missing", "Mean", "SD", "Lag-1 r", "Problem"], numericColumns: [1, 2, 3, 4, 5],
            rows: baseline.statistics.map {
                [$0.metric, String($0.summary?.count ?? 0), String($0.missingRuns), Format.optional($0.mean),
                 Format.optional($0.standardDeviation), Format.optional($0.lag1Autocorrelation, digits: 3), $0.notAssessedReason ?? ""]
            })
        try output.emit(baseline, tables: [table], in: context)
    }
}

enum CheckStandardBaselineFile {
    static func read(_ path: String, in context: CLIContext) throws -> CheckStandardBaseline {
        let url = context.url(for: path)
        guard let data = FileManager.default.contents(atPath: url.path) else { throw CLIError("Cannot read the baseline \(path).") }
        do {
            return try JSONOutput.decoder().decode(CheckStandardBaseline.self, from: data)
        } catch {
            throw CLIError("\(path) is not a check-standard baseline: \(ErrorMessages.describe(error))")
        }
    }
}

/// `spectrumkit quality trend`: judge later runs against a frozen baseline.
struct QualityTrendCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "trend",
        abstract: "Compare check-standard runs with a frozen baseline: z per run and an EWMA for slow drift.",
        discussion: """
        Measures the baseline's metrics on each input and reports, per metric, the \
        value, z = (value − baseline mean) / baseline SD, and the EWMA with its \
        time-varying limits (NIST/SEMATECH e-Handbook §6.3.2.4). Each run is \
        withinLimits, outsideLimits (inspect or reacquire; nothing is changed) or \
        notAssessed (missing band, too few reference runs, unknown run order, \
        other units), which is not a pass. The EWMA needs the run order: runs are \
        sorted by date, and undated runs leave it not assessed unless \
        --assume-input-order. The baseline file is only read. Exit status is 0 \
        either way; use JSON output in scripts.
        """
    )

    @OptionGroup var inputs: QCInputs

    @Option(help: "The baseline JSON from `quality baseline`.")
    var baseline: String

    @Option(name: .customLong("ewma-lambda"), help: "EWMA weight on the newest run, above 0 and up to 1. Default: 0.2.")
    var ewmaLambda: Double = 0.2

    @Flag(name: .customLong("no-ewma"), help: "Judge each run by z alone.")
    var noEWMA = false

    @Option(name: .customLong("ewma-limit"), help: "EWMA limits in EWMA standard deviations (L). Default: 3.")
    var ewmaLimit: Double = 3

    @Option(name: .customLong("z-limit"), help: "A run is outside when |z| exceeds this. Default: 3.")
    var zLimit: Double = 3

    @Flag(name: .customLong("assume-input-order"), help: "Take undated runs in the order given, and say so in the report.")
    var assumeInputOrder = false

    @OptionGroup var output: OutputOptions

    func validate() throws {
        guard ewmaLambda > 0, ewmaLambda <= 1 else { throw ValidationError("--ewma-lambda must be above 0 and at most 1.") }
        guard ewmaLimit.isFinite, ewmaLimit > 0 else { throw ValidationError("--ewma-limit must be above 0.") }
        guard zLimit.isFinite, zLimit > 0 else { throw ValidationError("--z-limit must be above 0.") }
    }

    func execute(in context: CLIContext) throws {
        let frozen = try CheckStandardBaselineFile.read(baseline, in: context)
        let runs = try inputs.runs(frozen.metrics, in: context)
        let options = CheckStandardTrendOptions(zLimit: zLimit, ewmaLambda: noEWMA ? nil : ewmaLambda,
                                                ewmaLimit: ewmaLimit, assumeInputOrder: assumeInputOrder)
        let report: CheckStandardTrendReport
        do { report = try CheckStandardTrend.evaluate(runs, against: frozen, options: options) } catch { throw CLIError(error.description) }
        report.warnings.forEach { context.warn($0) }
        let table = TextTable(
            header: ["Run", "Acquired", "Metric", "Value", "z", "EWMA", "EWMA low", "EWMA high", "Outcome", "Reason"],
            numericColumns: [3, 4, 5, 6, 7],
            rows: report.runs.flatMap { run in
                run.metrics.map { m in
                    [run.name, run.acquired?.description ?? "unknown", m.metric, Format.optional(m.value), Format.optional(m.z, digits: 3),
                     Format.optional(m.ewma), Format.optional(m.ewmaLower), Format.optional(m.ewmaUpper), m.outcome.rawValue, m.reason ?? ""]
                }
            })
        let runsTable = TextTable(
            header: ["Run", "Acquired", "Date from", "Outcome", "Notes"], numericColumns: [],
            rows: report.runs.map { [$0.name, $0.acquired?.description ?? "unknown", $0.dateSource.rawValue, $0.outcome.rawValue, $0.notes.joined(separator: " ")] })
        let profile = report.profile
        let profileTable = TextTable(
            title: "Baseline profile", header: ["Field", "Value"], numericColumns: [],
            rows: [["Technique", profile.technique.label], ["Instrument", profile.instrument.label],
                   ["Resolution", profile.resolution.label], ["Purpose", profile.purpose.label]])
        try output.emit(report, tables: [profileTable, table, runsTable], in: context)
    }
}
