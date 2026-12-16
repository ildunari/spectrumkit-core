import Foundation
import SpectrumCore

// What a project entry's history needs from other entries, carried with the spectrum
// so it still means something outside the project (spectra JSON, figures).
extension ProjectReplay {
    /// The entries the applied history combines with, as recipe references under
    /// their entry ids, so `recipe create --from` can keep those steps. Each carries
    /// the operand's processed spectrum, which is what the step used.
    func carriedReferences(of entry: SpectrumEntry, in project: Project) -> [RecipeReference] {
        var references: [RecipeReference] = []
        for step in appliedHistory(of: entry) {
            for id in step.parameters.operandEntryIDs where !references.contains(where: { $0.id == id }) {
                guard let operand = project.entry(id: id), let spectrum = spectra[id] else { continue }
                references.append(RecipeReference(id: id, name: references.freeName(operand.name), spectrum: spectrum, origin: "Project entry"))
            }
        }
        return references
    }

    /// The replicates behind an entry whose last applied step averages it with other
    /// entries: the entry before that step plus the step's operands. Nil when the
    /// entry is not such an average or a replicate had a skipped step, so a band
    /// never surrounds a spectrum it was not computed for (the app's rule).
    func replicates(of entry: SpectrumEntry) -> ReplicateSpectrumStatistics? {
        let history = appliedHistory(of: entry)
        guard let average = ReplicateSpectrumStatistics.averageStep(in: history),
              let processed = spectra[entry.id], !incomplete.contains(entry.id) else { return nil }
        let applier = ProcessingStepApplier()
        var operands: [UUID: Spectrum] = [:]
        for step in history[..<average.index] {
            for id in step.parameters.operandEntryIDs { operands[id] = spectra[id] }
        }
        guard let before = try? history[..<average.index].reduce(entry.spectrum, { try applier.apply($1, to: $0, operands: operands) }) else { return nil }
        var replicates = [before]
        for id in average.parameters.operandEntryIDs {
            guard let spectrum = spectra[id], !incomplete.contains(id) else { return nil }
            replicates.append(spectrum)
        }
        guard var statistics = try? ReplicateSpectrumStatistics(replicates),
              statistics.mean.pointCount == processed.pointCount else { return nil }
        // The replayed Average has the same values; keeping it makes the statistics
        // match the item's spectrum (`LoadedSpectrum.currentReplicates`).
        statistics.mean = processed
        return statistics
    }
}
