import Testing
@testable import SpectrumCore

@Suite("Spectrum")
struct SpectrumTests {
    @Test("Keeps the points in their original order and reports sorted ranges")
    func rangesIgnoreStorageOrder() throws {
        let spectrum = try Spectrum(
            name: "Descending FTIR",
            xValues: [4000, 2000, 400],
            yValues: [0.1, 0.8, 0.3]
        )

        #expect(spectrum.xValues == [4000, 2000, 400])
        #expect(spectrum.pointCount == 3)
        #expect(spectrum.xRange == 400...4000)
        #expect(spectrum.yRange == 0.1...0.8)
        #expect(spectrum.xUnit.isConventionallyReversed)
    }

    @Test("Rejects arrays of different lengths")
    func rejectsMismatchedLengths() {
        #expect(throws: SpectrumError.mismatchedLengths(x: 2, y: 1)) {
            try Spectrum(name: "Bad", xValues: [1, 2], yValues: [1])
        }
    }

    @Test("Rejects an empty spectrum")
    func rejectsEmpty() {
        #expect(throws: SpectrumError.empty) {
            try Spectrum(name: "Empty", xValues: [], yValues: [])
        }
    }

    @Test("Rejects NaN and infinite values", arguments: [Double.nan, .infinity, -.infinity])
    func rejectsNonFinite(value: Double) {
        #expect(throws: SpectrumError.nonFiniteValues(axis: .y)) {
            try Spectrum(name: "Bad", xValues: [1, 2], yValues: [1, value])
        }
        #expect(throws: SpectrumError.nonFiniteValues(axis: .x)) {
            try Spectrum(name: "Bad", xValues: [value, 2], yValues: [1, 2])
        }
    }
}
