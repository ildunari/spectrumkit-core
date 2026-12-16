import ArgumentParser
import Foundation
import SpectrumCore

// The project's chemical structures, drawn next to the band report and the plot:
// the app's Add Structure (pasted SMILES) and the Likely Molecules list's Add
// Structure to Project (a library reference's structure).

/// The structure list `structure add`, `remove` and `list` print.
private func emitStructures(_ project: Project, output: OutputOptions, context: CLIContext) throws {
    let table = TextTable(
        title: "Structures",
        header: ["Name", "SMILES", "Source", "ID"],
        numericColumns: [], rows: project.structures.map { [$0.name, $0.smiles, StructureSourceText.describe($0.source), $0.id.uuidString] }
    )
    try output.emit(project.structures, tables: [table], in: context)
}

enum StructureSourceText {
    static func describe(_ source: StructureEntry.Source) -> String {
        switch source {
        case let .referenceMatch(referenceID): "reference \(referenceID.uuidString)"
        case .pasted: "SMILES"
        case let .molFile(fileName): "MOL file \(fileName)"
        }
    }
}

struct ProjectStructureCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "structure",
        abstract: "List, add and remove the project's chemical structures.",
        subcommands: [ProjectStructureListCommand.self, ProjectStructureAddCommand.self, ProjectStructureRemoveCommand.self]
    )
}

struct ProjectStructureListCommand: ContextCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List the project's structures.")

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        try emitStructures(try ProjectStore.read(context.url(for: project)), output: output, context: context)
    }
}

struct ProjectStructureAddCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Add a structure from SMILES, or a library reference's structure.",
        discussion: """
        --reference adds the structure of a library reference (by id, name or synonym) \
        and records the reference as used by the project, as the app's Add Structure to \
        Project does from the band report's Likely Molecules. `library search --with-project` \
        ranks the candidates. A MOL file needs the app, which reads it with RDKit.
        """
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The structure as SMILES.")
    var smiles: String?

    @Option(help: "A library reference whose structure to add, by id, name or synonym.")
    var reference: String?

    @Option(help: "Name shown with the structure. Default: the reference's name (required with --smiles).")
    var name: String?

    @OptionGroup var library: ReferenceLibraryOptions
    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        guard (smiles == nil) != (reference == nil) else { throw CLIError("Give --smiles or --reference.") }
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let structure: StructureEntry
        if let reference {
            // Two references can share a name or synonym; a structure needs the one meant.
            let (folder, references) = try library.load(in: context)
            let candidates = references.candidates(reference)
            guard let entry = candidates.first else {
                throw CLIError("No reference \"\(reference)\" in the library (\(folder.path)). `spectrumkit library list` shows them.")
            }
            guard candidates.count == 1 else {
                throw CLIError("\"\(reference)\" names \(candidates.count) references (\(candidates.map(\.id).joined(separator: ", "))); give the reference's id.")
            }
            guard let text = entry.smiles, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIError("The reference \(entry.name) has no structure (SMILES) to add.")
            }
            let smiles = try Self.smiles(text)
            let use = ReferenceUse(referenceID: entry.spectrum.id, contentHash: entry.contentHash)
            guard !loaded.structures.contains(where: { $0.source == .referenceMatch(referenceID: use.referenceID) }) else {
                throw CLIError("\(url.lastPathComponent) already has the structure of \(entry.name).")
            }
            structure = StructureEntry(name: try Self.name(name ?? entry.name), smiles: smiles, source: .referenceMatch(referenceID: use.referenceID))
            if !loaded.referencesUsed.contains(use) {
                loaded.referencesUsed.removeAll { $0.referenceID == use.referenceID }
                loaded.referencesUsed.append(use)
            }
        } else {
            guard let name else { throw CLIError("Give the structure a --name.") }
            structure = StructureEntry(name: try Self.name(name), smiles: try Self.smiles(smiles ?? ""), source: .pasted)
        }
        loaded.structures.append(structure)
        try ProjectStore.write(loaded, to: url)
        try emitStructures(loaded, output: output, context: context)
    }

    static func name(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CLIError("The structure's name is empty.") }
        return trimmed
    }

    /// SMILES is one word of printable characters. The app checks the chemistry when
    /// it draws the structure with RDKit; this only catches what cannot be SMILES.
    static func smiles(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.unicodeScalars.allSatisfy({ $0.isASCII && $0.properties.isWhitespace == false && $0.value >= 0x21 && $0.value < 0x7F }) else {
            throw CLIError("\"\(text)\" is not SMILES (one word, no spaces), for example CC(=O)Oc1ccccc1C(=O)O.")
        }
        return trimmed
    }
}

struct ProjectStructureRemoveCommand: ContextCommand {
    static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove a structure from the project.")

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The structure, by name or id.")
    var structure: String

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        var loaded = try ProjectStore.read(url)
        let matches = loaded.structures.filter {
            $0.id.uuidString.caseInsensitiveCompare(structure) == .orderedSame || $0.name.caseInsensitiveCompare(structure) == .orderedSame
        }
        guard let match = matches.first else {
            throw CLIError("\(url.lastPathComponent) has no structure \"\(structure)\". `spectrumkit project structure list` shows them.")
        }
        guard matches.count == 1 else {
            throw CLIError("\"\(structure)\" names \(matches.count) structures; remove one by its id (\(matches.map(\.id.uuidString).joined(separator: ", "))).")
        }
        loaded.structures.removeAll { $0.id == match.id }
        try ProjectStore.write(loaded, to: url)
        try emitStructures(loaded, output: output, context: context)
    }
}
