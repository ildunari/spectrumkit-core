import Foundation

/// Joins other entries' spectra onto this one where they cover a different x range:
/// a UV and a visible detector range, or several Raman windows, as one spectrum
/// (`Spectrum.merged(with:overlap:scalesToMatch:)`). The gap list's F173.
///
/// The operands are joined on one at a time, in order; each later spectrum is the
/// "second" one to the result so far. They count as operands like a Combine
/// step's, so the step is stale when one of them changes.
///
/// Version 2 blends `.average` and `.crossfade` over the union of both spectra's
/// x coordinates in the overlap region, and for `scalesToMatch` scales `%T` spectra
/// in absorbance while requiring a positive scale factor. Saved version-1 steps
/// replay with their legacy behavior; `.keepFirst`/`.keepSecond` steps without
/// `scalesToMatch` remain version 1.
public struct MergeParameters: StepParameters {
    public static let currentVersion = 2

    /// The other spectra, by `SpectrumEntry` id, in order.
    public var operandEntryIDs: [UUID]
    /// What the result holds where the two spectra overlap.
    public var overlap: MergeOverlap
    /// Scale each second spectrum by the least-squares factor that matches it to the
    /// first over the overlap (`Spectrum.overlapScaleFactor(matching:)`) before joining.
    public var scalesToMatch: Bool
    /// Excluded from `CodingKeys` so legacy wire payloads stay byte-identical while
    /// equality, hashing and `formatVersion` distinguish v1 replay from v2 math.
    var replaysVersion1: Bool = false

    private enum CodingKeys: String, CodingKey {
        case operandEntryIDs, overlap, scalesToMatch
    }

    public init(operandEntryIDs: [UUID], overlap: MergeOverlap = .crossfade, scalesToMatch: Bool = false) {
        self.operandEntryIDs = operandEntryIDs
        self.overlap = overlap
        self.scalesToMatch = scalesToMatch
    }

    private var usesVersion2Behavior: Bool {
        scalesToMatch || overlap == .average || overlap == .crossfade
    }

    public var formatVersion: Int {
        usesVersion2Behavior && !replaysVersion1 ? 2 : 1
    }

    public func adapted(fromParametersVersion version: Int) -> Self {
        guard version == 1, usesVersion2Behavior else { return self }
        var copy = self
        copy.replaysVersion1 = true
        return copy
    }
}

/// What a merged spectrum holds where its two parts cover the same x values.
public enum MergeOverlap: String, Sendable, Hashable, Codable, CaseIterable {
    /// The first spectrum's points; the second only adds what lies outside them.
    case keepFirst
    /// The second spectrum's points; the first only adds what lies outside them.
    case keepSecond
    /// The mean of the two, on the first spectrum's points.
    case average
    /// A linear blend on the first spectrum's points, from all first at the overlap's
    /// edge on the first spectrum's side to all second at the edge on the other
    /// side, so the join has no step.
    case crossfade
}
