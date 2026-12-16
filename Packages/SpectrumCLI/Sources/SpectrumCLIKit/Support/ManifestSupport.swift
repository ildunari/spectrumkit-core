import Foundation
import SpectrumCore

/// What every manifest the command line writes shares.
enum ManifestSupport {
    static var tool: ExportManifest.Tool {
        ExportManifest.Tool(name: "spectrumkit", version: SpectrumKitCommand.version)
    }

    /// A run-local table: raw files and project originals are each hashed once,
    /// shared by input records and every output/operand link.
    struct Snapshot {
        let inputs: [ExportManifest.Input]
        private let files: [ExportManifest.Input]
        private let projects: [Project.ManifestSnapshot]

        init(_ set: InputSet, includingOperands: Bool = true) {
            files = set.files.map(\.manifestInput)
            projects = set.projects.enumerated().map { index, loaded in
                loaded.project.manifestSnapshot(
                    for: set.items.filter { $0.projectIndex == index }.compactMap(\.entryID),
                    includingOperands: includingOperands
                )
            }
            inputs = files + projects.flatMap(\.inputs)
        }

        func linked(_ records: [ExportManifest.SpectrumRecord], items: [LoadedSpectrum]) -> [ExportManifest.SpectrumRecord] {
            var linked = records
            for (position, item) in zip(records.indices, items) {
                if let file = item.fileIndex, files.indices.contains(file), linked[position].inputID == nil {
                    linked[position].inputID = files[file].id
                }
            }
            for (index, snapshot) in projects.enumerated() {
                let positions = zip(records.indices, items).filter { $0.1.projectIndex == index }.map(\.0)
                let done = snapshot.linked(positions.map { linked[$0] })
                for (position, record) in zip(positions, done) { linked[position] = record }
            }
            return linked
        }

        var operandRecords: [ExportManifest.SpectrumRecord] { projects.flatMap(\.operandRecords) }
    }
}
