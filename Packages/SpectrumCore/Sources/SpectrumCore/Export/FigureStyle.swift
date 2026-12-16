/// The look of an exported figure. Screen matches the window: gray axes, a grid and
/// the system font. Publication is the usual journal look: black axes with ticks
/// pointing into the plot, no grid, black tick labels and Helvetica.
public enum FigureStyle: String, CaseIterable, Sendable, Hashable {
    case screen, publication

    public var title: String { self == .screen ? "Screen" : "Publication" }

    /// Grid lines, when the plot shows them. Publication figures leave them out.
    public var drawsGrid: Bool { self == .screen }

    /// Ticks inside the frame (journal convention) or outside it (screen).
    public var ticksPointInward: Bool { self == .publication }

    /// The frame and tick color: the axis gray on screen, opaque ink (black on a
    /// light figure) for publication.
    public var axisColor: FigureColor { self == .screen ? .axis : .ink }

    public var tickLabelColor: FigureColor { self == .screen ? .secondaryText : .ink }

    public var axisTitleColor: FigureColor { self == .screen ? .text : .ink }

    public var fontFamily: FigureFont.Family { self == .screen ? .system : .helvetica }
}
