import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit project offsets`: the display offsets the app's Arrange tool and
/// View menu set (`SpectrumEntry.displayOffset`). An offset only moves where a
/// spectrum is drawn, x by `dx`, y as `y × yScale + dy`; its data are unchanged
/// until --make-permanent turns it into a Scale/Shift step.
struct ProjectOffsetsCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "offsets",
        abstract: "Show or set display offsets, as the app's Arrange tool and View menu do.",
        discussion: """
        With no change, lists every spectrum's offset. --dx, --dy and --y-scale set \
        those parts on the --entry spectra and keep the parts not given. --reset \
        removes the offsets (View > Reset Offsets); --spread steps the spectra one \
        above the next by 60 % of the tallest (View > Spread Spectra Evenly); \
        --make-permanent appends a Scale/Shift step with each offset and removes it \
        (View > Make Offsets Permanent). Offsets are in the units the spectrum is \
        drawn in; from here that is its processed data's own units. Negative values \
        may follow the option directly (--dx -5). Without --entry, \
        --reset, --spread and --make-permanent act on every visible spectrum.
        """
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The spectrum, by name or id (repeatable).")
    var entry: [String] = []

    @Option(parsing: .unconditional, help: "Shift along x, in the spectrum's x unit.")
    var dx: Double?

    @Option(parsing: .unconditional, help: "Shift along y, in the spectrum's y unit (applied after --y-scale).")
    var dy: Double?

    @Option(name: .customLong("y-scale"), parsing: .unconditional, help: "Factor y is multiplied by before --dy (not 0).")
    var yScale: Double?

    @Flag(help: "Remove the offsets.")
    var reset = false

    @Flag(help: "Step the spectra one above the next, in project order.")
    var spread = false

    @Flag(help: "Turn each offset into a Scale/Shift processing step and remove it.")
    var makePermanent = false

    @OptionGroup var output: OutputOptions

    struct Row: Encodable {
        var id: UUID
        var name: String
        var dx: Double
        var dy: Double
        var yScale: Double
        var hasOffset: Bool
    }

    func execute(in context: CLIContext) throws {
        let sets = dx != nil || dy != nil || yScale != nil
        let modes = [sets, reset, spread, makePermanent].filter { $0 }.count
        guard modes <= 1 else {
            throw CLIError("Give one of --dx/--dy/--y-scale, --reset, --spread or --make-permanent.")
        }
        for (name, value) in [("--dx", dx), ("--dy", dy), ("--y-scale", yScale)] {
            if let value, !value.isFinite { throw CLIError("\(name) must be a finite number.") }
        }
        if let yScale, yScale == 0 { throw CLIError("--y-scale cannot be 0; it would flatten the spectrum.") }
        if sets, entry.isEmpty { throw CLIError("Give the spectra to offset with --entry.") }

        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let projectName = url.lastPathComponent
        // In project order whatever order --entry gives them, as the app's plot order.
        let selected = entry.isEmpty ? nil : Set(try ProjectStore.select(entry, in: loaded, projectName: projectName).map(\.id))
        let targets = loaded.entries.filter { selected?.contains($0.id) ?? $0.isVisible }
        let ids = Set(targets.map(\.id))

        var changed = false
        if sets {
            for target in targets {
                var offset = target.displayOffset ?? .identity
                if let dx { offset.dx = dx }
                if let dy { offset.dy = dy }
                if let yScale { offset.yScale = yScale }
                changed = loaded.setDisplayOffset(offset, on: [target.id]) || changed
            }
        } else if reset {
            changed = loaded.resetDisplayOffsets(on: ids)
        } else if spread {
            changed = try Self.spread(targets, in: &loaded, context: context)
        } else if makePermanent {
            changed = !loaded.makeDisplayOffsetsPermanent(on: ids).isEmpty
            if !changed { context.warn("No spectra have an offset to make permanent.") }
        }
        if changed { try ProjectStore.write(loaded, to: url) }

        let rows = loaded.entries.map { entry -> Row in
            let offset = entry.displayOffset ?? .identity
            return Row(id: entry.id, name: entry.name, dx: offset.dx, dy: offset.dy, yScale: offset.yScale, hasOffset: entry.displayOffset != nil)
        }
        let table = TextTable(
            title: "\(projectName): display offsets",
            header: ["Spectrum", "Id", "dx", "dy", "y scale"],
            numericColumns: [2, 3, 4],
            rows: rows.map { row in
                [row.name, String(row.id.uuidString.prefix(8)),
                 row.hasOffset ? Self.format(row.dx) : "", row.hasOffset ? Self.format(row.dy) : "",
                 row.hasOffset ? Self.format(row.yScale) : ""]
            }
        )
        try output.emit(rows, tables: [table], in: context)
    }

    /// Spread Spectra Evenly on `targets` in project order: each processed spectrum's
    /// y span, as drawn with its current y scale, stepped by 60 % of the tallest.
    static func spread(_ targets: [SpectrumEntry], in project: inout Project, context: CLIContext) throws -> Bool {
        guard targets.count > 1 else {
            context.warn("Spreading needs two or more spectra.")
            return false
        }
        let replay = try ProjectReplay(project, entries: targets.map(\.id))
        replay.warn(in: context)
        let spans = targets.map { target -> Double in
            let spectrum = replay.spectra[target.id] ?? target.spectrum
            let range = spectrum.yRange
            return range.upperBound - range.lowerBound
        }
        let spread = DisplayOffsetDrag.spread(spans: spans, current: targets.map(\.displayOffset))
        var changed = false
        for (target, offset) in zip(targets, spread) {
            changed = project.setDisplayOffset(offset, on: [target.id]) || changed
        }
        return changed
    }

    static func format(_ value: Double) -> String {
        let normalized = value == 0 ? 0 : value
        return normalized.formatted(
            .number.locale(Locale(identifier: "en_US_POSIX")).precision(.significantDigits(1...6)).grouping(.never)
        )
    }
}
