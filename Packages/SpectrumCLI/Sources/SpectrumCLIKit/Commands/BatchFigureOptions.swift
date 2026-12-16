import ArgumentParser
import Foundation
import SpectrumCore

/// `recipe run --figures FOLDER`: a figure of every processed spectrum, and one of
/// them all overlaid, written as the run goes.
struct BatchFigureOptions: ParsableArguments {
    @Option(help: ArgumentHelp(
        "Write a figure of every processed spectrum into this folder, with its picked peaks marked, and overlay.svg of them all.",
        discussion: "Files are named for their spectra. A file already there is replaced. With --chunk the figures are written chunk by chunk and there is no overlay.",
        valueName: "folder"
    ))
    var figures: String?

    @Option(name: .customLong("figure-format"), help: "Figure file type: \(FigureOutputFormat.available.map(\.rawValue).joined(separator: ", ")). Default: svg.")
    var figureFormat: FigureOutputFormat?

    func validate() throws {
        if figureFormat != nil && figures == nil { throw ValidationError("--figure-format goes with --figures.") }
    }

    /// The writer for --figures, with its folder made; nil without the option.
    func writer(in context: CLIContext) throws -> BatchFigureWriter? {
        guard let figures else { return nil }
        let format = figureFormat ?? .svg
        if format.isRaster, !FigureRasterizer.isAvailable { throw CLIError(FigureRasterizer.unavailableMessage) }
        let folder = context.url(for: figures)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw CLIError("Cannot make the figures folder \(figures): \(error.localizedDescription)")
        }
        return BatchFigureWriter(folder: folder, format: format)
    }
}

/// Writes a batch's figures. A class so file names stay distinct across chunks.
final class BatchFigureWriter {
    let folder: URL
    let format: FigureOutputFormat
    private var taken: Set<String> = []

    init(folder: URL, format: FigureOutputFormat) {
        self.folder = folder
        self.format = format
    }

    /// A file name (without its extension) for each of `names`, in order. Names
    /// that repeat get a number, and each name given out stays taken.
    func stems(for names: [String]) -> [String] {
        names.map { freeName(BatchFigure.fileStem(for: $0)) }
    }

    /// One figure per result that has a processed spectrum, then, with `overlay`,
    /// one of them all. `stems` names each result's file (``stems(for:)``); without
    /// them the names are given out here, in the results' order.
    func write(_ results: [BatchItemResult], stems: [String]? = nil, overlay: Bool, in context: CLIContext) throws {
        let stems = stems ?? self.stems(for: results.map(\.name))
        var written = 0
        var processed: [Spectrum] = []
        for (result, stem) in zip(results, stems) {
            guard var spectrum = result.processed else { continue }
            spectrum.name = result.name
            processed.append(spectrum)
            guard let scene = BatchFigure.scene([spectrum], peaks: result.peaks, title: result.name) else { continue }
            try save(scene, title: result.name, as: stem)
            written += 1
        }
        if overlay, processed.count > 1, let scene = BatchFigure.scene(processed, size: .doubleColumn) {
            try save(scene, title: "Overlay", as: freeName("overlay"), size: .doubleColumn)
            written += 1
            let leftOut = BatchFigure.leftOutOfOverlay(processed)
            if leftOut > 0 {
                context.warn("The overlay leaves out \(leftOut) spectrum(s) whose units are incompatible with the first one's; each still has its own figure.")
            }
        }
        context.note("Wrote \(written) figure(s) to \(folder.path).")
    }

    private func freeName(_ stem: String) -> String {
        var name = stem
        var number = 2
        while !taken.insert(name.lowercased()).inserted {
            name = "\(stem) (\(number))"
            number += 1
        }
        return name
    }

    private func save(_ scene: FigureScene, title: String, as stem: String, size: FigureSize = .singleColumn) throws {
        let data: Data
        switch format {
        case .svg: data = SVGWriter(palette: .light).data(for: scene, title: title)
        case .pdf: data = PDFWriter(palette: .light).data(for: scene, title: title)
        case .png, .tiff, .jpeg, .bmp:
            data = try FigureRasterizer.data(for: scene, format: format, palette: .light, size: size, transparent: false)
        }
        try FileWriting.write(data, to: folder.appendingPathComponent("\(stem).\(format.fileExtension)"))
    }
}
