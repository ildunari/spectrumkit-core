import Foundation

/// Guesses which column is x and which units the columns are in, first from
/// header text and then from the numbers. Every guess carries its source so the
/// mapping sheet can ask the user to check the weak ones.
enum CSVUnitGuesser {
    struct Guess<Unit: Equatable>: Equatable {
        var unit: Unit
        var source: UnitGuessSource
    }

    // MARK: x column

    /// The first numeric column whose header names an x quantity, else the first
    /// numeric column that is not a row counter, else column 0.
    static func xColumnIndex(headers: [String?], isNumeric: [Bool]) -> Int {
        let numeric = isNumeric.indices.filter { isNumeric[$0] }
        if let named = numeric.first(where: { headerNamesX(headers[$0]) }) { return named }
        if let first = numeric.first(where: { !looksLikeIndexColumn(headers[$0]) }) { return first }
        return numeric.first ?? 0
    }

    static func headerNamesX(_ header: String?) -> Bool {
        guard let text = header.map(normalized) else { return false }
        if xUnitFromHeader(text) != nil { return true }
        return ["wavenumber", "wavelength", "ramanshift", "frequency", "energy"].contains { text.contains($0) }
            || text == "x"
    }

    /// Row counters such as "Index", "#" or "Point" are not spectra.
    static func looksLikeIndexColumn(_ header: String?) -> Bool {
        guard let text = header.map(normalized) else { return false }
        return ["index", "#", "no", "no.", "n", "point", "pointno", "row"].contains(text)
    }

    // MARK: x unit

    /// - Parameter defaultUnit: the user's "when a file does not say" unit. It stands
    ///   in for the guess from the values, never for a unit the header names.
    static func xUnit(header: String?, values: [Double], defaultUnit: XUnit? = nil) -> Guess<XUnit> {
        if let unit = header.map(normalized).flatMap(xUnitFromHeader) {
            return Guess(unit: unit, source: .header)
        }
        // No unit stands for an electron energy; leave the choice to the user
        // (`CSVImporter.spectra(from:)` refuses the unconfirmed guess).
        if let header, namesElectronEnergy(header) { return Guess(unit: .pixel, source: .fallback) }
        if let defaultUnit { return Guess(unit: defaultUnit, source: .userDefault) }
        guard let low = values.min(), let high = values.max() else {
            return Guess(unit: .wavenumber, source: .fallback)
        }
        // Mid-IR in micrometres is about 2.5 to 25.
        if low > 0, high <= 30 { return Guess(unit: .wavelengthMicrometers, source: .valueRange) }
        // UV-Vis-NIR wavelengths stop around 2500 nm; mid-IR wavenumbers reach 4000 and more.
        if high > 2600 { return Guess(unit: .wavenumber, source: .valueRange) }
        // In the overlap, FTIR software writes high to low and UV-Vis writes low to high.
        if let first = values.first, let last = values.last, first < last, low >= 100 {
            return Guess(unit: .wavelengthNanometers, source: .valueRange)
        }
        return Guess(unit: .wavenumber, source: .valueRange)
    }

    static func xUnitFromHeader(_ text: String) -> XUnit? {
        // Before the cm⁻¹ marks: "Raman shift (cm-1)" is a shift, not a wavenumber.
        if text.contains("ramanshift") { return .ramanShift }
        if text == "pixel" || text == "pixels" || text.hasPrefix("pixel(") || text == "px" { return .pixel }
        // Before nm: "Energy (keV)" and "Frequency (THz)" carry no nm, but check the
        // energy and frequency units ahead of the wavelength ones anyway.
        if let unit = energyOrFrequencyUnit(text) { return unit }
        let wavenumberMarks = ["cm-1", "cm^-1", "cm⁻¹", "cm−1", "cm-¹", "cm¹", "1/cm", "/cm", "wavenumber"]
        if wavenumberMarks.contains(where: text.contains) { return .wavenumber }
        let micrometerMarks = ["µm", "μm", "(um)", "[um]", "micron", "micrometer", "micrometre"]
        if micrometerMarks.contains(where: text.contains) { return .wavelengthMicrometers }
        let nanometerMarks = ["(nm)", "[nm]", "/nm", "nanomet"]
        if nanometerMarks.contains(where: text.contains) || text == "nm" || text.hasSuffix("nm") {
            return .wavelengthNanometers
        }
        return nil
    }

