import Foundation

/// Why a sample sheet was refused. Every case names the line (from 1) or column
/// that needs fixing, so the sheet can be corrected rather than guessed around.
public enum SampleSheetError: Error, Equatable, Sendable, LocalizedError {
    case unreadableText
    case malformedQuotes(detail: String)
    case empty
    /// A required column is not in the header. `accepted` lists the header names read as it.
    case missingColumn(name: String, accepted: [String])
    case duplicateColumn(name: String)
    case missingValue(line: Int, column: String)
    case duplicateSpectrum(name: String, lines: [Int])
    case duplicateTechnicalReplicate(specimen: String, replicate: String, lines: [Int])
    case invalidUnitLevel(line: Int, value: String)
    /// The sheet declares more than one independent-unit level.
    case mixedUnitLevels(lines: [Int])
    /// Neither the sheet nor the caller declares the independent unit.
    case unitLevelNotDeclared
    case invalidExcluded(line: Int, value: String)
    case exclusionWithoutReason(line: Int)
    /// One specimen is listed under two batches, conditions or pair IDs.
    case inconsistentSpecimen(specimen: String, column: String, lines: [Int])
    /// With batch as the unit, one batch is listed under two conditions or pair IDs:
    /// a condition assigned per batch cannot vary inside it.
    case inconsistentBatch(batch: String, column: String, lines: [Int])
    /// Two units of one condition share a pair ID; a pair has one unit per condition.
    case duplicatePair(pairID: String, condition: String, lines: [Int])

    public var errorDescription: String? { message }

    public var message: String {
        switch self {
        case .unreadableText:
            return "The sample sheet is not readable text."
        case let .malformedQuotes(detail):
            return "The sample sheet has unbalanced quotes (\(detail))."
        case .empty:
            return "The sample sheet has no header row and no samples."
        case let .missingColumn(name, accepted):
            return "The sample sheet has no \(name) column. Name one of the header cells \(accepted.map { "\"\($0)\"" }.joined(separator: ", "))."
        case let .duplicateColumn(name):
            return "The sample sheet has two \(name) columns."
        case let .missingValue(line, column):
            return "Line \(line) of the sample sheet has no \(column)."
        case let .duplicateSpectrum(name, lines):
            return "The spectrum \"\(name)\" is listed twice in the sample sheet (lines \(Self.list(lines)))."
        case let .duplicateTechnicalReplicate(specimen, replicate, lines):
            return "Specimen \(specimen) lists technical replicate \"\(replicate)\" twice (lines \(Self.list(lines)))."
        case let .invalidUnitLevel(line, value):
            return "Line \(line): the independent unit must be specimen or batch, not \"\(value)\"."
        case let .mixedUnitLevels(lines):
            return "The sample sheet declares different independent units (lines \(Self.list(lines))). One analysis has one independent unit."
        case .unitLevelNotDeclared:
            return "Declare the independent unit (specimen or batch) in a unit column or with the caller's option; it decides the sample size and is not guessed."
        case let .invalidExcluded(line, value):
            return "Line \(line): excluded must be yes/no, true/false or 1/0, not \"\(value)\"."
        case let .exclusionWithoutReason(line):
            return "Line \(line) is excluded without a reason. Give one in the reason column."
        case let .inconsistentSpecimen(specimen, column, lines):
            return "Specimen \(specimen) has different \(column) values (lines \(Self.list(lines))). A specimen belongs to one batch, one condition and one pair."
        case let .inconsistentBatch(batch, column, lines):
            return "Batch \(batch) has different \(column) values (lines \(Self.list(lines))). With batch as the independent unit, a batch has one condition and one pair."
        case let .duplicatePair(pairID, condition, lines):
            return "Pair \(pairID) has two units in condition \(condition) (lines \(Self.list(lines))). A pair has one unit per condition."
        }
    }

    private static func list(_ lines: [Int]) -> String {
        lines.map(String.init).joined(separator: ", ")
    }
}
