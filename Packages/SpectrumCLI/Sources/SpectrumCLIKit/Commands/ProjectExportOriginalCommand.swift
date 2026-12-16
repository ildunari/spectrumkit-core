import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit project export-original`: the app's Export Original File… from a
/// spectrum's sidebar menu. Writes the file the spectrum was imported from, as the
/// project keeps it, byte for byte.
struct ProjectExportOriginalCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "export-original",
        abstract: "Save a copy of the file a spectrum was imported from, unchanged.",
        discussion: """
        A project keeps each imported file inside its package. This writes that file \
        back out under its original name, or to --output. Give a folder as --output to \
        write into it under the original name, or `-` for standard output. A file \
        already at the original name is kept and the command fails; a file named \
        with --output is replaced. Combined spectra have no original file.
        """
    )

    @Argument(help: "The .spectrumkit project.")
    var project: String

    @Option(help: "The spectrum, by name or id.")
    var entry: String

    @Option(name: .shortAndLong, help: "The file or folder to write to, or `-` for standard output. Default: the original file name in the current folder.")
    var output: String?

    func execute(in context: CLIContext) throws {
        let url = context.url(for: project)
        let loaded = try ProjectStore.read(url)
        let name = url.lastPathComponent
        let target = try ProjectStore.entry(entry, in: loaded, projectName: name)
        guard let original = loaded.originalFile(ofEntry: target.id) else {
            let reason = target.sourceFileID == nil
                ? "it was made in SpectrumKit (for example by a Combine step), not imported from a file"
                : "the project holds no copy of its file"
            throw CLIError("\(name) keeps no original file for \"\(target.name)\": \(reason).")
        }
        if output == "-" {
            context.write(original.bytes)
            return
        }
        // The stored name comes from the project file, so only its last component
        // is used: "../evil.csv" must not leave the output folder.
        let fileName = ExportFileName.original(original.fileName, entryName: target.name)
        let outputURL = output.map(context.url(for:))
        let destination = Self.destination(outputURL, fileName: fileName, workingDirectory: context.workingDirectory)
        // The name came from the project, not the user, so a file already there is
        // one they never named: keep it. A file named with --output is replaced.
        if destination != outputURL, FileManager.default.fileExists(atPath: destination.path) {
            throw CLIError("\(destination.path) already exists. Pass --output to choose where to write, or name that file with --output to replace it.")
        }
        try FileWriting.write(original.bytes, to: destination)
        context.write(destination.path + "\n")
    }

    /// `--output` itself, or the original's name inside it when it is a folder, or
    /// the original's name in the working directory when there is no `--output`.
    static func destination(_ output: URL?, fileName: String, workingDirectory: URL) -> URL {
        guard let output else { return workingDirectory.appendingPathComponent(fileName) }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: output.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return output.appendingPathComponent(fileName)
        }
        return output
    }
}
