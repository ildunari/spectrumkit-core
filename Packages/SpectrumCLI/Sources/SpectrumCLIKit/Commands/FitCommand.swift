import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit fit`: the fitting commands. A bare `spectrumkit fit FILE …` runs
/// `fit run`, so existing scripts keep working.
struct FitGroupCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fit",
        abstract: "Fit components to an x range (`fit run`, the default), or check whether the fit is uniquely determined (`fit stability`).",
        subcommands: [FitCommand.self, FitStabilityCommand.self],
        defaultSubcommand: FitCommand.self
    )
}

/// `spectrumkit fit run` (also plain `spectrumkit fit`): overlapping-band fitting
/// with locks, bounds and ties.
struct FitCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Fit Gaussian, Lorentzian or pseudo-Voigt components to an x range, with locks, bounds and ties.",
        discussion: """
        Components come from --component (repeatable), a --components JSON file, or \
        --auto (one per picked peak). A component is written as words:

          "gaussian center=1650 height=0.4 fwhm=20 lock=center fwhm.min=5 fwhm.max=40"
          "pseudo-voigt center=1630 fwhm.tie=1"          (FWHM follows component 1)
          "lorentzian center=1600 center.tie=1 center.offset=-50 height.tie=1 height.scale=0.5"

        Components are numbered 1, 2, … in the order given; ties refer to those numbers. \
        A missing height starts at the spectrum's value at the center, a missing FWHM \
        at a tenth of the range. docs/cli.md describes the JSON form.
        """
    )

    @OptionGroup var input: InputOptions

    @Option(help: "x range to fit, as low:high.")
    var range: RangeArgument

    @OptionGroup var componentOptions: FitComponentOptions

    @Option(help: "Also write the fitted curves (x, data, fit, components, residual) to this file: CSV, or TSV or XLSX by its extension.")
    var curve: String?

    @Flag(help: "Store the fit in the input project.")
    var save = false

    @OptionGroup var output: OutputOptions

    enum ModelArgument: String, ExpressibleByArgument, CaseIterable {
        case gaussian, lorentzian, pseudoVoigt = "pseudo-voigt"

        var model: PeakModel {
            switch self {
            case .gaussian: .gaussian
            case .lorentzian: .lorentzian
            case .pseudoVoigt: .pseudoVoigt
            }
        }

        init?(argument: String) {
            switch argument.lowercased() {
            case "gaussian", "gauss", "g": self = .gaussian
            case "lorentzian", "lorentz", "l": self = .lorentzian
            case "pseudo-voigt", "pseudovoigt", "voigt", "pv": self = .pseudoVoigt
            default: return nil
            }
        }
    }

    enum BaselineArgument: String, ExpressibleByArgument, CaseIterable {
        case none, constant, linear

        var value: FitBaseline {
            switch self {
            case .none: .none
            case .constant: .constant
            case .linear: .linear
            }
        }
    }

    func execute(in context: CLIContext) throws {
        var set = try input.load(in: context)
        if save && set.projects.isEmpty { throw CLIError("--save needs a .spectrumkit project input.") }
        if curve != nil && set.items.count != 1 {
            throw CLIError("--curve writes one fit; the inputs hold \(set.items.count) spectra.")
        }
        let specs = try componentOptions.specs(in: context)
        let options = componentOptions.fitOptions
        var reports: [FitReportOutput] = []
        for item in set.items {
            let spectrum = item.spectrum
            let components = try componentOptions.components(for: item, specs: specs, range: range.range)

            var revision = 0
            var entryID = item.entryID ?? UUID()
            if let projectIndex = item.projectIndex, let id = item.entryID,
               let entry = set.projects[projectIndex].project.entries.first(where: { $0.id == id }) {
                revision = entry.historyRevision
                entryID = id
            }
            let report: PeakFitReport
            do {
                report = try PeakFitter.fit(
                    spectrum, range: range.range, components: components,
                    entryID: entryID, historyRevision: revision, options: options
                )
            } catch {
                throw CLIError("\(item.name): \(ErrorMessages.describe(error))")
            }
            reports.append(FitReportOutput(item: item, report: report))

            if let curve {
                let data = zip(spectrum.xValues, spectrum.yValues).filter { range.range.contains($0.0) }.map(\.1)
                let source = FitTableExport.Source(
                    spectrumName: item.name, xUnit: spectrum.xUnit, yUnit: spectrum.yUnit,
                    result: report.result, uncertainties: report.uncertainties
                )
                let lowered = curve.lowercased()
                let format: TableFileFormat = lowered.hasSuffix(".tsv") ? .tsv : lowered.hasSuffix(".xlsx") ? .xlsx : .csv
                let bytes = try format.data(sheetName: "Fit curves") {
                    FitTableExport.curveTable(source, xValues: report.xValues, data: data, format: $0)
                }
                try FileWriting.write(bytes, to: context.url(for: curve))
            }
            if save, let projectIndex = item.projectIndex {
                var result = report.result
                // Record the Combine operands' revisions too, so the app sees when they change.
                if let revision = set.projects[projectIndex].project.effectiveRevision(of: result.entryID) {
                    result.effectiveRevision = revision
                }
                // A newly accepted result supersedes editable GUI inputs and older
                // results for this entry; reopening must show this completed fit.
                set.projects[projectIndex].project.fitDrafts.removeAll { $0.entryID == result.entryID }
                set.projects[projectIndex].project.fitResults.removeAll { $0.entryID == result.entryID }
                set.projects[projectIndex].project.fitResults.append(result)
            }
        }
        if save {
            for loaded in set.projects { try ProjectStore.write(loaded.project, to: loaded.url) }
        }

        switch output.format {
        case .csv, .tsv, .xlsx:
            let sources = reports.map {
                FitTableExport.Source(
                    spectrumName: $0.spectrum, xUnit: $0.xUnit, yUnit: $0.yUnit,
                    result: $0.result, uncertainties: $0.uncertaintiesByID
                )
            }
            try output.emitTable("Fit components", in: context) { FitTableExport.componentTable(sources, format: $0) }
        default:
            try output.emit(reports, tables: reports.map(\.table), in: context)
        }
    }
}

/// One component as given on the command line or in JSON, before it gets ids.
struct ComponentSpec {
    var number: Int
    var model: PeakModel = .gaussian
    var values: [FitParameter: Double] = [:]
    var locked: Set<FitParameter> = []
    var lower: [FitParameter: Double] = [:]
    var upper: [FitParameter: Double] = [:]
    var ties: [FitParameter: (component: Int, scale: Double, offset: Double)] = [:]

    init(number: Int) {
        self.number = number
    }

    /// Parses `gaussian center=1650 fwhm=20 lock=center fwhm.min=5 fwhm.tie=1 …`.
    init(words text: String, number: Int) throws {
        self.number = number
        let words = KeyValueWords(text)
        for word in words.bare {
            guard let model = FitCommand.ModelArgument(argument: word)?.model else {
                throw CLIError("Component \(number): \"\(word)\" is not a model (gaussian, lorentzian, pseudo-voigt) or key=value.")
            }
            self.model = model
        }
        var tieScales: [FitParameter: Double] = [:]
        var tieOffsets: [FitParameter: Double] = [:]
        var tieSources: [FitParameter: Int] = [:]
        for (key, value) in words.pairs {
            func number(_ text: String) throws -> Double {
                guard let n = Double(text), n.isFinite else {
                    throw CLIError("Component \(self.number): \(key)=\(text) is not a number.")
                }
                return n
            }
            if key == "model" {
                guard let model = FitCommand.ModelArgument(argument: value)?.model else {
                    throw CLIError("Component \(self.number): unknown model \"\(value)\".")
                }
                self.model = model
                continue
            }
            if key == "lock" || key == "locked" {
                for name in value.split(separator: ",") {
                    locked.insert(try Self.parameter(String(name), component: self.number))
                }
                continue
            }
            let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
            let parameter = try Self.parameter(parts[0], component: self.number)
            switch parts.count == 2 ? parts[1] : "" {
            case "": values[parameter] = try number(value)
            case "min": lower[parameter] = try number(value)
            case "max": upper[parameter] = try number(value)
            case "tie":
                guard let source = Int(value) else {
                    throw CLIError("Component \(self.number): \(key)=\(value) must name a component number.")
                }
                tieSources[parameter] = source
            case "scale": tieScales[parameter] = try number(value)
            case "offset": tieOffsets[parameter] = try number(value)
            case "lock", "locked":
                if ["true", "yes", "1"].contains(value.lowercased()) { locked.insert(parameter) }
            default:
                throw CLIError("Component \(self.number): unknown key \"\(key)\". Use <parameter>, <parameter>.min, .max, .tie, .scale or .offset.")
            }
        }
        for (parameter, source) in tieSources {
            ties[parameter] = (source, tieScales[parameter] ?? 1, tieOffsets[parameter] ?? 0)
        }
        let stray = Set(tieScales.keys).union(tieOffsets.keys).subtracting(tieSources.keys)
        if let parameter = stray.first {
            throw CLIError("Component \(self.number): \(parameter.rawValue).scale/.offset need \(parameter.rawValue).tie=<component>.")
        }
    }

    static func parameter(_ name: String, component: Int) throws -> FitParameter {
        switch name.lowercased() {
        case "center", "centre", "position", "x": return .center
        case "height", "h": return .height
        case "fwhm", "width", "w": return .fwhm
        case "mixing", "eta", "fraction": return .mixing
        default: throw CLIError("Component \(component): unknown parameter \"\(name)\" (center, height, fwhm, mixing).")
        }
    }

    /// Reads `[{"model": "gaussian", "center": 1650, "fwhm": 20, "lock": ["center"],
    /// "bounds": {"fwhm": [5, 40]}, "ties": {"fwhm": {"component": 1, "scale": 1, "offset": 0}}}]`.
    static func list(fromJSON data: Data) throws -> [ComponentSpec] {
        do {
            return try JSONDecoder().decode(ComponentListPayload.self, from: data).specs
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError("The components file is not valid JSON.")
        }
    }

    private struct DynamicCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int?
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { self.intValue = intValue; self.stringValue = "\(intValue)" }
    }

    private struct ComponentListPayload: Decodable {
        let specs: [ComponentSpec]

        init(from decoder: Decoder) throws {
            var arrayContainer: UnkeyedDecodingContainer
            if let topArray = try? decoder.unkeyedContainer() {
                arrayContainer = topArray
            } else if let object = try? decoder.container(keyedBy: DynamicCodingKey.self),
                      let key = DynamicCodingKey(stringValue: "components"),
                      object.contains(key),
                      let nested = try? object.nestedUnkeyedContainer(forKey: key) {
                arrayContainer = nested
            } else {
                throw CLIError("The components file must hold a list of components.")
            }

            var result: [ComponentSpec] = []
            var number = 0
            while !arrayContainer.isAtEnd {
                number += 1
                result.append(try ComponentSpec.decode(from: &arrayContainer, number: number))
            }
            self.specs = result
        }
    }

    private static func decode(from container: inout UnkeyedDecodingContainer, number: Int) throws -> ComponentSpec {
        guard let object = try? container.nestedContainer(keyedBy: DynamicCodingKey.self) else {
            throw CLIError("Component \(number) is not a JSON object.")
        }
        var spec = ComponentSpec(number: number)
        for key in object.allKeys {
            switch key.stringValue {
            case "model":
                guard let name = try? object.decode(String.self, forKey: key),
                      let model = FitCommand.ModelArgument(argument: name)?.model else {
                    throw CLIError("Component \(number): unknown model.")
                }
                spec.model = model
            case "lock", "locked":
                guard let names = try? object.decode([String].self, forKey: key) else {
                    throw CLIError("Component \(number): \(key.stringValue) must be a list of parameter names.")
                }
                for name in names { spec.locked.insert(try parameter(name, component: number)) }
            case "bounds":
                guard let map = try? object.nestedContainer(keyedBy: DynamicCodingKey.self, forKey: key) else {
                    throw CLIError("Component \(number): bounds must be a JSON object.")
                }
                for boundKey in map.allKeys {
                    let p = try parameter(boundKey.stringValue, component: number)
                    guard var pair = try? map.nestedUnkeyedContainer(forKey: boundKey), pair.count == 2 else {
                        throw CLIError("Component \(number): bounds.\(boundKey.stringValue) must be [low, high] (null for open).")
                    }
                    if !((try? pair.decodeNil()) ?? false) {
                        guard let low = try? pair.decode(Double.self), low.isFinite else {
                            throw CLIError("Component \(number): bounds.\(boundKey.stringValue)[0] must be a finite number.")
                        }
                        spec.lower[p] = low
                    }
                    if !((try? pair.decodeNil()) ?? false) {
                        guard let high = try? pair.decode(Double.self), high.isFinite else {
                            throw CLIError("Component \(number): bounds.\(boundKey.stringValue)[1] must be a finite number.")
                        }
                        spec.upper[p] = high
                    }
                }
            case "ties":
                guard let map = try? object.nestedContainer(keyedBy: DynamicCodingKey.self, forKey: key) else {
                    throw CLIError("Component \(number): ties must be a JSON object.")
                }
                for tieKey in map.allKeys {
                    let p = try parameter(tieKey.stringValue, component: number)
                    guard let tie = try? map.nestedContainer(keyedBy: DynamicCodingKey.self, forKey: tieKey),
                          let compKey = DynamicCodingKey(stringValue: "component"),
                          let source = try? tie.decode(Int.self, forKey: compKey) else {
                        throw CLIError("Component \(number): ties.\(tieKey.stringValue) needs {\"component\": <number>}.")
                    }
                    let allowedKeys: Set<String> = ["component", "scale", "offset"]
                    if let unknown = tie.allKeys.map(\.stringValue).sorted().first(where: { !allowedKeys.contains($0) }) {
                        throw CLIError("Component \(number): unknown key \"\(unknown)\" in ties.\(tieKey.stringValue).")
                    }
                    let scale: Double
                    if let scaleKey = DynamicCodingKey(stringValue: "scale"),
                       tie.contains(scaleKey), !((try? tie.decodeNil(forKey: scaleKey)) ?? false) {
                        guard let value = try? tie.decode(Double.self, forKey: scaleKey), value.isFinite else {
                            throw CLIError("Component \(number): ties.\(tieKey.stringValue).scale must be a finite number.")
                        }
                        scale = value
                    } else {
                        scale = 1
                    }
                    let offset: Double
                    if let offsetKey = DynamicCodingKey(stringValue: "offset"),
                       tie.contains(offsetKey), !((try? tie.decodeNil(forKey: offsetKey)) ?? false) {
                        guard let value = try? tie.decode(Double.self, forKey: offsetKey), value.isFinite else {
                            throw CLIError("Component \(number): ties.\(tieKey.stringValue).offset must be a finite number.")
                        }
                        offset = value
                    } else {
                        offset = 0
                    }
                    spec.ties[p] = (source, scale, offset)
                }
            default:
                let p = try parameter(key.stringValue, component: number)
                guard let value = try? object.decode(Double.self, forKey: key), value.isFinite else {
                    throw CLIError("Component \(number): \(key.stringValue) must be a finite number.")
                }
                spec.values[p] = value
            }
        }
        return spec
    }

    /// Builds the fitter's components, filling missing starting values and turning
    /// tie numbers into component ids. Without `spectrum` (a recipe template) a
    /// height must be given.
    static func components(_ specs: [ComponentSpec], spectrum: Spectrum?, range: ClosedRange<Double>) throws -> [FitComponent] {
        let ids = specs.map { _ in UUID() }
        let readout = spectrum.map(SpectrumReadout.init)
        return try specs.enumerated().map { index, spec in
            var values = spec.values
            var ties: [FitParameter: FitTie] = [:]
            for (parameter, tie) in spec.ties {
                // Range-check the 1-based number before subtracting, so Int.min cannot overflow.
                guard (1...specs.count).contains(tie.component), tie.component - 1 != index else {
                    throw CLIError("Component \(spec.number): \(parameter.rawValue).tie=\(tie.component) must name another component (1–\(specs.count)).")
                }
                ties[parameter] = FitTie(sourceID: ids[tie.component - 1], scale: tie.scale, offset: tie.offset)
                // A tied value is computed from its source; give it a start so validation passes.
                if values[parameter] == nil, let source = specs[tie.component - 1].values[parameter] {
                    values[parameter] = tie.scale * source + tie.offset
                }
            }
            guard let center = values[.center] else {
                throw CLIError("Component \(spec.number) needs a center (center=<x>, or center.tie=<component>).")
            }
            if values[.height] == nil && spec.ties[.height] == nil {
                // Without a spectrum (a recipe template) there is nothing to read it from.
                guard let readout else {
                    throw CLIError("Component \(spec.number) needs a starting height (height=<y>) in a recipe template.")
                }
                values[.height] = readout.value(at: center) ?? 0
            }
            if values[.fwhm] == nil && spec.ties[.fwhm] == nil {
                values[.fwhm] = (range.upperBound - range.lowerBound) / 10
            }
            var bounds: [FitParameter: ClosedRange<Double>] = [:]
            for parameter in Set(spec.lower.keys).union(spec.upper.keys) {
                let low = spec.lower[parameter] ?? -.greatestFiniteMagnitude
                let high = spec.upper[parameter] ?? .greatestFiniteMagnitude
                guard low <= high else {
                    throw CLIError("Component \(spec.number): \(parameter.rawValue).min is above \(parameter.rawValue).max.")
                }
                bounds[parameter] = low...high
            }
            return FitComponent(
                id: ids[index], model: spec.model, values: values,
                locked: spec.locked, bounds: bounds, ties: ties
            )
        }
    }
}

