import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit process merge`: join spectra that cover different x ranges.
struct MergeCommand: StepCommand {
    static let kind = ProcessingKind.merge
    static let configuration = CommandConfiguration(
        commandName: "merge",
        abstract: "Join other spectra covering different x ranges onto each spectrum (UV + Vis detectors, Raman windows).",
        discussion: """
        --operand takes a file, or with a project input, the name or id of another \
        spectrum in it; several are joined on in order. Where only one spectrum has \
        points they are kept as they are; ranges that neither overlap nor touch are \
        refused, since the gap between them was never measured. Where both do, --overlap decides: first \
        (this spectrum's points), second (the operand's), average, or crossfade (a \
        linear blend from this spectrum at its side of the overlap to the operand at \
        the other). --scale first multiplies the operand by the least-squares factor \
        that matches it to this spectrum over the overlap. The operand is converted to \
        this spectrum's x unit, and between absorbance and %T; other y units must match.
        """
    )

    enum Overlap: String, ExpressibleByArgument, CaseIterable {
        case first, second, average, crossfade

        var value: MergeOverlap {
            switch self {
            case .first: .keepFirst
            case .second: .keepSecond
            case .average: .average
            case .crossfade: .crossfade
            }
        }
    }

    @Option(name: .customLong("operand"), help: "The spectrum to join on (repeatable).")
    var operands: [String] = []

    @Option(help: "first, second, average or crossfade: what the overlap region holds.")
    var overlap: Overlap = .crossfade

    @Flag(help: "Scale each operand to match this spectrum over the overlap (least-squares factor) before joining.")
    var scale = false

    @OptionGroup var target: StepTargetOptions

    var operandReferences: [String] { operands }
    var allowsMultipleSpectraPerOperand: Bool { true }

    /// A spectrum merged with itself would only be itself again.
    var skipsOperandTargets: Bool { true }

    func validate() throws {
        guard !operands.isEmpty else { throw ValidationError("Give at least one --operand.") }
    }

    func parameters(operandIDs: [UUID]) throws -> ProcessingParameters {
        .merge(MergeParameters(operandEntryIDs: operandIDs, overlap: overlap.value, scalesToMatch: scale))
    }
}
