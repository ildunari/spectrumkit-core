import Foundation

/// Folds are made from independent sample identities, never individual replicate rows.
/// Order is deterministic: first appearance of each sample in the standards.
public enum CrossValidationScheme: Sendable, Hashable, Codable {
    /// Hold out one independent sample and all its replicate measurements at once.
    case leaveOneOut
    /// Assign sample i (and every replicate) to fold i mod k.
    case venetianBlinds(folds: Int)

    public static func automatic(sampleCount: Int) -> CrossValidationScheme {
        sampleCount <= 20 ? .leaveOneOut : .venetianBlinds(folds: 10)
    }

    /// Row indices held out together. IDs are explicit biological/sample identity;
    /// neither equal concentrations nor similar filenames prove a shared identity.
    public func groups(sampleIDs: [String]) throws(QuantificationError) -> [[Int]] {
        guard sampleIDs.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw .invalidSampleGroups("sample identities must not be blank")
        }
        var order: [String] = []
        var rows: [String: [Int]] = [:]
        for (i, id) in sampleIDs.enumerated() {
            if rows[id] == nil { order.append(id) }
            rows[id, default: []].append(i)
        }
        guard order.count >= 3 else {
            throw .invalidSampleGroups("cross-validation needs at least three independent samples; got \(order.count)")
        }
        let k: Int
        switch self {
        case .leaveOneOut: k = order.count
        case .venetianBlinds(let folds):
            guard folds >= 2 else { throw .invalidSampleGroups("at least two folds are required") }
            k = min(folds, order.count)
        }
        var groups = [[Int]](repeating: [], count: k)
        for (i, id) in order.enumerated() { groups[i % k] += rows[id]! }
        return groups.map { $0.sorted() }
    }
}

/// One calibration observation, with the independent sample it belongs to.
public struct PLSStandard: Sendable, Hashable {
    public var name: String
    public var spectrum: Spectrum
    public var concentration: Double
    public var sampleID: String

    /// Omitted identity means one independent sample per spectrum UUID. Repeated
    /// observations of the same Spectrum remain grouped; technical replicates with
    /// different UUIDs must be assigned the same explicit sampleID by the caller.
    public init(name: String, spectrum: Spectrum, concentration: Double, sampleID: String? = nil) {
        self.name = name
        self.spectrum = spectrum
        self.concentration = concentration
        self.sampleID = sampleID ?? spectrum.id.uuidString
    }
}
