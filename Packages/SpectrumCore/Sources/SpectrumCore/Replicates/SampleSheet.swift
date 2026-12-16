import Foundation

/// The level whose members were independently prepared or assigned to a condition,
/// and so the level whose count is the sample size of a comparison.
///
/// When a formulation is assigned to a preparation batch, several specimens cut
/// from that batch and several scans of each specimen share the batch's
/// preparation, so together they are one independent observation, not many.
public enum IndependentUnitLevel: String, Sendable, Hashable, Codable, CaseIterable {
    /// Each specimen was prepared or treated on its own; technical scans of one
    /// specimen are not independent.
    case specimen
    /// The condition was assigned per preparation batch; specimens of one batch are
    /// not independent of each other.
    case batch
}

/// One spectrum's place in the experimental design.
public struct SampleSheetRow: Sendable, Hashable, Codable {
    /// The line in the sheet file, from 1, for messages.
    public var line: Int
    /// The spectrum the row describes: a spectrum name, file name or file name
    /// without its extension.
    public var spectrum: String
    public var specimen: String
    /// The preparation batch the specimen was made in.
    public var batch: String
    /// The scan's label within its specimen ("1", "contact 2"). Only identifies it.
    public var technicalReplicate: String
    public var condition: String
    /// Units with the same pair ID in two conditions are compared as a pair (the
    /// same film before and after, or two formulations made side by side).
    public var pairID: String?
    public var isExcluded: Bool
    public var exclusionReason: String?

    public init(
        line: Int, spectrum: String, specimen: String, batch: String, technicalReplicate: String,
        condition: String, pairID: String? = nil, isExcluded: Bool = false, exclusionReason: String? = nil
    ) {
        self.line = line
        self.spectrum = spectrum
        self.specimen = specimen
        self.batch = batch
        self.technicalReplicate = technicalReplicate
        self.condition = condition
        self.pairID = pairID
        self.isExcluded = isExcluded
        self.exclusionReason = exclusionReason
    }

    /// The independent unit this row belongs to at `level`. The batch is kept with a
    /// specimen so units sort by batch.
    public func unit(at level: IndependentUnitLevel) -> DesignUnitID {
        DesignUnitID(level: level, batch: batch, specimen: level == .specimen ? specimen : nil)
    }
}

/// Names one independent unit: a batch, or a specimen within its batch.
public struct DesignUnitID: Sendable, Hashable, Codable, Comparable, CustomStringConvertible {
    public var level: IndependentUnitLevel
    public var batch: String
    /// Set when ``level`` is ``IndependentUnitLevel/specimen``.
    public var specimen: String?

    public var description: String { specimen ?? batch }

    public static func < (lhs: DesignUnitID, rhs: DesignUnitID) -> Bool {
        (lhs.batch, lhs.specimen ?? "") < (rhs.batch, rhs.specimen ?? "")
    }
}

/// A declared sample design: which spectra are technical scans of which specimen,
/// which batch each specimen was prepared in, the condition, and the level whose
/// count is the independent sample size.
///
/// The sheet is the design; nothing here is guessed from file names. Read one with
/// ``SampleSheetParser``. The rows' specimen IDs can also serve as the explicit
/// `sampleID` that ``PLSStandard`` groups cross-validation folds by.
public struct SampleSheet: Sendable, Hashable, Codable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var unitLevel: IndependentUnitLevel
    /// In sheet order.
    public var rows: [SampleSheetRow]

    public init(unitLevel: IndependentUnitLevel, rows: [SampleSheetRow]) {
        self.schemaVersion = Self.currentSchemaVersion
        self.unitLevel = unitLevel
        self.rows = rows
    }

    /// Conditions in the order they first appear.
    public var conditions: [String] {
        var seen = Set<String>()
        return rows.map(\.condition).filter { seen.insert($0).inserted }
    }

    /// Whether any row declares a pair ID.
    public var isPaired: Bool { rows.contains { $0.pairID != nil } }

    /// The identity sent to ``PLSStandard/sampleID`` for a row: its independent
    /// unit, so every scan of one unit stays in one cross-validation fold.
    public func sampleID(for row: SampleSheetRow) -> String {
        let unit = row.unit(at: unitLevel)
        return unit.specimen.map { "\(unit.batch)/\($0)" } ?? unit.batch
    }
}
