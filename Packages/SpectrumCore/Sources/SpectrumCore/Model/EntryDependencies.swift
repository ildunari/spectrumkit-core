import Foundation

/// The version of everything an entry's processed spectrum is computed from: its own
/// history revision and, through enabled Combine (arithmetic) steps, the history
/// revisions of every entry it uses, directly or through other entries.
///
/// Results (peak lists, fits) store the effective revision they were computed from
/// and are stale when the entry's current one differs (`PeakList.isStale(in:)`,
/// `FitResult.isStale(in:)`). An entry with no Combine operands has empty
/// `operandRevisions`, so its effective revision is just its `historyRevision`, which
/// is what results saved before operands were tracked recorded.
///
/// Revisions count edits, so undoing an edit and making a different one brings a
/// revision back to a value it had before. `fingerprint` tells those branches apart:
/// a stable hash of the content (source spectrum and history steps, including each
/// step's parameter and algorithm versions) of the entry and every entry it depends on.
public struct EffectiveRevision: Sendable, Hashable, Codable {
    /// The entry's own `SpectrumEntry.historyRevision`.
    public var historyRevision: Int
    /// `historyRevision` of each entry the processed spectrum depends on, by entry id,
    /// transitively and without the entry itself. Operands no longer in the project
    /// are left out, so removing (or restoring) one changes the value.
    public var operandRevisions: [UUID: Int]
    /// Content hash of the entry and its dependencies (see `ContentFingerprint`). nil
    /// in results saved before fingerprints were recorded.
    public var fingerprint: String?

    public init(historyRevision: Int, operandRevisions: [UUID: Int] = [:], fingerprint: String? = nil) {
        self.historyRevision = historyRevision
        self.operandRevisions = operandRevisions
        self.fingerprint = fingerprint
    }

    /// Whether a result computed at this revision still matches `current`, the entry's
    /// revision now. A result without a fingerprint (saved before they existed) is
    /// compared by revisions alone.
    public func matches(_ current: EffectiveRevision?) -> Bool {
        guard let current else { return false }
        guard fingerprint != nil else {
            return historyRevision == current.historyRevision && operandRevisions == current.operandRevisions
        }
        return self == current
    }
}

/// Which entries each entry's processed spectrum depends on through its enabled
/// Combine steps. Built once from a project's entries; every query is deterministic
/// and terminates on cycles.
public struct EntryDependencies: Sendable {
    private let revisions: [UUID: Int]
    /// `ContentFingerprint.entry(_:)` of each entry.
    private let contents: [UUID: UInt64]
    /// Direct operands of enabled arithmetic steps, in history order, without repeats.
    private let direct: [UUID: [UUID]]
    /// Every entry in the project each entry reaches, possibly including itself.
    private let reachable: [UUID: Set<UUID>]

    public init(entries: [SpectrumEntry]) {
        self.init(entries: entries, algorithmVersionWithUnits: ProcessingStep.algorithmVersion(for:inputYUnit:inputXUnit:))
    }

    init(entries: [SpectrumEntry], algorithmVersion: (ProcessingStep, YUnit?) -> Int) {
        self.init(entries: entries, algorithmVersionWithUnits: { step, yUnit, _ in algorithmVersion(step, yUnit) })
    }