    /// Binding and kinetic energies (XPS, Auger) are electron energies, not photon
    /// energies, so they are not read as an eV axis that converts to wavelength.
    static func namesElectronEnergy(_ header: String) -> Bool {
        let text = normalized(header)
        return electronEnergyWords.contains(where: text.contains)
    }

    /// Words that make an eV header an electron energy (XPS, Auger, EELS) rather than a photon energy.
    private static let electronEnergyWords = ["binding", "kinetic", "energyloss", "lossenergy", "electronenergy"]

    /// eV, keV or THz named in brackets, after a slash, as the whole header, as a
    /// bare suffix after "energy" or "frequency" ("Energy keV", "Frequency THz"), or
    /// as a spelled-out word ("electronvolt", "kiloelectronvolt", "terahertz").
    private static func energyOrFrequencyUnit(_ text: String) -> XUnit? {
        if electronEnergyWords.contains(where: text.contains) { return nil }
        func marked(_ symbol: String) -> Bool {
            let quantity = symbol == "thz" ? "frequency" : "energy"
            return text == symbol || text.contains("(\(symbol))") || text.contains("[\(symbol)]")
                || text.hasSuffix("/\(symbol)") || text.hasSuffix("_\(symbol)")
                || text == quantity + symbol || (text.contains(quantity) && text.hasSuffix(quantity + symbol))
        }
        if marked("kev") || text.contains("kiloelectronvolt") { return .kiloElectronVolts }
        if marked("ev") || text.contains("electronvolt") { return .electronVolts }
        if marked("thz") || text.contains("terahertz") { return .terahertz }
        return nil
    }

    // MARK: y unit

    /// - Parameter defaultUnit: the user's "when a file does not say" unit; used only
    ///   when the header names none.
    static func yUnit(header: String?, values: [Double], defaultUnit: YUnit? = nil) -> Guess<YUnit> {
        if let unit = header.flatMap(yUnitFromHeader) {
            return Guess(unit: unit, source: .header)
        }
        if let defaultUnit { return Guess(unit: defaultUnit, source: .userDefault) }
        guard let low = values.min(), let high = values.max() else {
            return Guess(unit: .absorbance, source: .fallback)
        }
        // Transmittance in percent sits between 0 and 100, with some noise past both ends.
        if high > 10, high <= 150, low >= -10 { return Guess(unit: .transmittancePercent, source: .valueRange) }
        // Absorbance rarely leaves -1...6. Fractional transmittance (0 to 1) also lands
        // here, which is why this guess is marked as coming from the values only.
        if high <= 6, low >= -1 { return Guess(unit: .absorbance, source: .valueRange) }
        return Guess(unit: .arbitrary, source: .valueRange)
    }

    /// Explicit quantity words win over unit text. "Absorbance (a.u.)" is absorbance
    /// and "Transmittance (%)" is %T, but "Reflectance (%)" or "Intensity (%)" is a
    /// percentage of something other than transmittance, and must not become %T. A
    /// header-confident %T needs a transmittance label ("Transmittance",
    /// "Transmission", "%T", "T%", "T (%)"). Any other percent quantity, and generic
    /// unit text such as "a.u." or "arb. units", stays arbitrary.
    ///
    /// An explicit trailing bracketed unit such as `film_transmission [Absorbance]` or
    /// `absorber_led [Arbitrary]` is parsed before whole-header keyword guessing so
    /// words inside a spectrum name never override the exported unit. Single-letter
    /// brackets such as `Current [A]` (amperes) or `Field [T]` (tesla) are ignored.
    static func yUnitFromHeader(_ header: String) -> YUnit? {
        if let bracket = trailingBracketedUnit(header),
           let unit = yUnitFromBracket(bracket) {
            return unit
        }
        return yUnitFromText(header, allowSingleLetter: true)
    }

