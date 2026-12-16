import Foundation

/// A saved library search for one spectrum (format 4): when it was run, which
/// methods at which weights, and the best references with the score each had and
/// the content hash of the reference as it was then, so the result stays
/// explainable after the library changes.
public struct IdentificationRecord: Sendable, Hashable, Codable, Identifiable {
    /// How many hits a record keeps.
    public static let hitLimit = 10

    public struct Method: Sendable, Hashable, Codable {
        /// `ReferenceMatchMethod.identifier`: `first-derivative` or `absorbance`.
        public var name: String
        /// Relative weight as the person set it; a record's score is the weighted
        /// mean with weights scaled to sum to 1.
        public var weight: Double

        public init(name: String, weight: Double) {
            self.name = name
            self.weight = weight
        }
    }

    public struct Hit: Sendable, Hashable, Codable {
        /// The reference's id in the library (`ReferenceEntry.id`).
        public var referenceID: String
        public var name: String
        /// 0 to 1, the weighted mean over `methods`.
        public var score: Double
        public var contentHash: String

        public init(referenceID: String, name: String, score: Double, contentHash: String) {
            self.referenceID = referenceID
            self.name = name
            self.score = score
            self.contentHash = contentHash
        }
    }

    public var id: UUID
    /// The `SpectrumEntry` that was searched.
    public var entryID: UUID
    public var date: Date
    public var methods: [Method]
    /// Best first, at most ``hitLimit``.
    public var hits: [Hit]

    public init(id: UUID = UUID(), entryID: UUID, date: Date = Date(), methods: [Method], hits: [Hit]) {
        self.id = id
        self.entryID = entryID
        self.date = date
        self.methods = methods
        self.hits = Array(hits.prefix(Self.hitLimit))
    }

    /// A record from search results; methods with no weight are not recorded.
    public init(
        entryID: UUID, date: Date = Date(),
        methods: [(method: ReferenceMatchMethod, weight: Double)], hits: [ReferenceHit]
    ) {
        self.init(
            entryID: entryID, date: date,
            methods: methods.filter { $0.weight.isFinite && $0.weight > 0 }.map { Method(name: $0.method.identifier, weight: $0.weight) },
            hits: hits.map { Hit(referenceID: $0.entryID, name: $0.name, score: $0.score, contentHash: $0.contentHash) }
        )
    }

    public var topHit: Hit? { hits.first }

    /// "First derivative 70 %, Absorbance 30 %", or just the method's name when it
    /// is the only one. A name this version does not know is shown as saved.
    public var methodsSummary: String {
        func title(_ method: Method) -> String {
            ReferenceMatchMethod(identifier: method.name)?.displayName ?? method.name
        }
        let shares = Self.percentShares(of: methods.map(\.weight))
        guard methods.count > 1, shares.contains(where: { $0 > 0 }) else { return methods.first.map(title) ?? "" }
        return zip(methods, shares).map { "\(title($0)) \($1) %" }.joined(separator: ", ")
    }

    /// Each weight as a whole percent of the total, adding up to 100: the shares are
    /// rounded down and the leftover points go to the largest remainders (so 1:7 reads
    /// 13 % and 87 %, not 13 % and 88 %). Scaled by the largest weight first so weights
    /// near `Double.greatestFiniteMagnitude` do not overflow; a weight that is not
    /// positive and finite is 0 %.
    public static func percentShares(of weights: [Double]) -> [Int] {
        let usable = weights.map { $0.isFinite && $0 > 0 ? $0 : 0 }
        guard let largest = usable.max(), largest > 0 else { return weights.map { _ in 0 } }
        let scaled = usable.map { $0 / largest }
        let total = scaled.reduce(0, +)
        let exact = scaled.map { 100 * $0 / total }
        var shares = exact.map { Int($0.rounded(.down)) }
        var leftover = 100 - shares.reduce(0, +)
        // Ties go to the earlier method.
        for index in exact.indices.sorted(by: { (exact[$0] - Double(shares[$0]), -$0) > (exact[$1] - Double(shares[$1]), -$1) }) where leftover > 0 && usable[index] > 0 {
            shares[index] += 1
            leftover -= 1
        }
        return shares
    }
}

extension Project {
    /// Appends a record. Undo is the caller's: name it `UndoActionName.saveIdentification`.
    @discardableResult
    public mutating func addIdentification(_ record: IdentificationRecord) -> Bool {
        guard entry(id: record.entryID) != nil, !record.hits.isEmpty else { return false }
        identifications = (identifications ?? []) + [record]
        return true
    }

    /// Removes a record, and the list itself once it is empty so the project can
    /// save as format 3 again. Undo name: `UndoActionName.deleteIdentification`.
    @discardableResult
    public mutating func removeIdentification(id: IdentificationRecord.ID) -> Bool {
        guard let existing = identifications, existing.contains(where: { $0.id == id }) else { return false }
        let remaining = existing.filter { $0.id != id }
        identifications = remaining.isEmpty ? nil : remaining
        return true
    }

    /// The records for one spectrum, oldest first.
    public func identifications(for entryID: UUID) -> [IdentificationRecord] {
        (identifications ?? []).filter { $0.entryID == entryID }
    }
}

extension Project {
    /// The saved identifications with each entry id replaced by that entry's spectrum
    /// id, the key the app's band views use (as `assignmentsBySpectrumID` does for
    /// assignments). A record whose entry is gone is left out.
    public var identificationsBySpectrumID: [IdentificationRecord]? {
        guard let identifications else { return nil }
        let spectrumIDs = Dictionary(entries.map { ($0.id, $0.spectrum.id) }, uniquingKeysWith: { first, _ in first })
        let mapped = identifications.compactMap { record -> IdentificationRecord? in
            guard let spectrumID = spectrumIDs[record.entryID] else { return nil }
            var copy = record
            copy.entryID = spectrumID
            return copy
        }
        return mapped.isEmpty ? nil : mapped
    }

    /// Replaces the records of the entries that `records` (keyed by spectrum id, as
    /// `identificationsBySpectrumID` returns them) names, keeping every other record,
    /// and returns false when nothing changed. Records for a spectrum no entry plots
    /// are dropped; an empty result is nil so the project can save as format 3 again.
    @discardableResult
    public mutating func setIdentifications(bySpectrumID records: [IdentificationRecord]?) -> Bool {
        let owners = Dictionary(entries.map { ($0.spectrum.id, $0.id) }, uniquingKeysWith: { first, _ in first })
        let incoming = (records ?? []).compactMap { record -> IdentificationRecord? in
            guard let entryID = owners[record.entryID] else { return nil }
            var copy = record
            copy.entryID = entryID
            return copy
        }
        let known = Set(entries.map(\.id))
        // Records of entries the view layer shows are replaced; records it cannot show stay.
        let hidden = (identifications ?? []).filter { !known.contains($0.entryID) }
        let merged = incoming + hidden
        let result = merged.isEmpty ? nil : merged
        guard result != identifications else { return false }
        identifications = result
        return true
    }
}
