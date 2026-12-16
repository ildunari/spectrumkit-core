import ArgumentParser
import Foundation

/// `spectrumkit`: the app's spectroscopy engine (SpectrumCore) from the command line.
/// docs/cli.md has the full guide with examples.
public struct SpectrumKitCommand: ParsableCommand {
    public static let version = "0.1.12"

    public static let configuration = CommandConfiguration(
        commandName: "spectrumkit",
        abstract: "Import, process, analyse, fit and export spectra with SpectrumKit's engine.",
        discussion: """
        Commands read spectrum files (CSV/TSV/text, PerkinElmer .sp, Bruker OPUS, \
        Thermo OMNIC .spa/.spg, Galactic .spc, JCAMP-DX, Renishaw .wdf, \
        Princeton .spe, Andor .sif), SpectrumKit \
        projects (.spectrumkit folders) or the spectra JSON other commands print, so \
        they chain with pipes:

          spectrumkit import sample.csv | spectrumkit process baseline-asls - | spectrumkit peaks - -f table

        Results print as JSON by default; most commands also take -f table, csv, tsv \
        or xlsx (an Excel workbook, written with --output).
        See docs/cli.md for every command with examples.
        """,
        version: version,
        subcommands: [
            ImportCommand.self,
            InfoCommand.self,
            ConvertCommand.self,
            ExportCommand.self,
            ProcessCommand.self,
            PeaksCommand.self,
            IntegrateCommand.self,
            ValueCommand.self,
            ExtractCommand.self,
            FilmThicknessCommand.self,
            ColorizeCommand.self,
            SimilarityCommand.self,
            UnmixCommand.self,
            AlignCommand.self,
            QualityCommand.self,
            FitGroupCommand.self,
            BandsCommand.self,
            FigureCommand.self,
            LibraryCommand.self,
            QuantifyCommand.self,
            PCACommand.self,
            RecipeCommand.self,
            ReplicatesCommand.self,
            SeriesCommand.self,
            ProjectCommand.self,
            FormatsCommand.self,
        ]
    )

    public init() {}
}
