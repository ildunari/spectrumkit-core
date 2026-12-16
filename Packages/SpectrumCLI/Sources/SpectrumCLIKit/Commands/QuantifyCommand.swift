import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit quantify`: band ratios, calibration lines, PLS models and predictions.
struct QuantifyCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "quantify",
        abstract: "Measure bands and ratios, build calibration lines or PLS models, and predict concentrations.",
        discussion: """
        A typical run: measure the feature on standards, fit a method, then predict unknowns.

          spectrumkit quantify calibrate standards/*.csv --concentrations conc.csv \\
              --band 1740:1770 --ratio-to 2940:2970 --method-file drug.json
          spectrumkit quantify predict unknowns/*.csv --method-file drug.json -f table

        Concentrations come from a two-column file (spectrum name, concentration) or \
        --concentration name=value. Names match the spectrum name, then the file name \
        without its extension. Saved methods record processing history and reference \
        data. Prediction requires matching history, or --apply-preprocessing on raw inputs. \
        Plain text inputs have no earlier processing provenance; their supplied values \
        are the declared input. Give PLS replicates the same --sample-group identity.
        """,
        subcommands: [
            QuantifyMeasureCommand.self,
            QuantifyCalibrateCommand.self,
            QuantifyPLSCommand.self,
            QuantifyPredictCommand.self,
            QuantifyMethodsCommand.self,
            QuantifyValidateCommand.self,
        ]
    )
}

/// `--band`, `--ratio-to` and how they are measured, shared by `measure` and `calibrate`.
struct FeatureOptions: ParsableArguments {
    @Option(help: "The band, as low:high in the spectra's x unit.")
    var band: RangeArgument?

    @Option(name: .customLong("ratio-to"), help: "Divide by this second band (low:high), which cancels path length or film thickness.")
    var ratioTo: RangeArgument?

    @Option(help: "area or height.")
    var measure: MeasureArgument = .area

    @Option(help: "zero (y = 0) or linear (straight line between the range ends).")
    var baseline: IntegrateCommand.Baseline = .linear

    @Option(help: "With --measure height: maxima or minima. Default: minima for %T, maxima otherwise.")
    var direction: DirectionArgument?

    enum MeasureArgument: String, ExpressibleByArgument, CaseIterable {
        case area, height
        var kind: BandMeasureKind { self == .area ? .area : .height }
    }

    func feature() throws -> QuantFeature {
        guard let band else { throw ValidationError("Give the band to measure with --band low:high.") }
        func make(_ range: RangeArgument, _ name: String) -> QuantBand {
            QuantBand(name: name, range: range.range, baseline: baseline.value, kind: measure.kind, direction: direction?.direction)
        }
        let numerator = make(band, "\(Format.number(band.range.lowerBound))–\(Format.number(band.range.upperBound))")
        guard let ratioTo else { return .band(numerator) }
        return .ratio(
            numerator: numerator,
            denominator: make(ratioTo, "\(Format.number(ratioTo.range.lowerBound))–\(Format.number(ratioTo.range.upperBound))"))
    }
}

/// Where known concentrations come from, shared by `calibrate` and `pls`.
struct ConcentrationOptions: ParsableArguments {
    @Option(help: "Two-column CSV/TSV: spectrum name, concentration. A header row is skipped.")
    var concentrations: String?

    @Option(name: .customLong("concentration"), help: "name=value for one standard (repeatable).")
    var pairs: [String] = []

    func table(in context: CLIContext) throws -> [String: Double] {
        var table: [String: Double] = [:]
        if let concentrations {
            let text = String(decoding: try Data(contentsOf: context.url(for: concentrations)), as: UTF8.self)
            for (number, fields) in Self.rows(of: text).enumerated() {
                let fields = fields.map { $0.trimmingCharacters(in: .whitespaces) }
                guard fields.count >= 2, !fields[0].isEmpty else { continue }
                // A decimal comma ("0,25") reads as a point.
                guard let value = Double(fields[1].replacingOccurrences(of: ",", with: ".")), value.isFinite else {
                    if number == 0 { continue } // header
                    throw CLIError("\(concentrations), row \(number + 1): \"\(fields[1])\" is not a finite number.")
                }
                if let earlier = table[fields[0]], earlier != value {
                    throw CLIError("\(concentrations) gives \"\(fields[0])\" twice, as \(earlier) and \(value).")
                }
                table[fields[0]] = value
            }
        }
        for pair in pairs {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            let name = parts.first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard parts.count == 2, !name.isEmpty,
                  let value = Double(parts[1].trimmingCharacters(in: .whitespaces)), value.isFinite else {
                throw CLIError("--concentration expects name=value with a finite number; got \"\(pair)\".")
            }
            if let earlier = table[name], earlier != value {
                throw CLIError("\"\(name)\" is given two concentrations, \(earlier) and \(value).")
            }
            table[name] = value
        }
        guard !table.isEmpty else { throw CLIError("Give concentrations with --concentrations file or --concentration name=value.") }
        return table
    }

    /// Splits delimited text into rows of fields, honouring double quotes, so a name
    /// such as `"Sample, batch 2"` stays one field and `""` inside quotes is a quote.
    /// The delimiter is tab, semicolon or comma, whichever the first non-blank row uses
    /// outside quotes, in that order (semicolon files often use decimal commas).
    /// Blank rows are dropped.
    static func rows(of text: String) -> [[String]] {
        // Sniff the delimiter on the first line with something on it.
        let firstLine = text.split(whereSeparator: \.isNewline)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        var unquoted = ""
        var quoted = false
        for character in firstLine {
            if character == "\"" { quoted.toggle() } else if !quoted { unquoted.append(character) }
        }
        let separator: Character = unquoted.contains("\t") ? "\t" : (unquoted.contains(";") ? ";" : ",")

        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var characters = Array(text)[...]
        func endRow() {
            row.append(field)
            field = ""
            if row.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { rows.append(row) }
            row = []
        }
        while let character = characters.popFirst() {
            if inQuotes {
                if character == "\"" {
                    if characters.first == "\"" { field.append("\""); characters.removeFirst() } else { inQuotes = false }
                } else {
                    field.append(character)
                }
            } else if character == "\"" {
                inQuotes = true
            } else if character == separator {
                row.append(field)
                field = ""
            } else if character.isNewline {
                endRow()
            } else {
                field.append(character)
            }
        }
        endRow()
        return rows
    }

    /// The known concentration of each input spectrum. Every spectrum must have one.
    func standards(_ set: InputSet, in context: CLIContext) throws -> [(name: String, spectrum: Spectrum, concentration: Double)] {
        let table = try table(in: context)
        return try set.items.map { item in
            guard let value = Self.lookUp(item, in: table) else {
                throw CLIError("No concentration for \"\(item.name)\". Add it to the concentrations, or leave the spectrum out.")
            }
            return (item.name, item.spectrum, value)
        }
    }

    static func lookUp(_ item: LoadedSpectrum, in table: [String: Double]) -> Double? {
        if let value = table[item.name] { return value }
        if let file = item.source?.file {
            let stem = (file as NSString).deletingPathExtension
            return table[stem] ?? table[file]
        }
        return nil
    }
}

/// Naming a method and where it is saved, shared by `calibrate` and `pls`.
struct MethodOptions: ParsableArguments {
    @Option(help: "Method name. Default: the analyte, or \"Method\"; with --replace, the old name.")
    var name: String?

    @Option(help: "What is measured, such as PEG or drug load. With --replace, defaults to the old one.")
    var analyte: String?

    @Option(help: "Concentration unit, such as mg/mL or % w/w (display only). With --replace, defaults to the old one.")
    var unit: String?

    @Option(name: .customLong("method-file"), help: "Write the method as JSON here, for `quantify predict --method-file`.")
    var methodFile: String?

    @Flag(help: "Store the method in the input project (a new version if --replace names one there).")
    var save = false

    @Option(help: "With --save: the name or id of a method in the project this one revises.")
    var replace: String?

    func validate() throws {
        if !save && replace != nil {
            throw ValidationError("--replace requires --save.")
        }
    }

    func method(_ model: QuantMethod.Model) -> QuantMethod {
        let analyte = analyte ?? ""
        return QuantMethod(
            name: name ?? (analyte.isEmpty ? "Method" : analyte), analyte: analyte, concentrationUnit: unit ?? "", model: model)
    }

    /// Writes the method file and saves into the project, as asked. The method file
    /// is written before the project, so a failed write leaves the project unchanged
    /// and a retry does not add a second version.
    func store(_ method: QuantMethod, set: InputSet, in context: CLIContext) throws -> QuantMethod {
        var stored = method
        var project: Project?
        if save {
            guard set.projects.count == 1 else { throw CLIError("--save needs exactly one .spectrumkit project input.") }
            var updated = set.projects[0].project
            if let replace {
                guard let old = try QuantifyMethodsCommand.find(replace, in: updated) else {
                    throw CLIError("No method \"\(replace)\" in \(set.projects[0].name).")
                }
                // Options left out keep the saved method's values, so a refit does
                // not rename it or drop its analyte and unit.
                stored = QuantMethod(
                    id: old.id, name: name ?? old.name, analyte: analyte ?? old.analyte,
                    concentrationUnit: unit ?? old.concentrationUnit, model: method.model, preprocessing: method.preprocessing)
            }
            stored = updated.saveQuantMethod(stored)
            project = updated
        }
        if let methodFile {
            try FileWriting.write(JSONOutput.encode(stored, pretty: true), to: context.url(for: methodFile))
        }
        if let project { try ProjectStore.write(project, to: set.projects[0].url) }
        return stored
    }
}
