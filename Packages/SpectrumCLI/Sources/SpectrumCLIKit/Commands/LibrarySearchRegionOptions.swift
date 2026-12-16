import ArgumentParser
import Foundation
import SpectrumCore

/// The comparison region and grid shared by `library search` and `library compare`.
struct LibrarySearchRegionOptions: ParsableArguments {
    @Option(help: "Compare only inside this wavenumber range, low:high. Default: 650:4000 for infrared, the whole shared range for Raman shift.")
    var range: RangeArgument?

    @Flag(name: .customLong("full-range"), help: "Compare over the whole shared range instead of 650 to 4000 cm-1.")
    var fullRange = false

    @Option(help: "Wavenumber range to leave out, low:high (repeatable), besides CO2.")
    var exclude: [RangeArgument] = []

    @Flag(name: .customLong("include-co2"), help: "Keep the atmospheric CO2 region (2280 to 2400 cm-1) in the comparison. Raman-shift samples always keep it.")
    var includeCO2 = false

    @Option(help: "Points on the shared wavenumber grid (64 to 100000).")
    var points: Int = 1_024

    @Option(name: .customLong("min-overlap"), help: "Smallest shared range, in cm-1.")
    var minOverlap: Double = 200

    /// Refuses a grid or overlap no search can use; run before reading inputs.
    func check() throws {
        // The score needs 16 values after excluded regions are removed; on a
        // coarser grid the CO₂ gap alone can leave fewer, and every search
        // would come back empty.
        let fewestPoints = 64
        guard (fewestPoints...100_000).contains(points) else {
            throw CLIError("--points must be between \(fewestPoints) and 100000.")
        }
        guard minOverlap.isFinite, minOverlap > 0 else { throw CLIError("--min-overlap must be a positive number of cm-1.") }
    }

    /// The search options these flags describe, checked. The 650–4000 cm⁻¹ window
    /// and the CO₂ gap are infrared defaults, so samples on a Raman-shift axis
    /// (`ramanShift`) compare over the whole shared range and keep 2280–2400.
    func searchOptions(
        method: ReferenceMatchMethod, minimumScore: Double = 0, limit: Int? = nil, ramanShift: Bool = false
    ) throws -> ReferenceSearchOptions {
        try check()
        if fullRange, range != nil { throw CLIError("Give --range or --full-range, not both.") }
        let defaultRange: ClosedRange<Double>? = ramanShift ? nil : ReferenceSearchOptions.defaultRange
        let carbonDioxide = includeCO2 || ramanShift ? [] : [ReferenceSearchOptions.carbonDioxideRange]
        return ReferenceSearchOptions(
            method: method, points: points, minimumOverlap: minOverlap,
            range: fullRange ? nil : (range?.range ?? defaultRange),
            excludedRanges: carbonDioxide + exclude.map(\.range),
            minimumScore: minimumScore, limit: limit
        )
    }
}