    private init(entries: [SpectrumEntry], algorithmVersionWithUnits: (ProcessingStep, YUnit?, XUnit?) -> Int) {
        var revisions: [UUID: Int] = [:]
        var contents: [UUID: UInt64] = [:]
        var direct: [UUID: [UUID]] = [:]
        // Compute each entry's final x unit (resolving non-entry x-changing steps)
        // so `resample(.entry(id))` can infer its output x unit deterministically.
        var entryXUnits: [UUID: XUnit] = [:]
        for entry in entries where entryXUnits[entry.id] == nil {
            var current: XUnit? = entry.spectrum.xUnit
            for step in entry.history where step.isEnabled {
                current = step.parameters.outputXUnit(from: current)
            }
            if let current { entryXUnits[entry.id] = current }
        }
        for entry in entries where revisions[entry.id] == nil {
            revisions[entry.id] = entry.historyRevision
            contents[entry.id] = ContentFingerprint.entry(
                entry, referenceXUnits: entryXUnits, algorithmVersionWithUnits: algorithmVersionWithUnits
            )
            direct[entry.id] = Self.operands(in: entry.history)
        }
        var reachable: [UUID: Set<UUID>] = [:]
        for id in direct.keys {
            var seen: Set<UUID> = []
            var stack = direct[id] ?? []
            while let next = stack.popLast() {
                guard revisions[next] != nil, seen.insert(next).inserted else { continue }
                stack.append(contentsOf: direct[next] ?? [])
            }
            reachable[id] = seen
        }
        self.revisions = revisions
        self.contents = contents
        self.direct = direct
        self.reachable = reachable
    }

    /// The operands of the enabled arithmetic and alignment steps in `steps`, in order, without repeats.
    public static func operands(in steps: [ProcessingStep]) -> [UUID] {
        var result: [UUID] = []
        for step in steps where step.isEnabled {
            for id in step.parameters.operandEntryIDs where !result.contains(id) { result.append(id) }
        }
        return result
    }

    /// The entry's direct operands (enabled Combine steps), including ids no longer in
    /// the project.
    public func operands(of entryID: UUID) -> [UUID] {
        direct[entryID] ?? []
    }

    /// Every entry in the project the entry depends on, directly or through others.
    /// Contains the entry itself only when it is in a cycle.
    public func dependencies(of entryID: UUID) -> Set<UUID> {
        reachable[entryID] ?? []
    }

    /// Whether `entryID`'s processed spectrum needs `other`'s (directly or not).
    public func depends(_ entryID: UUID, on other: UUID) -> Bool {
        dependencies(of: entryID).contains(other)
    }

    /// Whether using `operand` in a Combine step of `entryID` would make the entry use
    /// itself: the operand is the entry, or depends on it.
    public func wouldCycle(_ entryID: UUID, using operand: UUID) -> Bool {
        operand == entryID || depends(operand, on: entryID)
    }

    /// Entries that depend on themselves through their Combine steps. Their steps
    /// that close the loop cannot run.
    public var cycleMembers: Set<UUID> {
        Set(reachable.compactMap { id, set in set.contains(id) ? id : nil })
    }

    /// See `EffectiveRevision`. nil for an id not in the project.
    public func effectiveRevision(of entryID: UUID) -> EffectiveRevision? {
        guard let own = revisions[entryID] else { return nil }
        var operands: [UUID: Int] = [:]
        let used = dependencies(of: entryID).union([entryID])
        for id in used where id != entryID {
            operands[id] = revisions[id]
        }
        let fingerprint = ContentFingerprint.combine(used.map { ($0, contents[$0] ?? 0) })
        return EffectiveRevision(historyRevision: own, operandRevisions: operands, fingerprint: fingerprint)
    }
}

extension Project {
    /// The entries' Combine dependencies. Build it once when asking about many entries.
    public var dependencies: EntryDependencies {
        EntryDependencies(entries: entries)
    }

    /// The version of everything the entry's processed spectrum is computed from:
    /// its own history revision plus, transitively, those of the entries its enabled
    /// Combine steps use. Cycle-safe. nil when the entry is not in the project.
    /// Equal to `EffectiveRevision(historyRevision:)` for an entry without operands.
    /// Store it on new results and compare with `isStale(in:)`.
    public func effectiveRevision(of entryID: UUID) -> EffectiveRevision? {
        dependencies.effectiveRevision(of: entryID)
    }

    /// Entries that depend on themselves through their Combine steps.
    public var dependencyCycleMembers: Set<UUID> {
        dependencies.cycleMembers
    }
}

