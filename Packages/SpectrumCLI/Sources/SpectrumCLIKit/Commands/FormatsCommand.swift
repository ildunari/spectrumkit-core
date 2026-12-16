import ArgumentParser
import Foundation
import SpectrumCore

/// `spectrumkit formats`: what this build can read, run and write, for scripts that
/// need to check before calling.
struct FormatsCommand: ContextCommand {
    static let configuration = CommandConfiguration(
        commandName: "formats",
        abstract: "List the file readers, processing steps and export formats this build supports."
    )

    @OptionGroup var output: OutputOptions

    struct Reader: Encodable {
        var name: String
        var title: String
        var coreReader: String?
        var sourceFormats: [String]
        var extensions: [String]
        var decoderVersion: String
    }

    struct Step: Encodable {
        var kind: String
        var command: String
        var abstract: String
    }

    struct Capabilities: Encodable {
        var version: String
        var readers: [Reader]
        var processingSteps: [Step]
        var dataExports: [String]
        var figureExports: [String]
        var projectFormatVersion: Int
        var spectraDocumentVersion: Int
    }

    static func capabilities() -> Capabilities {
        Capabilities(
            version: SpectrumKitCommand.version,
            readers: CLIImporter.allCases.map {
                Reader(
                    name: $0.rawValue, title: $0.title, coreReader: $0.coreReader,
                    sourceFormats: $0.sourceFormats.map(\.rawValue), extensions: $0.fileExtensions,
                    decoderVersion: $0.decoderVersion
                )
            },
            processingSteps: ProcessCommand.stepCommands.map {
                Step(
                    kind: $0.kind.rawValue,
                    command: "process " + ($0.configuration.commandName ?? ""),
                    abstract: $0.configuration.abstract
                )
            },
            dataExports: ["json", "csv", "tsv", "jcamp", "xlsx"],
            figureExports: FigureOutputFormat.available.map(\.rawValue),
            projectFormatVersion: Project.currentFormatVersion,
            spectraDocumentVersion: SpectraDocument.currentVersion
        )
    }

    func execute(in context: CLIContext) throws {
        let capabilities = Self.capabilities()
        try output.emit(capabilities, tables: [
            TextTable(
                title: "Readers",
                header: ["Name", "Format", "Extensions"],
                numericColumns: [], rows: capabilities.readers.map { [$0.name, $0.title, $0.extensions.joined(separator: " ")] }
            ),
            TextTable(
                title: "Processing steps",
                header: ["Command", "Kind"],
                numericColumns: [], rows: capabilities.processingSteps.map { [$0.command, $0.kind] }
            ),
        ], in: context)
    }
}
