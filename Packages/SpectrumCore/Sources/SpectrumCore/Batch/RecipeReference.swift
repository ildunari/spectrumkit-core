import Foundation

/// A spectrum a recipe carries with it, such as a blank, a solvent or a substrate,
/// for its arithmetic steps to use ("subtract the blank") on every spectrum it runs on.
///
/// The recipe stores its own copy of the data rather than pointing at a project entry
/// or a file, so the same recipe gives the same results in any project, on any Mac
/// and from the command line, and a later edit to the original spectrum cannot
/// change what an earlier recipe version ran with (roadmap "shared inputs": shared
/// references must be explicit, including which version each run uses). Replacing
/// the data gives the reference a new ``fingerprint``; the recipe version that
/// used the old data keeps it.
public struct RecipeReference: Sendable, Hashable, Codable, Identifiable {
    /// The id arithmetic steps name in ``ArithmeticParameters/operandEntryIDs``.
    public let id: UUID
    public var name: String
    public var spectrum: Spectrum
    /// Where the data came from ("Blank.spa", "Lab.spectrumkit › KBr blank"), for people.
    public var origin: String?
    public var addedDate: Date

    public init(id: UUID = UUID(), name: String, spectrum: Spectrum, origin: String? = nil, addedDate: Date = Date()) {
        self.id = id
        self.name = name
        self.spectrum = spectrum
        self.origin = origin
        self.addedDate = addedDate
    }

    /// A short code that changes whenever the reference's data or units change
    /// (64-bit FNV-1a over the units and the exact bits of every x and y), so results
    /// can say which data a run subtracted. Not a security hash.
    public var fingerprint: String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ value: UInt64) {
            for shift in stride(from: 0, to: 64, by: 8) {
                hash ^= (value >> UInt64(shift)) & 0xff
                hash = hash &* 0x0000_0100_0000_01b3
            }
        }
        for byte in (spectrum.xUnit.rawValue + "|" + spectrum.yUnit.rawValue).utf8 { mix(UInt64(byte)) }
        for x in spectrum.xValues { mix(x.bitPattern) }
        for y in spectrum.yValues { mix(y.bitPattern) }
        return String(hash, radix: 16).leftPadded(to: 16)
    }

    /// The name with the first 8 characters of the fingerprint, as results show it:
    /// "KBr blank (3fa2c91e)".
    public var label: String {
        "\(name) (\(fingerprint.prefix(8)))"
    }
}

extension Recipe {
    /// The reusable, enabled steps of a history, as fresh steps, together with the
    /// references its arithmetic, merge, MSC, reference-correction, sensitivity-correction
    /// and Resample-onto-a-grid steps need
    /// (``ProcessingParameters/recipeOperandEntryIDs``). Such a step is kept when every
    /// spectrum it uses is in `operands` (by project entry id): each such spectrum
    /// becomes a reference, once even when several steps use it, and the step's
    /// operands are renamed to the references' ids. Steps using spectra not in
    /// `operands` are left out and counted in `skipped`, as are other steps that
    /// name a spectrum (Align against a reference) and kinds a recipe cannot hold.
    public static func steps(
        from history: [ProcessingStep],
        capturing operands: [UUID: (name: String, spectrum: Spectrum)]
    ) -> (steps: [ProcessingStep], references: [RecipeReference], skipped: Int) {
        var references: [UUID: RecipeReference] = [:]
        var order: [UUID] = []
        var kept: [ProcessingStep] = []
        for step in history where step.isEnabled {
            let operandIDs = step.parameters.recipeOperandEntryIDs
            guard !operandIDs.isEmpty else {
                // Align against a reference spectrum is not captured yet, so it is skipped.
                if isReusable(step.parameters) { kept.append(ProcessingStep(parameters: step.parameters)) }
                continue
            }
            guard operandIDs.allSatisfy({ operands[$0] != nil }) else { continue }
            var renamed: [UUID: UUID] = [:]
            for entryID in operandIDs {
                if let existing = references[entryID] { renamed[entryID] = existing.id; continue }
                let operand = operands[entryID]!
                let reference = RecipeReference(name: operand.name, spectrum: operand.spectrum)
                references[entryID] = reference
                order.append(entryID)
                renamed[entryID] = reference.id
            }
            kept.append(ProcessingStep(parameters: step.parameters.replacingOperands(renamed)))
        }
        return (kept, order.compactMap { references[$0] }, history.count - kept.count)
    }
}

private extension String {
    func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}

