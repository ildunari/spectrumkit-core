import ArgumentParser
import Foundation
import SpectrumCore

/// A color the command line accepts: `#RRGGBB` (the `#` is optional), or `seriesN`, the
/// Nth color of the plot palette (1 to 7), which follows light and dark mode.
struct StyleColorArgument: ExpressibleByArgument, Hashable, Sendable {
    var reference: ColorReference

    init(_ reference: ColorReference) {
        self.reference = reference
    }

    init?(argument: String) {
        let text = argument.trimmingCharacters(in: .whitespaces)
        let lowered = text.lowercased()
        if lowered.hasPrefix("series") {
            guard let number = Int(lowered.dropFirst("series".count)), (1...ColorReference.seriesPaletteCount).contains(number) else {
                return nil
            }
            self.init(.asset("Series\(number)"))
            return
        }
        let hex = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else { return nil }
        let hasAlpha = hex.count == 8
        func byte(_ shift: UInt64) -> Double { Double((value >> shift) & 0xFF) / 255 }
        self.init(.custom(RGBAColor(
            red: byte(hasAlpha ? 24 : 16), green: byte(hasAlpha ? 16 : 8), blue: byte(hasAlpha ? 8 : 0),
            alpha: hasAlpha ? byte(0) : 1
        )))
    }
}

/// `--dash`: a line pattern, or `automatic` for the series pattern.
enum StyleDashArgument: String, ExpressibleByArgument, CaseIterable {
    case solid, dashed, dotted, automatic

    var dash: LineDash? { LineDash(rawValue: rawValue) }
}

/// `--marker`: a marker shape, `none` to turn markers off, or `automatic` to unset it.
enum StyleMarkerArgument: String, ExpressibleByArgument, CaseIterable {
    case automatic, none, circle, square, triangle, diamond, cross

    /// nil unsets the marker; ``TraceMarker/none`` records markers as off.
    var marker: TraceMarker? {
        self == .automatic ? nil : TraceMarker(rawValue: rawValue)
    }
}

