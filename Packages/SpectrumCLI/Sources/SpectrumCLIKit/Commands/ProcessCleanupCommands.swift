import ArgumentParser
import Foundation
import SpectrumCore

// MARK: - Spike and peak cleanup

struct RemoveSpikesCommand: StepCommand {
    static let kind = ProcessingKind.removeSpikes
    static let configuration = CommandConfiguration(
        commandName: "remove-spikes",
        abstract: "Replace narrow spikes (cosmic rays, glitches) with a line between their neighbours."
    )

    enum DirectionArgument: String, ExpressibleByArgument, CaseIterable {
        case up, down, both
        var direction: SpikeRemovalParameters.Direction {
            switch self {
            case .up: .up
            case .down: .down
            case .both: .both
            }
        }
    }

    @Option(name: .customLong("max-width"), help: "Widest spike removed, in points; wider features are left alone.")
    var maxWidth: Int = SpikeRemovalParameters().maxWidthPoints

    @Option(help: "Modified z-score of a point-to-point step that marks a spike edge (Whitaker & Hayes 2018); larger removes fewer.")
    var threshold: Double = SpikeRemovalParameters().threshold

    @Option(help: "Which way spikes point: up, down or both.")
    var direction: DirectionArgument = .both

    @OptionGroup var target: StepTargetOptions

    func validate() throws {
        guard maxWidth >= 1 else { throw ValidationError("--max-width must be at least 1 point.") }
        guard threshold.isFinite, threshold > 0 else { throw ValidationError("--threshold must be above 0.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .removeSpikes(SpikeRemovalParameters(maxWidthPoints: maxWidth, threshold: threshold, direction: direction.direction))
    }
}

struct RemovePeakCommand: StepCommand {
    static let kind = ProcessingKind.removePeak
    static let configuration = CommandConfiguration(
        commandName: "remove-peak",
        abstract: "Replace the points inside an x range with a line (or cubic) between the range's edges, keeping the points."
    )

    enum InterpolationArgument: String, ExpressibleByArgument, CaseIterable {
        case linear, cubic
        var interpolation: PeakRemovalParameters.Interpolation {
            self == .linear ? .linear : .cubic
        }
    }

    @Option(help: "x range as low:high.")
    var range: RangeArgument

    @Option(help: "linear, or cubic to match the spectrum's slope at each edge.")
    var interpolation: InterpolationArgument = .linear

    @OptionGroup var target: StepTargetOptions

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .removePeak(PeakRemovalParameters(range: range.range, interpolation: interpolation.interpolation))
    }
}
