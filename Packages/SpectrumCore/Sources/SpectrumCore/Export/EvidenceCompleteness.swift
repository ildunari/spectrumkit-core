import Foundation

// The evidence report's completeness check: each item and each section gets one
// explicit state, so a missing record never reads as a pass.

/// How far one part of the evidence goes.
public enum EvidenceState: String, Sendable, Hashable, Codable, CaseIterable {
    /// SpectrumKit computed and recorded it. Not a statement that it is correct.
    case computed
    /// Something records that a person reviewed it. SpectrumKit records no review
    /// sign-off yet, so the builder never assigns this.
    case reviewed
    /// A recorded flag says the result lies outside the domain its method was built
    /// for (a concentration outside the calibrated range, a spectrum unlike the
    /// calibration spectra by T² or Q).
    case outsideValidatedDomain
    /// The record exists but this report did not check it, or the project holds
    /// nothing to check it against.
    case notAssessed
    /// The information was never recorded (for example fit diagnostics saved
    /// before they existed) and is not reconstructed.
    case unavailable

    /// Which state a section shows when its items differ: the one that needs
    /// attention first.
    var precedence: Int {
        switch self {
        case .outsideValidatedDomain: 0
        case .unavailable: 1
        case .notAssessed: 2
        case .computed: 3
        case .reviewed: 4
        }
    }

    public var title: String {
        switch self {
        case .computed: "Computed"
        case .reviewed: "Reviewed"
        case .outsideValidatedDomain: "Outside validated domain"
        case .notAssessed: "Not assessed"
        case .unavailable: "Unavailable"
        }
    }
}

/// One section of the completeness check.
public struct EvidenceSection: Sendable, Hashable, Codable {
    /// "inputs", "software", "processing", "fits", "references",
    /// "identifications", "quantification", "replicates", "exclusions", "runLog"
    /// or "review".
    public var section: String
    public var state: EvidenceState
    /// How many items have each state, by `EvidenceState` raw value.
    public var counts: [String: Int]
    public var notes: [String]

    public init(section: String, state: EvidenceState, counts: [String: Int] = [:], notes: [String] = []) {
        self.section = section
        self.state = state
        self.counts = counts
        self.notes = notes
    }

    /// A section summarizing `items`: the state needing most attention, with the
    /// count of each. With no items the section is `empty` (not assessed unless
    /// said otherwise), with `emptyNote` explaining why.
    public static func summarizing(
        _ section: String, _ items: [EvidenceState], empty: EvidenceState = .notAssessed, emptyNote: String, notes: [String] = []
    ) -> EvidenceSection {
        guard let worst = items.min(by: { $0.precedence < $1.precedence }) else {
            return EvidenceSection(section: section, state: empty, notes: [emptyNote] + notes)
        }
        var counts: [String: Int] = [:]
        for item in items { counts[item.rawValue, default: 0] += 1 }
        return EvidenceSection(section: section, state: worst, counts: counts, notes: notes)
    }
}
