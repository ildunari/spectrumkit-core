import Foundation

/// Number lists the camera readers find in text (LightField wavelength mappings,
/// Solis per-frame calibrations). Every entry must be a number: an empty or
/// non-numeric entry means the file is damaged, and dropping it would shift every
/// later value by one, so the readers refuse the file instead.
enum DelimitedNumbers {
    /// The entries of `text` between `separator`s, trimmed of whitespace, with
    /// empty entries kept except one at the end (a single trailing separator).
    static func entries(_ text: some StringProtocol, separator: Character) -> [String] {
        var entries = text.split(separator: separator, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if entries.last?.isEmpty == true { entries.removeLast() }
        return entries
    }

    /// The numbers in one entry's whitespace-separated words, or nil when the
    /// entry is empty or any word is not a number.
    static func values(_ entry: some StringProtocol) -> [Double]? {
        let words = entry.split(whereSeparator: \.isWhitespace)
        let values = words.compactMap { Double($0) }
        return words.isEmpty || values.count != words.count ? nil : values
    }

    /// An entry as shown in an error message: quoted, and shortened when long.
    static func quoted(_ entry: String) -> String {
        entry.count > 40 ? "“\(entry.prefix(40))…”" : "“\(entry)”"
    }
}
