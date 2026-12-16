import Foundation

// A project's side of the export manifest: the stored originals as inputs, with
// the reader and import notes the project keeps for each, and the links from a
// spectrum record to its input or, for a combined entry, to what it was made from.

extension Project {
    /// The stored originals the given entries were imported from, as manifest
    /// inputs, each once, with the format, reader and import notes the project
    /// stores for it. A combined entry (an average, say) has none of its own; the
    /// originals of the members it was made from are listed instead, since they made
    /// its stored spectrum. With `includingOperands`, for processed data, the
    /// originals of every entry their enabled Combine steps use (directly or through
    /// others) are listed too, since those shaped the processed values.
    public func manifestInputs(for entryIDs: [UUID], includingOperands: Bool = true) -> [ExportManifest.Input] {
        var seen = Set<UUID>()
        let sourceIDs = manifestEntryIDs(for: entryIDs, includingOperands: includingOperands)
            .compactMap { entry(id: $0)?.sourceFileID }
            .filter { seen.insert($0).inserted }
        let inputs = manifestSourceInputs(Set(sourceIDs))
        return sourceIDs.compactMap { inputs[$0] }
    }

    /// Records for the entries the given ones need that are not among them: with
    /// `includingOperands` (processed data), those their enabled Combine steps use,
    /// directly or through others; always, the members of a combined entry (an
    /// average is taken of its members as processed) and the entries the members'
    /// steps use. Each has its name, entry id, source file, input id and stored
    /// steps, and no output file, so a replay can rebuild every operand. Sorted by name.
    public func manifestOperandRecords(for entryIDs: [UUID], includingOperands: Bool = true) -> [ExportManifest.SpectrumRecord] {
        let exported = Set(entryIDs)
        let used = Set(manifestEntryIDs(for: entryIDs, includingOperands: includingOperands)).subtracting(exported)
        let sources = Dictionary(sourceFiles.map { ($0.id, $0.fileName) }, uniquingKeysWith: { first, _ in first })
        let records = entries.filter { used.contains($0.id) }
            .map { entry in
                ExportManifest.SpectrumRecord(
                    name: entry.spectrum.name, entryID: entry.id, sourceFile: entry.sourceFileID.flatMap { sources[$0] },
                    history: entry.history
                )
            }
            .sorted { ($0.name, $0.entryID?.uuidString ?? "") < ($1.name, $1.entryID?.uuidString ?? "") }
        return manifestLinked(records)
    }

    /// `records` with each project entry's ``ExportManifest/SpectrumRecord/inputID``
    /// (the id of its stored original in ``manifestInputs(for:includingOperands:)``)
    /// and, for a combined entry, ``ExportManifest/SpectrumRecord/combinedFrom``
    /// filled in where they are not set yet. Records without an entry id are kept as they are.
    public func manifestLinked(_ records: [ExportManifest.SpectrumRecord]) -> [ExportManifest.SpectrumRecord] {
        let ids = records.compactMap(\.entryID)
        return manifestSnapshot(for: ids, includingOperands: false).linked(records)
    }

    /// Immutable, export-scoped provenance. Each original is hashed once and the
    /// same input table links outputs, operands and combined origins. Make a new
    /// snapshot after any source-byte or import-metadata change.
    public func manifestSnapshot(for entryIDs: [UUID], includingOperands: Bool = true) -> ManifestSnapshot {
        ManifestSnapshot(project: self, entryIDs: entryIDs, includingOperands: includingOperands)
    }

    public struct ManifestSnapshot: Sendable {
        public let inputs: [ExportManifest.Input]
        private let project: Project
        private let exported: Set<UUID>
        private let used: Set<UUID>
        private let inputIDs: [UUID: String]

        fileprivate init(project: Project, entryIDs: [UUID], includingOperands: Bool) {
            self.project = project
            exported = Set(entryIDs)
            let ids = project.manifestEntryIDs(for: entryIDs, includingOperands: includingOperands)
            used = Set(ids).subtracting(exported)
            let entries = Dictionary(project.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var seen = Set<UUID>()
            let sources = ids.compactMap { entries[$0]?.sourceFileID }.filter { seen.insert($0).inserted }
            let table = project.manifestSourceInputs(Set(sources))
            inputs = sources.compactMap { table[$0] }
            inputIDs = Dictionary(ids.compactMap { id -> (UUID, String)? in
                guard let source = entries[id]?.sourceFileID, let input = table[source]?.id else { return nil }
                return (id, input)
            }, uniquingKeysWith: { first, _ in first })
        }

        public func linked(_ records: [ExportManifest.SpectrumRecord]) -> [ExportManifest.SpectrumRecord] {
            records.map { record in
                guard let id = record.entryID else { return record }
                var record = record
                if record.inputID == nil { record.inputID = inputIDs[id] }
                if record.combinedFrom == nil {
                    record.combinedFrom = project.manifestCombinedOrigin(of: id, inputIDs: inputIDs, visiting: [])
                }
                return record
            }
        }

        public var operandRecords: [ExportManifest.SpectrumRecord] {
            let sources = Dictionary(project.sourceFiles.map { ($0.id, $0.fileName) }, uniquingKeysWith: { first, _ in first })
            let records = project.entries.filter { used.contains($0.id) }.map { entry in
                ExportManifest.SpectrumRecord(
                    name: entry.spectrum.name, entryID: entry.id, sourceFile: entry.sourceFileID.flatMap { sources[$0] },
                    history: entry.history
                )
            }.sorted { ($0.name, $0.entryID?.uuidString ?? "") < ($1.name, $1.entryID?.uuidString ?? "") }
            return linked(records)
        }
    }

