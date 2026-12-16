import Foundation

// Fit exports (M7 with M9): the fitted components as a table, and the fitted curves
// point by point, so a figure can be redrawn elsewhere from the same numbers.

/// Writes peak-fit results as CSV or TSV.
public enum FitTableExport {
    /// One fit, with what the tables need to label it.
    public struct Source: Sendable, Hashable {
        public var spectrumName: String
        public var xUnit: XUnit
        public var yUnit: YUnit
        public var result: FitResult
        /// Standard errors by component id, from ``PeakFitReport/uncertainties``.
        /// Empty when the fit was restored from a saved project.
        public var uncertainties: [UUID: [FitParameter: Double]]
        /// True when the fit was made before the spectrum's latest processing change.
        public var isStale: Bool

        public init(
            spectrumName: String,
            xUnit: XUnit,
            yUnit: YUnit,
            result: FitResult,
            uncertainties: [UUID: [FitParameter: Double]] = [:],
            isStale: Bool = false
        ) {
            self.spectrumName = spectrumName
            self.xUnit = xUnit
            self.yUnit = yUnit
            self.result = result
            self.uncertainties = uncertainties
            self.isStale = isStale
        }
    }

    public static let componentHeader = [
        "Spectrum", "Component", "Model",
        "Center", "Center SE", "Height", "Height SE", "FWHM", "FWHM SE", "Mixing", "Mixing SE",
        "Area", "Area (%)", "Locked", "Tied", "Range low", "Range high", "R2", "X unit", "Y unit", "Up to date",
    ]

    /// One row per component, numbered by position along x as the plot reads it
    /// (high to low for wavenumber). SE columns are empty for locked parameters,
    /// parameters that ended on a bound, and fits restored from a saved project.
    public static func componentTable(_ sources: [Source], format: DelimitedFormat, numberStyle: ExportNumberStyle = .roundTrip) -> String {
        var writer = DelimitedTextWriter(format: format)
        writer.appendRow(componentHeader.map(ExportCell.text))
        for source in sources {
            let components = ordered(source.result.components, unit: source.xUnit)
            let totalArea = components.compactMap(\.area).reduce(0, +)
            let numbers = Dictionary(components.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { first, _ in first })
            for (index, component) in components.enumerated() {
                let errors = source.uncertainties[component.id] ?? [:]
                func value(_ parameter: FitParameter) -> String {
                    guard component.model.parameters.contains(parameter) else { return "" }
                    return component.values[parameter].map(numberStyle.format) ?? ""
                }
                func error(_ parameter: FitParameter) -> String {
                    errors[parameter].map(numberStyle.format) ?? ""
                }
                let area = component.area
                let share = area.flatMap { totalArea != 0 ? 100 * $0 / totalArea : nil }
                let locked = FitParameter.allCases
                    .filter { component.locked.contains($0) && component.model.parameters.contains($0) }
                    .map(\.rawValue)
                    .joined(separator: " ")
                writer.appendRow([
                    .text(source.spectrumName),
                    .number(String(index + 1)),
                    .text(component.model.exportTitle),
                    .number(value(.center)), .number(error(.center)),
                    .number(value(.height)), .number(error(.height)),
                    .number(value(.fwhm)), .number(error(.fwhm)),
                    .number(value(.mixing)), .number(error(.mixing)),
                    .number(area.map(numberStyle.format) ?? ""),
                    .number(share.map(numberStyle.format) ?? ""),
                    .text(locked),
                    .text(tieDescription(component, numbers: numbers, numberStyle: numberStyle)),
                    .number(numberStyle.format(source.result.range.lowerBound)),
                    .number(numberStyle.format(source.result.range.upperBound)),
                    .number(source.result.rSquared.map(numberStyle.format) ?? ""),
                    .text(source.xUnit.asciiSymbol),
                    .text(source.yUnit.exportTitle),
                    .text(source.isStale ? "no" : "yes"),
                ])
            }
        }
        return writer.text
    }

    /// The fitted curves of one fit at each data point in its range: x, the data,
    /// the total fit (components plus baseline), the baseline when one was fitted,
    /// each component on its own, and the residual (data minus fit). `xValues` and
    /// `data` are the points the fit used, in the spectrum's order.
    public static func curveTable(_ source: Source, xValues: [Double], data: [Double], format: DelimitedFormat, numberStyle: ExportNumberStyle = .roundTrip) -> String {
        let components = ordered(source.result.components, unit: source.xUnit)
        var writer = DelimitedTextWriter(format: format)
        var header = [source.xUnit.exportTitle, "Data", "Fit"]
        let baseline = source.result.baseline
        if baseline != nil { header.append("Baseline") }
        header += components.indices.map { "Component \($0 + 1) (\(components[$0].model.exportTitle))" }
        header.append("Residual")
        writer.appendRow(header.map(ExportCell.text))
        for (x, y) in zip(xValues, data) {
            let base = baseline?.value(at: x) ?? 0
            let total = source.result.totalValue(at: x)
            var row: [ExportCell] = [.number(numberStyle.format(x)), .number(numberStyle.format(y)), .number(numberStyle.format(total))]
            if baseline != nil { row.append(.number(numberStyle.format(base))) }
            row += components.map { .number(($0.value(at: x)).map(numberStyle.format) ?? "") }
            row.append(.number(numberStyle.format(y - total)))
            writer.appendRow(row)
        }
        return writer.text
    }

    /// "center = component 1 - 35; fwhm = component 1" style text: each tied parameter, the number of
    /// the component it follows, and the scale and offset when they are not 1 and 0.
    static func tieDescription(_ component: FitComponent, numbers: [UUID: Int], numberStyle: ExportNumberStyle) -> String {
        FitParameter.allCases.compactMap { parameter -> String? in
            guard let tie = component.ties[parameter], component.model.parameters.contains(parameter) else { return nil }
            var text = "\(parameter.rawValue) = "
            if tie.scale != 1 { text += numberStyle.format(tie.scale) + " x " }
            text += numbers[tie.sourceID].map { "component \($0)" } ?? "missing component"
            if tie.offset != 0 { text += (tie.offset < 0 ? " - " : " + ") + numberStyle.format(abs(tie.offset)) }
            return text
        }
        .joined(separator: "; ")
    }

    /// Components in the order the plot reads them.
    public static func ordered(_ components: [FitComponent], unit: XUnit) -> [FitComponent] {
        let descending = unit.isConventionallyReversed
        return components.sorted { a, b in
            let ca = a.values[.center] ?? 0, cb = b.values[.center] ?? 0
            return descending ? ca > cb : ca < cb
        }
    }
}

extension PeakModel {
    /// Name in exported tables and the app.
    public var exportTitle: String {
        switch self {
        case .gaussian: "Gaussian"
        case .lorentzian: "Lorentzian"
        case .pseudoVoigt: "Pseudo-Voigt"
        }
    }
}