extension Project {
    /// Makes sure every reference `recipe` carries is an entry of this project, so
    /// recipe steps appended to entries' histories ("subtract KBr blank") replay
    /// like any other arithmetic. Each reference becomes a hidden entry in a
    /// "Recipe references" folder, recorded as imported from a CSV of its data
    /// (kept as the original), with the recipe name and the data fingerprint in the
    /// file's metadata.
    ///
    /// An entry is reused only when its data has the same fingerprint, so applying
    /// one recipe version after another that changed a reference's data never
    /// replays against the other version's data. A reference whose id is already
    /// taken by different data is filed under a new id.
    ///
    /// Returns, for every reference, the entry id its steps must use: the
    /// reference's own id unless it had to be filed under a new one. Pass the
    /// steps through ``ProcessingParameters/replacingOperands(_:)`` with it.
    @discardableResult
    public mutating func addReferences(of recipe: Recipe, date: Date = Date()) -> [UUID: UUID] {
        var entryIDs: [UUID: UUID] = [:]
        for reference in recipe.references {
            let fingerprint = reference.fingerprint
            if let existing = entries.first(where: { $0.id == reference.id }), referenceFingerprint(of: existing) == fingerprint {
                entryIDs[reference.id] = existing.id
            } else if let match = entries.first(where: { referenceFingerprint(of: $0) == fingerprint }) {
                entryIDs[reference.id] = match.id
            } else {
                let id = entries.contains { $0.id == reference.id } ? UUID() : reference.id
                fileReference(reference, as: id, recipeName: recipe.name, fingerprint: fingerprint, date: date)
                entryIDs[reference.id] = id
            }
        }
        return entryIDs
    }

    /// The fingerprint recorded for an entry filed by ``addReferences(of:date:)``,
    /// or nil for any other entry and for one whose data no longer match it: an
    /// entry someone has since processed would hand steps its processed data, not
    /// the recipe's.
    /// Whether `entry` is a reference ``addReferences(of:date:)`` filed for a recipe
    /// (a blank or solvent), processed since or not.
    public func isFiledRecipeReference(_ entry: SpectrumEntry) -> Bool {
        guard case let .imported(sourceFileID) = entry.origin else { return false }
        return sourceFiles.first(where: { $0.id == sourceFileID })?.decoderVersion == "recipe-reference"
    }

    private func referenceFingerprint(of entry: SpectrumEntry) -> String? {
        guard entry.history.isEmpty, case let .imported(sourceFileID) = entry.origin,
              let source = sourceFiles.first(where: { $0.id == sourceFileID }),
              source.decoderVersion == "recipe-reference" else { return nil }
        return source.metadata["Fingerprint"]
    }

    private mutating func fileReference(_ reference: RecipeReference, as id: UUID, recipeName: String, fingerprint: String, date: Date) {
        let folderName = "Recipe references"
        let folder = folders.first { $0.name == folderName && $0.parentID == nil } ?? {
            let folder = ProjectFolder(name: folderName)
            folders.append(folder)
            return folder
        }()
        let options = SpectrumTableExport.Options(format: .csv)
        let text = SpectrumTableExport.files(for: [reference.spectrum], options: options, baseName: reference.name).first?.text ?? ""
        let bytes = Data(text.utf8)
        let source = SourceFile(
            fileName: "\(ExportFileName.sanitized(reference.name, fallback: "Reference")).csv",
            format: .csv,
            importDate: date,
            decoderVersion: "recipe-reference",
            byteCount: bytes.count,
            metadata: ["Recipe": recipeName, "Recipe reference": reference.name, "Fingerprint": fingerprint]
        )
        sourceFiles.append(source)
        originals[source.id] = bytes
        // A fresh spectrum id: a reference captured from a spectrum of this project
        // carries that spectrum's id, and two entries must never share one.
        let data = reference.spectrum
        guard let spectrum = try? Spectrum(
            name: reference.name, xValues: data.xValues, yValues: data.yValues, xUnit: data.xUnit, yUnit: data.yUnit
        ) else { return }
        entries.append(SpectrumEntry(
            id: id, spectrum: spectrum, origin: .imported(sourceFileID: source.id),
            folderID: folder.id, color: .series(entries.count), isVisible: false
        ))
    }
}

extension ProcessingParameters {
    /// The same settings with arithmetic operands and an Align reference renamed by `ids` (ids not in
    /// `ids` stay as they are), for steps appended after
    /// ``Project/addReferences(of:date:)`` filed a reference under another id.
    public func replacingOperands(_ ids: [UUID: UUID]) -> ProcessingParameters {
        switch self {
        case var .arithmetic(parameters):
            parameters.operandEntryIDs = parameters.operandEntryIDs.map { ids[$0] ?? $0 }
            return .arithmetic(parameters)
        case var .align(parameters):
            parameters.referenceEntryID = parameters.referenceEntryID.map { ids[$0] ?? $0 }
            return .align(parameters)
        case var .referenceCorrection(parameters):
            parameters.referenceEntryID = ids[parameters.referenceEntryID] ?? parameters.referenceEntryID
            parameters.darkEntryID = parameters.darkEntryID.map { ids[$0] ?? $0 }
            return .referenceCorrection(parameters)
        case var .msc(parameters):
            parameters.referenceEntryIDs = parameters.referenceEntryIDs.map { ids[$0] ?? $0 }
            return .msc(parameters)
        case var .resample(parameters):
            parameters.referenceEntryID = parameters.referenceEntryID.map { ids[$0] ?? $0 }
            return .resample(parameters)
        case var .merge(parameters):
            parameters.operandEntryIDs = parameters.operandEntryIDs.map { ids[$0] ?? $0 }
            return .merge(parameters)
        case var .sensitivityCorrection(parameters):
            parameters.referenceEntryID = ids[parameters.referenceEntryID] ?? parameters.referenceEntryID
            return .sensitivityCorrection(parameters)
        default:
            return self
        }
    }
}