    /// What a combined entry was made from: the operation and its members, by id,
    /// name and input, recursively for a member that is itself combined. nil for an
    /// imported entry.
    public func manifestCombinedOrigin(of entryID: UUID) -> ExportManifest.CombinedOrigin? {
        let ids = manifestEntryIDs(for: [entryID], includingOperands: false)
        return manifestCombinedOrigin(of: entryID, inputIDs: manifestInputIDs(for: ids), visiting: [])
    }

    // MARK: Helpers

    /// `entryIDs`, then (with `includingOperands`) the entries their enabled Combine
    /// steps use, then every member of a combined entry among them and the entries
    /// the members' steps use (the average was taken of the members as processed),
    /// recursively. Each once, in that order.
    func manifestEntryIDs(for entryIDs: [UUID], includingOperands: Bool) -> [UUID] {
        let dependencies = dependencies
        var ids: [UUID] = []
        var seen = Set<UUID>()
        var operandsAdded = Set<UUID>()
        func add(_ id: UUID) {
            if seen.insert(id).inserted { ids.append(id) }
        }
        func addOperands(of id: UUID) {
            guard operandsAdded.insert(id).inserted else { return }
            for operand in dependencies.dependencies(of: id).sorted(by: { $0.uuidString < $1.uuidString }) {
                add(operand)
            }
        }
        for id in entryIDs { add(id) }
        if includingOperands {
            for id in entryIDs { addOperands(of: id) }
        }
        var index = 0
        while index < ids.count {
            if case let .combined(parameters)? = entry(id: ids[index])?.origin {
                for member in parameters.operandEntryIDs {
                    add(member)
                    addOperands(of: member)
                }
            }
            index += 1
        }
        return ids
    }

    /// Each given source file with stored bytes, as a manifest input, by source id.
    func manifestSourceInputs(_ sourceIDs: Set<UUID>) -> [UUID: ExportManifest.Input] {
        var inputs: [UUID: ExportManifest.Input] = [:]
        for source in sourceFiles where sourceIDs.contains(source.id) && inputs[source.id] == nil {
            guard let bytes = originals[source.id] else { continue }
            inputs[source.id] = ExportManifest.Input(
                fileName: source.fileName, data: bytes, sourceFileID: source.id, format: source.format.rawValue,
                decoder: source.decoderVersion, metadata: source.metadata
            )
        }
        return inputs
    }

    /// The input id of each given entry's stored original, by entry id.
    func manifestInputIDs(for entryIDs: [UUID]) -> [UUID: String] {
        var sourceOf: [UUID: UUID] = [:]
        for id in entryIDs {
            if let source = entry(id: id)?.sourceFileID { sourceOf[id] = source }
        }
        let inputs = manifestSourceInputs(Set(sourceOf.values))
        return sourceOf.compactMapValues { inputs[$0]?.id }
    }

    private func manifestCombinedOrigin(of entryID: UUID, inputIDs: [UUID: String], visiting: Set<UUID>) -> ExportManifest.CombinedOrigin? {
        guard !visiting.contains(entryID), case let .combined(parameters)? = entry(id: entryID)?.origin else { return nil }
        let visiting = visiting.union([entryID])
        let members = parameters.operandEntryIDs.map { member in
            let memberEntry = entry(id: member)
            return ExportManifest.CombinedOrigin.Member(
                entryID: member, name: memberEntry?.spectrum.name, inputID: inputIDs[member],
                combinedFrom: manifestCombinedOrigin(of: member, inputIDs: inputIDs, visiting: visiting),
                history: memberEntry?.history
            )
        }
        return ExportManifest.CombinedOrigin(operation: parameters.operation, factor: parameters.factor, grid: parameters.grid, members: members)
    }
}