/// A finished fit, as printed.
struct FitReportOutput: Encodable {
    struct Component: Encodable {
        var number: Int
        var id: UUID
        var model: PeakModel
        var center: Double?
        var height: Double?
        var fwhm: Double?
        var mixing: Double?
        var area: Double?
        /// Standard errors by parameter; missing for locked, tied and bound-limited parameters.
        var uncertainties: [String: Double]
        var locked: [String]
        var bounds: [String: [Double]]
        var ties: [String: Tie]
    }

    struct Tie: Encodable {
        var component: Int
        var scale: Double
        var offset: Double
    }

    var spectrum: String
    var entryID: UUID?
    var xUnit: XUnit
    var yUnit: YUnit
    var range: [Double]
    var pointCount: Int
    var rSquared: Double?
    var residualVariance: Double?
    var termination: String
    var converged: Bool
    var iterations: Int
    var baseline: FitBaselineResult?
    var warnings: [String]
    var components: [Component]

    // Kept for the CSV table; not printed in JSON.
    var result: FitResult
    var uncertaintiesByID: [UUID: [FitParameter: Double]]

    private enum CodingKeys: String, CodingKey {
        case spectrum, entryID, xUnit, yUnit, range, pointCount, rSquared, residualVariance
        case termination, converged, iterations, baseline, warnings, components
    }

