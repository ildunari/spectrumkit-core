import Foundation

// MARK: - Spike and peak cleanup

/// Remove narrow spikes (cosmic rays, single-point glitches) and fill them in from
/// their neighbours. `SpikeRemoval.swift` describes the test.
///
/// Spectragryph's spike dialog has a maximum spike width in points and a "backward"
/// option; its exact rules are not published. Here the width means the same thing,
/// the threshold is Whitaker & Hayes's modified z-score cutoff, and `direction`
/// chooses which way spikes may point.
public struct SpikeRemovalParameters: StepParameters {
    public static let currentVersion = 1

    public enum Direction: String, Sendable, Hashable, Codable, CaseIterable {
        /// Spikes above the spectrum (cosmic rays in Raman counts).
        case up
        /// Dips below the spectrum.
        case down
        case both
    }

    /// Widest spike removed, in points (at least 1). Anything wider is left alone.
    public var maxWidthPoints: Int
    /// Modified z-score of a point-to-point step above which it counts as a spike
    /// edge. Larger values remove fewer spikes.
    public var threshold: Double
    public var direction: Direction

    public init(maxWidthPoints: Int = 3, threshold: Double = 7, direction: Direction = .both) {
        self.maxWidthPoints = maxWidthPoints
        self.threshold = threshold
        self.direction = direction
    }
}

/// Replace the points inside one x range with a curve between the range's edges, as
/// if the band there was never measured. Unlike `cutRange` with `keepInside: false`,
/// the points stay; only their y values change.
public struct PeakRemovalParameters: StepParameters {
    public static let currentVersion = 1

    public enum Interpolation: String, Sendable, Hashable, Codable, CaseIterable {
        /// A straight line between the spectrum's values at the two edges.
        case linear
        /// A cubic that also matches the spectrum's slope just outside each edge.
        case cubic
    }

    public var range: ClosedRange<Double>
    public var interpolation: Interpolation

    public init(range: ClosedRange<Double>, interpolation: Interpolation = .linear) {
        self.range = range
        self.interpolation = interpolation
    }
}