struct ProjectStyleCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "style",
        abstract: "Set how spectra are drawn: color, line pattern, width, marker and legend text, as the app's Appearance does.",
        discussion: """
        Changes the spectra named by --entry (repeatable; every spectrum when none is \
        given) in one write, like one Undo step in the app. --color takes #RRGGBB or \
        series1 to series7 (the palette, which follows dark mode); --dash takes solid, \
        dashed, dotted, or automatic for the series pattern; --width is in points, \
        0.25 to 8; --marker takes none, circle, square, triangle, diamond or cross \
        (automatic unsets it) and --marker-size is 1 to 24 points. --legend-text sets \
        the name the legend and figures show; text equal to the spectrum's name, or \
        --clear-legend-text, makes the legend follow the name again. Example: \
        spectrumkit project style Lab.spectrumkit --entry "PLGA film" --color "#D55E00" --width 2 --marker circle
        """
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "A spectrum, by name or id (repeatable). Default: every spectrum.")
    var entry: [String] = []

    @Option(help: "#RRGGBB, or series1 to series7 for the plot palette.")
    var color: StyleColorArgument?

    @Option(help: "solid, dashed, dotted or automatic.")
    var dash: StyleDashArgument?

    @Option(help: "Line width in points, 0.25 to 8.")
    var width: Double?

    @Option(help: "none, circle, square, triangle, diamond, cross, or automatic to unset.")
    var marker: StyleMarkerArgument?

    @Option(name: .customLong("marker-size"), help: "Marker size in points, 1 to 24 (the default, 5, when omitted).")
    var markerSize: Double?

    @Option(name: .customLong("legend-text"), help: "The name the legend shows for the spectrum.")
    var legendText: String?

    @Flag(name: .customLong("clear-legend-text"), help: "Make the legend show the spectrum's name again.")
    var clearLegendText = false

    @OptionGroup var output: OutputOptions

    /// What the command prints for each spectrum it was given.
    struct Row: Encodable {
        var entryID: UUID
        var name: String
        var color: String
        var dash: String
        var width: Double
        var marker: String
        var markerSize: Double?
        var legendText: String?
    }

    func validate() throws {
        guard color != nil || dash != nil || width != nil || marker != nil || markerSize != nil
            || legendText != nil || clearLegendText else {
            throw ValidationError("Give at least one of --color, --dash, --width, --marker, --marker-size, --legend-text or --clear-legend-text.")
        }
        if legendText != nil && clearLegendText {
            throw ValidationError("Give --legend-text or --clear-legend-text, not both.")
        }
        if let width, !width.isFinite || !TraceStyle.widthRange.contains(width) {
            throw ValidationError("--width must be from \(TraceStyle.widthRange.lowerBound) to \(TraceStyle.widthRange.upperBound) points.")
        }
        if let markerSize, !markerSize.isFinite || !TraceStyle.markerSizeRange.contains(markerSize) {
            throw ValidationError("--marker-size must be from \(Int(TraceStyle.markerSizeRange.lowerBound)) to \(Int(TraceStyle.markerSizeRange.upperBound)) points.")
        }
    }

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let targets = try ProjectStore.select(entry, in: loaded, projectName: url.lastPathComponent)
        guard !targets.isEmpty else { throw CLIError("\(url.lastPathComponent) has no spectra to style.") }
        let ids = Set(targets.map(\.id))
        if let color { loaded.setColor(color.reference, on: ids) }
        if let dash { loaded.setLineDash(dash.dash, on: ids) }
        if let width {
            // The default width is stored as unset, so a later change of the default reaches it.
            loaded.setLineWidth(width == PlotFigureBuilder.traceLineWidth ? nil : width, on: ids)
        }
        try applyMarker(to: &loaded, ids: ids, context: context)
        if clearLegendText {
            loaded.setLegendText(nil, on: ids)
        } else if let legendText {
            loaded.setLegendText(legendText, on: ids)
        }
        try ProjectStore.write(loaded, to: url)
        let rows = loaded.entries.filter { ids.contains($0.id) }.map(Self.row)
        let table = TextTable(
            title: url.lastPathComponent,
            header: ["Spectrum", "Color", "Line", "Width", "Marker", "Size", "Legend"],
            numericColumns: [3, 5],
            rows: rows.map { [$0.name, $0.color, $0.dash, Format.number($0.width), $0.marker, $0.markerSize.map { Format.number($0) } ?? "", $0.legendText ?? ""] }
        )
        try output.emit(rows, tables: [table], in: context)
    }

    /// The marker and its size. A shape without a size keeps each spectrum's own
    /// size; a size alone changes only spectra that already show a marker.
    private func applyMarker(to project: inout Project, ids: Set<UUID>, context: CLIContext) throws {
        if let marker {
            let shape = marker.marker
            for target in project.entries where ids.contains(target.id) {
                let size = shape?.isVisible == true ? (markerSize ?? target.markerSize) : nil
                project.setMarker(shape, size: size, on: [target.id])
            }
        } else if let markerSize {
            for target in project.entries where ids.contains(target.id) {
                guard target.marker?.isVisible == true else {
                    context.warn("\(target.name) has no marker, so --marker-size did nothing; give --marker too.")
                    continue
                }
                project.setMarker(target.marker, size: markerSize, on: [target.id])
            }
        }
    }

    static func row(_ entry: SpectrumEntry) -> Row {
        let color: String
        switch entry.color {
        case let .asset(name): color = name.hasPrefix("Series") ? name.lowercased() : name
        case let .custom(rgba): color = rgba.hexString
        }
        return Row(
            entryID: entry.id, name: entry.name, color: color, dash: entry.lineDash?.rawValue ?? "automatic",
            width: entry.lineWidth ?? PlotFigureBuilder.traceLineWidth,
            marker: entry.marker.map(\.rawValue) ?? "automatic", markerSize: entry.marker?.isVisible == true ? entry.markerSize ?? TraceStyle.defaultMarkerSize : nil,
            legendText: entry.legendText
        )
    }
}
