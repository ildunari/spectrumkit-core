import Foundation

extension PlotFigureBuilder {
    /// A saved note in the figure's x coordinate unit. The app and CLI resolve
    /// processing and unit conversions before capturing this immutable value.
    public struct TextNote: Sendable, Hashable {
        public var traceIndex: Int
        public var x: Double
        public var text: String

        public init(traceIndex: Int, x: Double, text: String) {
            self.traceIndex = traceIndex
            self.x = x
            self.text = text
        }
    }

    /// Draw notes from the same scene primitives in PNG, PDF and SVG. Geometry is
    /// clipped per panel, so a long note in a stacked plot cannot cover its neighbour.
    /// A string's width: measured when the app gave a ``textMeasure``, else estimated.
    func measured(_ string: String, _ font: FigureFont) -> Double {
        (textMeasure ?? Self.estimatedMeasure)(string, font)
    }

    /// Where a note's label sits: the point on its curve, its panel's frame, its
    /// wrapped lines and its box, in figure points.
    struct TextNotePlacement {
        var point: PlotPoint
        var frame: PlotRect
        var lines: [String]
        var box: PlotRect
    }

    /// Where each shown note's label box is drawn, keyed by its place in
    /// ``textNotes``, in figure points. The app puts its tap and drag handles here,
    /// so they cover the same wrapped, clamped box the figure draws.
    public func textNoteBoxes() -> [Int: PlotRect] {
        guard plotStyle.showsNotes != false else { return [:] }
        var boxes: [Int: PlotRect] = [:]
        for (index, note) in textNotes.enumerated() {
            if let placement = placement(of: note, font: noteFont) { boxes[index] = placement.box }
        }
        return boxes
    }

    func placement(of note: TextNote, font: FigureFont) -> TextNotePlacement? {
        guard traces.indices.contains(note.traceIndex), note.x.isFinite,
              let panel = panels.first(where: { $0.traceIndices.contains(note.traceIndex) }),
              panel.mapping.viewport.x.contains(transform(note.traceIndex).x(note.x)),
              let y = traces[note.traceIndex].value(atX: note.x), y.isFinite else { return nil }
        let point = panel.mapping.viewPoint(transform(note.traceIndex).point(x: note.x, y: y))
        let frame = panel.mapping.frame
        guard frame.contains(point), frame.width > 16, frame.height > font.lineHeight + 10 else { return nil }
        let width = min(240, frame.width - 16)
        let maxLines = max(1, min(6, Int((frame.height - 10) / font.lineHeight)))
        let lines = Self.noteLines(note.text, font: font, width: width, maxLines: maxLines, measure: textMeasure)
        guard !lines.isEmpty else { return nil }
        let boxWidth = min(width, lines.map { measured($0, font) }.max() ?? width) + 12
        let boxHeight = Double(lines.count) * font.lineHeight + 6
        let left = min(max(point.x - boxWidth / 2, frame.minX + 2), frame.maxX - boxWidth - 2)
        var top = point.y - 10 - boxHeight
        if top < frame.minY + 2 { top = point.y + 10 }
        top = min(max(top, frame.minY + 2), frame.maxY - boxHeight - 2)
        return TextNotePlacement(point: point, frame: frame, lines: lines,
                                 box: PlotRect(x: left, y: top, width: boxWidth, height: boxHeight))
    }

    func textNoteElements() -> [FigureElement] {
        // Hidden on the plot (Labels > Show Text Notes off), so left out of the figure too.
        guard plotStyle.showsNotes != false else { return [] }
        var elements: [FigureElement] = []
        let font = noteFont
        for note in textNotes {
            guard let placement = placement(of: note, font: font) else { continue }
            let point = placement.point, box = placement.box
            let trace = traces[note.traceIndex]
            let color: FigureColor = trace.color.map(FigureColor.literal) ?? .series(trace.styleIndex)
            let paint = FigurePaint(color)
            let end = PlotPoint(x: min(max(point.x, box.minX), box.maxX), y: point.y < box.minY ? box.minY : box.maxY)
            var children: [FigureElement] = [
                .stroke(.line(from: point, to: end), paint, FigureStroke(width: 1)),
                .fill(.circle(center: point, radius: 2.5), paint),
                .fill(.roundedRect(box, cornerRadius: 4), FigurePaint(.background, opacity: 0.92)),
                .stroke(.roundedRect(box, cornerRadius: 4), paint, FigureStroke(width: 1)),
            ]
            for (index, line) in placement.lines.enumerated() {
                children.append(.text(FigureText(line, at: PlotPoint(x: box.x + 6, y: box.y + 3 + Double(index) * font.lineHeight), anchor: .topLeading, font: font, paint: FigurePaint(.text))))
            }
            elements.append(.clipped(placement.frame, children))
        }
        return elements
    }

    /// Bounded wrapping for user text, including explicit newlines and long words.
    /// The final line has an ellipsis when there is more text than the panel holds.
    static func noteLines(_ text: String, font: FigureFont, width: Double, maxLines: Int, measure: TextMeasure? = nil) -> [String] {
        let measure = measure ?? estimatedMeasure
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, width > 0, maxLines > 0 else { return [] }
        var lines: [String] = []
        var line = ""
        var truncated = false
        for character in trimmed {
            if character == "\n" || (!line.isEmpty && measure(line + String(character), font) > width) {
                lines.append(line)
                line = ""
                if lines.count == maxLines { truncated = true; break }
            }
            if character != "\n" { line.append(character) }
        }
        if lines.count < maxLines, !line.isEmpty { lines.append(line) }
        if truncated, !lines.isEmpty {
            var last = lines.removeLast()
            while !last.isEmpty, measure(last + "…", font) > width { last.removeLast() }
            lines.append(last + "…")
        }
        return lines
    }
}
