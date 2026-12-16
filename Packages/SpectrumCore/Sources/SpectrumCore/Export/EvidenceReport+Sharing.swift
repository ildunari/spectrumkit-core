import Foundation

// The last step of a shared report: every string in it, whichever section it
// came from (names, hits, flags, notes, provenance), has absolute paths cut to
// their file name. The builder already scrubs the fields it knows about; this
// sweep covers free text no one listed.

extension EvidenceReport {
    /// A path written from a root: `/a/b`, `~/a`, `C:\a\b`, `\\server\share\a`
    /// or `file:///a`, not glued to a word, dot or slash before it, so it may follow
    /// punctuation (`source:/a/b`, `{C:\a}`). The file name is captured. A relative
    /// `mg/mL/min` or `inputs/a.csv` does not match, nor does a web address's `//`.
    /// Folder names may hold single spaces (`/Users/a/My Documents/x.csv`) before a
    /// capitalised word or a digit that does not start a new path; the file name is cut at
    /// its first space, which keeps the rest of the name but none of the folders.
    private static let absolutePath: NSRegularExpression = {
        let separators = #"[\\/]"#
        let segment = #"[^\s"'<>|;,(){}\[\]\\/]+"#
        let newRoot = #"(?![A-Za-z]:[\\/]|\\\\|~/|file:|/)"#
        // A word after a space joins a folder name only when it starts with a capital
        // or a digit (`My Documents`, `Run 2`), at most three times, so prose after a
        // path (`x.csv at rate 2 mg/mL`) is never read as more folders.
        let folder = segment + "(?: (?=[A-Z0-9])" + newRoot + segment + "){0,3}"
        let root = #"(?:[A-Za-z]:[\\/]|\\\\|~/|file:/+|(?<!:)/|(?<=:)/(?!/))"#
        let pattern = #"(?<![\w.~\-/\\])"# + root + "(?:" + folder + separators + ")*(" + segment + ")"
        return try! NSRegularExpression(pattern: pattern)
    }()

    static func scrubbingPaths(in text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return absolutePath.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
    }

    /// This report with every string value swept by ``scrubbingPaths(in:)``.
    func sweptForSharing() throws -> EvidenceReport {
        func sweep(_ value: Any) -> Any {
            switch value {
            case let text as String: Self.scrubbingPaths(in: text)
            case let array as [Any]: array.map(sweep)
            case let object as [String: Any]: object.mapValues(sweep)
            default: value
            }
        }
        let object = try JSONSerialization.jsonObject(with: try jsonData())
        return try Self.decode(try JSONSerialization.data(withJSONObject: sweep(object)))
    }
}