    /// Extracts an explicit trailing `[Unit]` suffix (such as `[Absorbance]`, `[%T]`,
    /// `[Intensity (a.u.)]`, `[Arbitrary]`), ignoring bare `[%]` so headers like
    /// `Transmittance [%]` and `T [%]` still pair their quantity word with `%`.
    private static func trailingBracketedUnit(_ header: String) -> String? {
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix("]"),
              let open = trimmed.range(of: "[", options: .backwards),
              open.lowerBound > trimmed.startIndex
        else { return nil }
        let inside = trimmed[open.upperBound..<trimmed.index(before: trimmed.endIndex)]
            .trimmingCharacters(in: .whitespaces)
        guard !inside.isEmpty, inside != "%" else { return nil }
        return inside
    }

    private static func yUnitFromBracket(_ bracket: String) -> YUnit? {
        let normalizedBracket = normalized(bracket)
        if let exported = YUnit.allCases.first(where: { normalized($0.exportTitle) == normalizedBracket }) {
            return exported
        }
        // Reject single-letter physical units in brackets (e.g. Current [A], Field [T]).
        return yUnitFromText(bracket, allowSingleLetter: false)
    }

    private static func yUnitFromText(_ header: String, allowSingleLetter: Bool) -> YUnit? {
        let text = normalized(header)
        if text.contains("transmittance") || text.contains("transmission") { return .transmittancePercent }
        let words = header.lowercased().split { !$0.isLetter }
        // Match absorbance stems ("Absorb", "Absorbance", "Absorbanz", "Absorbancia",
        // "Absorbans", "Absorbancy") and standalone German "Absorption", without
        // misclassifying "absorber_led", "Absorption (%)", "Absorption coefficient",
        // "Optical absorption (a.u.)", "Reabsorption ...", or "Photoabsorption ...".
        let hasAbsorbanceWord = words.contains { $0 == "absorb" || $0.hasPrefix("absorban") }
            || text.contains("absorban")
            || text == "absorption"
        let hasAbsShortForm = text == "abs"
            || text.hasPrefix("abs(") || text.hasPrefix("abs[")
            || (allowSingleLetter && (text == "a" || text.hasPrefix("a(") || text.hasPrefix("a[")))
        if hasAbsorbanceWord || hasAbsShortForm {
            return .absorbance
        }
        // SpectrumKit's own %R and Kubelka–Munk titles. A reflectance header without
        // a percent sign stays arbitrary: it may be a fraction or raw counts.
        if text.contains("kubelka") { return .kubelkaMunk }
        if (text.contains("reflectance") && text.contains("%")) || text == "%r" { return .reflectancePercent }
        let arbitraryMarks = ["reflectance", "intensity", "counts", "a.u", "signal"]
        // "arb" only as a word of its own, not inside "Carbonyl".
        if arbitraryMarks.contains(where: text.contains) || words.contains(where: { $0 == "arb" || $0 == "arbitrary" }) {
            return .arbitrary
        }
        if namesPercentT(text, original: header.lowercased(), allowSingleLetter: allowSingleLetter) {
            return .transmittancePercent
        }
        if text.contains("%") { return .arbitrary }
        return nil
    }

    /// "%T" or "T%" as a token (not the "t%" inside "weight%"), or a header that is
    /// just "T" or "T" with a bracketed percent, such as "T (%)" or "T[%]". "T (°C)"
    /// and "T [K]" are temperatures. The token is looked for in the normalized text
    /// and in the original, where spaces still separate words: "Sample T%" normalizes
    /// to "samplet%", which on its own would hide the token.
    private static func namesPercentT(_ text: String, original: String, allowSingleLetter: Bool = true) -> Bool {
        if allowSingleLetter && text == "t" { return true }
        if text.hasPrefix("t(") || text.hasPrefix("t[") { return text.contains("%") }
        return hasPercentTToken(text) || hasPercentTToken(original)
    }

    private static func hasPercentTToken(_ text: String) -> Bool {
        let characters = Array(text)
        for index in characters.indices.dropLast() {
            let pair = (characters[index], characters[index + 1])
            if pair == ("%", "t") {
                let after = index + 2
                if after == characters.count || !characters[after].isLetter { return true }
            } else if pair == ("t", "%") {
                if index == 0 || !characters[index - 1].isLetter { return true }
            }
        }
        return false
    }

    /// Lowercased with spaces removed, so "Wavenumber (cm-1)" becomes "wavenumber(cm-1)".
    static func normalized(_ header: String) -> String {
        header.lowercased().filter { !$0.isWhitespace }
    }
}
