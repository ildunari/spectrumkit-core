import Foundation

/// Why a band-rule catalog could not be loaded.
public enum BandRuleCatalogError: Error, Sendable, Hashable, CustomStringConvertible {
    /// The bundled catalog file is missing from the package resources.
    case resourceMissing
    /// The JSON could not be decoded; the message says where.
    case malformed(String)
    /// The catalog was written by a newer app than this one.
    case newerFormat(found: Int, supported: Int)
    /// The catalog decoded but breaks one or more rules; each string names the rule and the problem.
    case invalid([String])

    public var description: String {
        switch self {
        case .resourceMissing:
            "The band-rule catalog is missing from the app's resources."
        case .malformed(let detail):
            "The band-rule catalog is not valid JSON for this format: \(detail)"
        case .newerFormat(let found, let supported):
            "The band-rule catalog uses format \(found), but this version of the app reads up to format \(supported)."
        case .invalid(let problems):
            "The band-rule catalog has \(problems.count) problem(s): " + problems.joined(separator: "; ")
        }
    }
}

extension BandRuleCatalog {
    /// Name of the catalog shipped in the package resources.
    static let bundledResourceName = "band-rules"

    /// The catalog that ships with SpectrumCore.
    public static func bundled() throws(BandRuleCatalogError) -> BandRuleCatalog {
        guard let url = CoreResources.bundle.url(forResource: bundledResourceName, withExtension: "json") else {
            throw .resourceMissing
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw .resourceMissing
        }
        return try BandRuleCatalog(jsonData: data)
    }

    /// Decodes and validates a catalog. Validation failures are collected and
    /// reported together, so one pass over a hand-edited file finds every mistake.
    public init(jsonData data: Data) throws(BandRuleCatalogError) {
        // Read the version first so a newer catalog gets the clear "newer format"
        // error instead of whatever decoding error its new fields would cause.
        struct VersionProbe: Decodable { var formatVersion: Int }
        let version: Int
        do {
            version = try JSONDecoder().decode(VersionProbe.self, from: data).formatVersion
        } catch {
            throw .malformed(Self.describe(error))
        }
        guard version <= Self.supportedFormatVersion else {
            throw .newerFormat(found: version, supported: Self.supportedFormatVersion)
        }
        do {
            self = try JSONDecoder().decode(BandRuleCatalog.self, from: data)
        } catch {
            throw .malformed(Self.describe(error))
        }
        let problems = validationProblems()
        guard problems.isEmpty else { throw .invalid(problems) }
    }

    /// Every rule-level mistake in the catalog: duplicate ids, missing primary bands,
    /// uncited rules, citations of unknown sources, conflicts with unknown rules,
    /// priors outside 0–1, and ranges outside the mid-IR.
    public func validationProblems() -> [String] {
        var problems: [String] = []
        var seen: Set<String> = []
        let sourceIDs = Set(sources.map(\.id))
        let ruleIDs = Set(rules.map(\.id))
        if sourceIDs.count != sources.count { problems.append("duplicate source ids") }

        for rule in rules {
            let name = "rule \"\(rule.id)\""
            if rule.id.isEmpty { problems.append("a rule has an empty id") }
            if !seen.insert(rule.id).inserted { problems.append("\(name) appears more than once") }
            if rule.group.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("\(name) has no group name") }
            if rule.primaryBands.isEmpty { problems.append("\(name) has no primary band") }
            if rule.references.isEmpty { problems.append("\(name) cites no source") }
            for reference in rule.references where !sourceIDs.contains(reference.source) {
                problems.append("\(name) cites unknown source \"\(reference.source)\"")
            }
            for other in rule.conflicts where !ruleIDs.contains(other) || other == rule.id {
                problems.append("\(name) lists unknown or self conflict \"\(other)\"")
            }
            if let prior = rule.prior, !(prior > 0 && prior < 1) {
                problems.append("\(name) needs a prior between 0 and 1")
            }
            if !Self.looksLikeSMARTS(rule.smarts) {
                problems.append("\(name) has an empty or unbalanced SMARTS pattern")
            }
            for band in rule.bands {
                if band.range.lowerBound < 200 || band.range.upperBound > 4000 {
                    problems.append("\(name) band \"\(band.label)\" lies outside 200–4000 cm⁻¹")
                }
                if !(band.weight > 0) || !band.weight.isFinite {
                    problems.append("\(name) band \"\(band.label)\" needs a positive weight")
                }
            }
        }
        return problems
    }

    /// A shallow syntax check: non-empty with balanced brackets and parentheses.
    /// Real SMARTS parsing happens in RDKit (M8); this catches typos in the JSON.
    static func looksLikeSMARTS(_ pattern: String) -> Bool {
        guard !pattern.isEmpty else { return false }
        var square = 0
        var round = 0
        for character in pattern {
            switch character {
            case "[": square += 1
            case "]": square -= 1
            case "(" where square == 0: round += 1
            case ")" where square == 0: round -= 1
            default: break
            }
            if square < 0 || square > 1 || round < 0 { return false }
        }
        return square == 0 && round == 0
    }

    private static func describe(_ error: any Error) -> String {
        guard let error = error as? DecodingError else { return String(describing: error) }
        func path(_ context: DecodingError.Context) -> String {
            context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
        }
        switch error {
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            return "\(path(context)): \(context.debugDescription)"
        case .keyNotFound(let key, let context):
            return "\(path(context)): missing \"\(key.stringValue)\""
        @unknown default:
            return String(describing: error)
        }
    }
}