    init(item: LoadedSpectrum, report: PeakFitReport) {
        spectrum = item.name
        entryID = item.entryID
        xUnit = item.spectrum.xUnit
        yUnit = item.spectrum.yUnit
        result = report.result
        uncertaintiesByID = report.uncertainties
        range = [report.result.range.lowerBound, report.result.range.upperBound]
        pointCount = report.xValues.count
        rSquared = report.result.rSquared
        residualVariance = report.residualVariance
        termination = "\(report.termination)"
        converged = report.termination.isConverged
        iterations = report.iterations
        baseline = report.baseline
        let numbers = Dictionary(uniqueKeysWithValues: report.result.components.enumerated().map { ($1.id, $0 + 1) })
        warnings = report.warnings.map { warning in
            switch warning {
            case .notConverged: "The fit stopped at the iteration limit; the result may not be a minimum."
            case let .parameterAtBound(id, parameter): "Component \(numbers[id] ?? 0)'s \(parameter.rawValue) ended on a bound."
            case .parametersNotDetermined: "Some parameters are not determined by the data (components overlap or a width is unconstrained); no uncertainties."
            case .noDegreesOfFreedom: "Too few points to estimate uncertainties."
            }
        }
        components = report.result.components.enumerated().map { index, c in
            let shape = c.model.parameters
            func value(_ p: FitParameter) -> Double? { shape.contains(p) ? c.values[p] : nil }
            return Component(
                number: index + 1, id: c.id, model: c.model,
                center: value(.center), height: value(.height), fwhm: value(.fwhm), mixing: value(.mixing),
                area: c.area,
                uncertainties: Dictionary(uniqueKeysWithValues: (report.uncertainties[c.id] ?? [:]).map { ($0.rawValue, $1) }),
                locked: c.locked.map(\.rawValue).sorted(),
                bounds: Dictionary(uniqueKeysWithValues: c.bounds.map { ($0.rawValue, [$1.lowerBound, $1.upperBound]) }),
                ties: Dictionary(uniqueKeysWithValues: c.ties.map {
                    ($0.rawValue, Tie(component: numbers[$1.sourceID] ?? 0, scale: $1.scale, offset: $1.offset))
                })
            )
        }
    }

    var table: TextTable {
        func cell(_ value: Double?, _ error: Double?) -> ExportCell {
            guard let value else { return .number("") }
            if let error { return .text(Format.number(value) + " ± " + Format.number(error, digits: 2)) }
            return .number(Format.number(value))
        }
        return TextTable(
            title: "\(spectrum): \(Format.range(ClosedRange(uncheckedBounds: (range[0], range[1])))), R² \(Format.optional(rSquared, digits: 5)), \(termination)"
                + (warnings.isEmpty ? "" : "\n" + warnings.map { "  warning: " + $0 }.joined(separator: "\n")),
            header: ["#", "Model", "Center", "Height", "FWHM", "Mixing", "Area"],
            cells: components.map {
                [
                    .number("\($0.number)"), .text($0.model.exportTitle),
                    cell($0.center, $0.uncertainties["center"]), cell($0.height, $0.uncertainties["height"]),
                    cell($0.fwhm, $0.uncertainties["fwhm"]), cell($0.mixing, $0.uncertainties["mixing"]),
                    .number(Format.optional($0.area)),
                ]
            }
        )
    }
}