/// Stable content hashes for `EffectiveRevision.fingerprint`. FNV-1a over bytes that
/// do not depend on the process (unlike `Hasher`), so a hash saved in a project file
/// still matches after reopening it.
enum ContentFingerprint {
    /// The entry's source spectrum id and its history steps' parameters, parameter
    /// versions, ids, enabled flags and any enabled step's algorithm revision above 1.
    /// Step dates are left out: they do not change the output.
    static func entry(
        _ entry: SpectrumEntry
    ) -> UInt64 {
        Self.entry(entry, algorithmVersionWithUnits: ProcessingStep.algorithmVersion(for:inputYUnit:inputXUnit:))
    }

    static func entry(
        _ entry: SpectrumEntry,
        algorithmVersion: (ProcessingStep, YUnit?) -> Int
    ) -> UInt64 {
        Self.entry(entry, algorithmVersionWithUnits: { step, yUnit, _ in algorithmVersion(step, yUnit) })
    }

    static func entry(
        _ entry: SpectrumEntry,
        referenceXUnits: [UUID: XUnit] = [:],
        algorithmVersionWithUnits: (ProcessingStep, YUnit?, XUnit?) -> Int
    ) -> UInt64 {
        var hash = fnv(Array(entry.spectrum.id.uuidString.utf8))
        let steps = entry.history.map { step in
            var step = step
            step.date = Date(timeIntervalSinceReferenceDate: 0)
            return step
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(steps) {
            hash = fnv(Array(data), seed: hash)
        } else {
            // Not encodable (a non-finite value); still deterministic for these steps.
            hash = fnv(Array(String(describing: steps).utf8), seed: hash)
            for step in steps {
                let paramVersion = Int64(step.parametersVersion).littleEndian
                hash = fnv(withUnsafeBytes(of: paramVersion) { Array($0) }, seed: hash)
            }
        }
        // Only mix algorithm versions for enabled steps whose revision differs from
        // baseline 1 (kind, isEnabled and parametersVersion are already in the encoded
        // step JSON). This keeps pre-existing v1-only saved fingerprints byte-identical
        // while deterministically invalidating results affected by a math change.
        let inputYUnits = ProcessingStep.inferredInputYUnits(for: steps, initialYUnit: entry.spectrum.yUnit)
        let inputXUnits = ProcessingStep.inferredInputXUnits(
            for: steps, initialXUnit: entry.spectrum.xUnit, referenceXUnits: referenceXUnits
        )
        for index in steps.indices where steps[index].isEnabled {
            let step = steps[index]
            let algoVersion = algorithmVersionWithUnits(step, inputYUnits[index], inputXUnits[index])
            guard algoVersion != 1 else { continue }
            let stepIndex = Int64(index).littleEndian
            hash = fnv(withUnsafeBytes(of: stepIndex) { Array($0) }, seed: hash)
            hash = fnv(Array(step.kind.rawValue.utf8) + [0], seed: hash)
            let paramVersion = Int64(step.parametersVersion).littleEndian
            hash = fnv(withUnsafeBytes(of: paramVersion) { Array($0) }, seed: hash)
            let encodedAlgo = Int64(algoVersion).littleEndian
            hash = fnv(withUnsafeBytes(of: encodedAlgo) { Array($0) }, seed: hash)
        }
        return hash
    }

    /// One hash for a set of entries' hashes, independent of their order.
    static func combine(_ parts: [(UUID, UInt64)]) -> String {
        var hash = fnv([])
        for (id, content) in parts.sorted(by: { $0.0.uuidString < $1.0.uuidString }) {
            hash = fnv(Array(id.uuidString.utf8), seed: hash)
            hash = fnv(withUnsafeBytes(of: content.littleEndian) { Array($0) }, seed: hash)
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    private static func fnv(_ bytes: [UInt8], seed: UInt64 = 0xcbf2_9ce4_8422_2325) -> UInt64 {
        var hash = seed
        for byte in bytes {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return hash
    }
}
