import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit colorize`: the values and colors the app's Colorize gives spectra.
struct ColorizeCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "colorize",
        abstract: "Color spectra along a gradient by a property: the y value at an x, the area over an x range, or their order.",
        discussion: """
        Prints each spectrum's value, its place between the lowest and highest value (0 to 1) and \
        its color, as the app's Colorize applies them. Give exactly one of --at, --range or --order. \
        --apply <project> then writes those colors into the project's spectra, as the app's Apply does \
        (spectra with no value keep their color); the inputs must be that project's spectra.
        """
    )

    enum Gradient: String, ExpressibleByArgument, CaseIterable {
        case viridis, plasma
        case coolWarm = "cool-warm"

        var value: ColorGradient {
            switch self {
            case .viridis: .viridis
            case .plasma: .plasma
            case .coolWarm: .coolWarm
            }
        }
    }

    @OptionGroup var input: InputOptions

    @Option(name: .customLong("at"), help: "Color by the y value at this x (a band's height).")
    var position: Double?

    @Option(help: "Color by the area over this x range, as low:high.")
    var range: RangeArgument?

    @Option(help: "Baseline for --range: zero (y = 0) or linear (straight line between the range ends).")
    var baseline: IntegrateCommand.Baseline = .linear

    @Flag(help: "Color by input order, first to last.")
    var order = false

    @Option(help: "viridis, plasma or cool-warm.")
    var gradient: Gradient = .viridis

    @Option(help: "Write the colors into this .spectrumkit project, as the app's Colorize Apply does. The inputs must be spectra of that project.")
    var apply: String?

    @OptionGroup var output: OutputOptions

    struct Row: Encodable {
        var spectrum: String
        var entryID: UUID?
        /// nil when the spectrum has no value there; the app leaves its color alone.
        var value: Double?
        var position: Double?
        var color: String?
        /// With --apply: whether the color was written to the project. nil without it.
        var applied: Bool?
    }

    func validate() throws {
        let chosen = [position != nil, range != nil, order].filter { $0 }.count
        guard chosen == 1 else { throw ValidationError("Give exactly one of --at <x>, --range low:high or --order.") }
    }

    var property: ColorizeProperty {
        if let position { return .value(at: position) }
        if let range { return .area(over: range.range, baseline: baseline.value) }
        return .order
    }

    func execute(in context: CLIContext) throws {
        let set = try input.load(in: context)
        // Measured in the first spectrum's units, as `figure` draws overlays on its axis.
        let first = set.items.first?.spectrum
        let result = Colorization(
            set.items.map(\.spectrum), property: property, gradient: gradient.value,
            xUnit: first?.xUnit, yUnit: first?.yUnit
        )
        let written = try apply.map { try applyColors(result, to: set.items, projectPath: $0, in: context) }
        let rows = zip(set.items, result.items).map { item, colored in
            Row(
                spectrum: item.name, entryID: item.entryID, value: colored.value, position: colored.position,
                color: colored.color?.hexString,
                applied: written.map { colored.color != nil && item.entryID.map($0.contains) == true }
            )
        }
        for (row, colored) in zip(rows, result.items) where row.value == nil {
            let reason = colored.issue.map { " (\($0.description))" } ?? ""
            context.warn("\(row.spectrum) has no value there and is not colored\(reason).")
        }
        let table = TextTable(
            header: ["Spectrum", "Value", "Position", "Color"],
            numericColumns: [1, 2], rows: rows.map { [$0.spectrum, Format.optional($0.value), Format.optional($0.position), $0.color ?? ""] }
        )
        try output.emit(rows, tables: [table], in: context)
    }

    /// Writes each colored spectrum's color to its entry in the project at `projectPath`
    /// as one save, and returns the entries it colored.
    private func applyColors(_ result: Colorization, to items: [LoadedSpectrum], projectPath: String, in context: CLIContext) throws -> Set<UUID> {
        let url = context.url(for: projectPath)
        var target = try ProjectStore.read(url)
        var colors: [UUID: ColorReference] = [:]
        // One spectrum read twice would get two gradient colors but keep only one.
        var seen = Set<UUID>()
        for item in items {
            if let id = item.entryID, !seen.insert(id).inserted {
                throw CLIError("\(item.spectrum.name) is listed more than once, so --apply cannot tell which color it should keep. Name each spectrum once.")
            }
        }
        for (item, colored) in zip(items, result.items) {
            // Every input must belong to the project, colored or not, so a mixed input never
            // saves part of its colors.
            guard let id = item.entryID, target.entries.contains(where: { $0.id == id }) else {
                throw CLIError("\(item.spectrum.name) is not a spectrum of \(url.lastPathComponent), so --apply cannot color it. Give that project as the input.")
            }
            if let color = colored.color { colors[id] = .custom(color) }
        }
        if target.setColors(colors) { try ProjectStore.write(target, to: url) }
        return Set(colors.keys)
    }
}
