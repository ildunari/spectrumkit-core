import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit quantify validate`: evaluate a locked method on an external test set.
struct QuantifyValidateCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "validate",
        abstract: "Evaluate a saved method, unchanged, on external spectra with independent reference values.",
        discussion: """
        Predicts every input with the method exactly as saved (nothing is refitted) and \
        reports RMSEP, bias, SEP and R² of prediction, sample-balanced metrics, error by \
        batch, day, instrument and concentration bin, T²/Q and range warning counts, a \
        training-mean baseline and, with --band, a one-band line fitted on the method's own \
        calibration spectra. The independence check compares declared sample IDs, batches, \
        days and instruments with the calibration set. --group-by and --permutations refit \
        on calibration data only and are labelled as refits. These numbers describe this \
        external set; no prediction interval is claimed.
        """
    )

    enum GroupArgument: String, ExpressibleByArgument, CaseIterable {
        case batch, day, instrument
        var factor: QuantDesignFactor {
            switch self {
            case .batch: .batch
            case .day: .day
            case .instrument: .instrument
            }
        }
    }

    @OptionGroup var input: InputOptions

    @Option(name: .customLong("method-file"), help: "Method JSON written by `quantify calibrate` or `quantify pls`.")
    var methodFile: String?

    @Option(help: "Name or id of a method saved in a project input (its newest version unless --version).")
    var method: String?

    @Option(help: "With --method: use this saved version.")
    var version: Int?

    @Option(help: "External sheet: spectrum, reference, and optional sample_id, batch, day, instrument columns.")
    var sheet: String

    @Option(name: .customLong("calibration"),
            help: "A calibration spectrum file, folder or project (repeatable; named as when the method was built), for refits and --band.")
    var calibrationInputs: [String] = []

    @Option(name: .customLong("calibration-sheet"), help: "Calibration design sheet: spectrum and optional sample_id, batch, day, instrument.")
    var calibrationSheet: String?

    @Option(name: .customLong("group-by"), help: "Also run leave-one-group-out cross-validation on calibration data by this column (refits).")
    var groupBy: GroupArgument?

    @Option(help: "Permuted-target control: refits on shuffled calibration concentrations (0 skips).")
    var permutations: Int = 0

    @Option(help: "Seed for the permutations.")
    var seed: UInt64 = 1

    @Option(help: "Equal-width concentration bins over the calibration range (1 to 100).")
    var bins: Int = 3

    @OptionGroup(title: "Band baseline (--band)") var feature: FeatureOptions

    @Flag(name: .customLong("apply-preprocessing"), help: "Treat inputs (and --calibration spectra) as raw and run the method's frozen preprocessing first.")
    var applyPreprocessing = false

    @Option(help: "Method card: the population the method is meant for.")
    var population: String?
    @Option(help: "Method card: the sample matrix.")
    var matrix: String?
    @Option(name: .customLong("units-note"), help: "Method card: notes on units and reference basis.")
    var unitsNote: String?
    @Option(help: "Method card: acquisition conditions.")
    var acquisition: String?
    @Option(name: .customLong("reference-assay"), help: "Method card: the reference assay and its uncertainty.")
    var referenceAssay: String?

    @OptionGroup var output: OutputOptions

    func validate() throws {
        guard permutations >= 0, permutations <= 10_000 else { throw ValidationError("--permutations must be 0 to 10000.") }
        guard bins >= 1, bins <= 100 else { throw ValidationError("--bins must be 1 to 100.") }
        guard feature.band != nil || (feature.ratioTo == nil && feature.direction == nil) else {
            throw ValidationError("--ratio-to and --direction describe the single-band baseline; give --band too.")
        }
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        let chosen = try QuantifyPredictCommand.resolve(methodFile: methodFile, method: method, version: version, set: set, in: context)
        try QuantifyHelpers.run(chosen.name) { () throws(QuantificationError) in try chosen.validate() }

        let externalSheet = try QuantifyValidationSheet(path: sheet, requireReference: true, in: context)
        let externalRows = try externalSheet.match(set.items, calibrationHint: !calibrationInputs.isEmpty)
        let external = try zip(set.items, externalRows).map { item, row in
            let (spectrum, contract) = try prepared(item, method: chosen)
            return QuantExternalSample(name: item.name, spectrum: spectrum, reference: row.reference!, design: row.design,
                                       appliedPreprocessing: contract)
        }
        let calibration = try calibrationRows(method: chosen, in: context)
        let options = QuantValidationOptions(
            groupBy: groupBy?.factor, permutations: permutations, seed: seed,
            baselineFeature: feature.band == nil ? nil : try feature.feature(), concentrationBins: bins,
            notes: QuantMethodNotes(population: population, matrix: matrix, units: unitsNote,
                                    acquisition: acquisition, referenceAssay: referenceAssay))
        let report = try QuantifyHelpers.run("Validation") { () throws(QuantificationError) in
            try QuantExternalValidation.evaluate(method: chosen, external: external, calibration: calibration, options: options)
        }
        try output.emit(report, tables: QuantifyValidateTables.tables(report, unit: chosen.concentrationUnit), in: context)
    }

    /// The spectrum to predict and the provenance it carries, as `quantify predict` does.
    private func prepared(_ item: LoadedSpectrum, method: QuantMethod) throws -> (Spectrum, QuantPreprocessing?) {
        guard applyPreprocessing else { return (item.spectrum, QuantifyPreprocessing.contract(item)) }
        return try QuantifyHelpers.run(item.name) { () throws(QuantificationError) in
            guard item.history.isEmpty, let contract = method.preprocessing else {
                throw .preprocessingMismatch("raw replay needs a recorded contract and inputs without applied history")
            }
            return (try contract.apply(to: item.spectrum), contract)
        }
    }

    /// Calibration spectra and design rows, matched to the method's standards by name.
    private func calibrationRows(method: QuantMethod, in context: CLIContext) throws -> [QuantCalibrationRow] {
        let design = try calibrationSheet.map { try QuantifyValidationSheet(path: $0, requireReference: false, in: context) }
        var rows: [String: QuantCalibrationRow] = [:]
        var order: [String] = []
        // Design row name -> the calibration spectrum that took it; one row is one standard.
        var usedDesignRows: [String: String] = [:]
        if !calibrationInputs.isEmpty {
            let set = try InputSet.load(calibrationInputs, entries: [], options: input.importOptions, context: context)
            for item in set.items {
                guard rows[item.name] == nil else { throw CLIError("Two --calibration spectra are named \"\(item.name)\".") }
                let (spectrum, contract) = try prepared(item, method: method)
                let designRow = design?.row(for: item)
                if let designRow, let design,
                   let first = usedDesignRows.updateValue(QuantifyValidationSheet.label(item), forKey: designRow.name) {
                    throw CLIError("""
                        \(design.path) row "\(designRow.name)" matches two --calibration spectra, \(first) and \
                        \(QuantifyValidationSheet.label(item)); give each standard its own row.
                        """)
                }
                rows[item.name] = QuantCalibrationRow(
                    name: item.name, spectrum: spectrum, design: designRow?.design ?? QuantSampleDesign(),
                    appliedPreprocessing: contract)
                order.append(item.name)
            }
        }
        // Design rows for standards without a spectrum here (calibration lines need none).
        for row in design?.rows.values.sorted(by: { $0.name < $1.name }) ?? []
        where usedDesignRows[row.name] == nil && rows[row.name] == nil {
            rows[row.name] = QuantCalibrationRow(name: row.name, design: row.design)
            order.append(row.name)
        }
        return order.map { rows[$0]! }
    }
}
