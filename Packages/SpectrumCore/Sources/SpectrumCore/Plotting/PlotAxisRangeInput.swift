import Foundation

/// The four fields of View > Set Axis Ranges…: x from and to, and y from and to, as
/// typed, in the plot's display units. ``request(dataX:)`` checks and reads them.
///
/// - x is required and may be typed in either order ("1800" to "1500" cm⁻¹ reads as
///   1500…1800), since FTIR people name a window from high to low wavenumber.
/// - y may be left blank (both fields): the plot then fits y to the data in the x
///   window. One blank y field is an error, as is a y range of zero height.
/// - Numbers use "." as the decimal mark; a lone "," also works as one ("0,5"),
///   except before exactly three digits, where it groups thousands ("1,800").
///   Spaces, thin spaces, "_" and a leading "+" are ignored, "−" is a minus sign,
///   and "1e-3" style exponents are read (commas count in the part before the "e"
///   only, so "1,800e3" is 1.8e6).
public struct PlotAxisRangeInput: Sendable, Hashable {
    public var xFrom: String
    public var xTo: String
    public var yFrom: String
    public var yTo: String

    public enum Field: String, Sendable, Hashable, CaseIterable {
        case xFrom, xTo, yFrom, yTo
    }

    /// Why the typed values cannot be applied.
    public enum Problem: Error, Sendable, Hashable {
        /// A field holds something that is not a number.
        case notANumber(Field)
        /// An x field is empty.
        case missingX(Field)
        /// Only one of the y fields is filled in.
        case incompleteY
        /// Both x values are the same.
        case emptyX
        /// Both y values are the same.
        case emptyY
        /// The x window misses every spectrum's data.
        case outsideData(ClosedRange<Double>)
        /// The x window, clipped to the data, is narrower than the plot zooms
        /// (the associated value is the smallest width allowed).
        case tooNarrowX(Double)

        /// A sentence for the sheet, naming the field.
        public var message: String {
            switch self {
            case .notANumber(let field): "“\(field.title)” is not a number."
            case .missingX(let field): "Enter an x value in “\(field.title)”."
            case .incompleteY: "Enter both y values, or leave both empty to fit y to the data."
            case .emptyX: "The x values must differ."
            case .emptyY: "The y values must differ."
            case .tooNarrowX(let minimum):
                "The x range must be at least \(PlotAxisRangeInput.format(minimum, span: minimum)) wide, the closest the plot zooms."
            case .outsideData(let data):
                "No data lies in that x range. The data runs from \(PlotAxisRangeInput.format(data.lowerBound, span: data.upperBound - data.lowerBound)) to \(PlotAxisRangeInput.format(data.upperBound, span: data.upperBound - data.lowerBound))."
            }
        }

        /// The field to put the focus back in.
        public var field: Field? {
            switch self {
            case .notANumber(let field), .missingX(let field): field
            case .incompleteY, .emptyY: .yFrom
            case .emptyX, .outsideData, .tooNarrowX: .xFrom
            }
        }
    }

    /// What to show: an x window, and a y range or nil to fit y to the data there.
    public struct Request: Sendable, Hashable {
        public var x: ClosedRange<Double>
        public var y: ClosedRange<Double>?

        public init(x: ClosedRange<Double>, y: ClosedRange<Double>?) {
            self.x = x
            self.y = y
        }
    }

    public init(xFrom: String = "", xTo: String = "", yFrom: String = "", yTo: String = "") {
        self.xFrom = xFrom
        self.xTo = xTo
        self.yFrom = yFrom
        self.yTo = yTo
    }

    /// The fields filled in from a view: x in the order the axis reads left to right
    /// (high to low on a reversed wavenumber axis), y from low to high. Digits follow
    /// each span, so a zoomed window keeps the decimals that tell its ends apart.
    public init(viewport: PlotViewport, xDescending: Bool) {
        let xSpan = viewport.xSpan, ySpan = viewport.ySpan
        let left = xDescending ? viewport.x.upperBound : viewport.x.lowerBound
        let right = xDescending ? viewport.x.lowerBound : viewport.x.upperBound
        self.init(
            xFrom: Self.format(left, span: xSpan), xTo: Self.format(right, span: xSpan),
            yFrom: Self.format(viewport.y.lowerBound, span: ySpan), yTo: Self.format(viewport.y.upperBound, span: ySpan)
        )
    }

    /// Reads the fields. `dataX` is the union of the plotted spectra's x ranges; an x
    /// window that misses it entirely is refused. A window that only overlaps it is
    /// accepted, and the plot clamps it to the data as it does any zoom.
    /// `traceXRanges`, each plotted spectrum's own x range, refuses a window that
    /// falls in a gap between spectra that do not overlap (it would show an empty
    /// plot), with the same message. `minimumXSpan` refuses a window that, clipped
    /// to `dataX`, is narrower than the plot can zoom, rather than letting the plot
    /// widen it silently.
    public func request(
        dataX: ClosedRange<Double>? = nil,
        traceXRanges: [ClosedRange<Double>] = [],
        minimumXSpan: Double? = nil
    ) -> Result<Request, Problem> {
        var values: [Field: Double] = [:]
        for field in Field.allCases {
            let text = self[field].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            guard let number = Self.number(from: text) else { return .failure(.notANumber(field)) }
            values[field] = number
        }
        guard let a = values[.xFrom] else { return .failure(.missingX(.xFrom)) }
        guard let b = values[.xTo] else { return .failure(.missingX(.xTo)) }
        guard a != b else { return .failure(.emptyX) }
        let x = min(a, b)...max(a, b)
        if let dataX, !Self.overlaps(x, dataX) { return .failure(.outsideData(dataX)) }
        if let dataX, !traceXRanges.isEmpty, !traceXRanges.contains(where: { Self.overlaps(x, $0) }) {
            return .failure(.outsideData(dataX))
        }
        if let minimumXSpan, minimumXSpan > 0 {
            let clipped = dataX.map { min(x.upperBound, $0.upperBound) - max(x.lowerBound, $0.lowerBound) } ?? (x.upperBound - x.lowerBound)
            if clipped < minimumXSpan { return .failure(.tooNarrowX(minimumXSpan)) }
        }
        switch (values[.yFrom], values[.yTo]) {
        case (nil, nil):
            return .success(Request(x: x, y: nil))
        case let (low?, high?):
            guard low != high else { return .failure(.emptyY) }
            return .success(Request(x: x, y: min(low, high)...max(low, high)))
        default:
            return .failure(.incompleteY)
        }
    }

    /// Whether `window` shares more than a single point with `data` (any point of a
    /// one-point data range).
    static func overlaps(_ window: ClosedRange<Double>, _ data: ClosedRange<Double>) -> Bool {
        guard data.upperBound > data.lowerBound else { return window.contains(data.lowerBound) }
        return window.upperBound > data.lowerBound && window.lowerBound < data.upperBound
    }

    public subscript(field: Field) -> String {
        get {
            switch field {
            case .xFrom: xFrom
            case .xTo: xTo
            case .yFrom: yFrom
            case .yTo: yTo
            }
        }
        set {
            switch field {
            case .xFrom: xFrom = newValue
            case .xTo: xTo = newValue
            case .yFrom: yFrom = newValue
            case .yTo: yTo = newValue
            }
        }
    }

    /// A typed number, or nil when the text is not one (see the type's notes).
    public static func number(from text: String) -> Double? {
        var cleaned = ""
        for character in text {
            switch character {
            case " ", "\u{2009}", "\u{202F}", "\u{00A0}", "_", "\t": continue
            case "\u{2212}", "\u{2013}": cleaned.append("-")
            default: cleaned.append(character)
            }
        }
        if cleaned.hasPrefix("+") { cleaned.removeFirst() }
        // Commas belong to the mantissa only, so "1,800e3" groups thousands like "1,800".
        var exponent = ""
        if let mark = cleaned.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            exponent = String(cleaned[mark...])
            cleaned = String(cleaned[..<mark])
            guard !exponent.contains(",") else { return nil }
        }
        let commas = cleaned.filter { $0 == "," }.count
        if commas > 0 {
            if cleaned.contains(".") || commas > 1 || Self.groupsThousands(cleaned) {
                // Thousands separators: "1,800.5", "12,345,678", "1,800".
                guard Self.validGrouping(cleaned) else { return nil }
                cleaned.removeAll { $0 == "," }
            } else {
                // A decimal comma: "0,5".
                cleaned = cleaned.replacingOccurrences(of: ",", with: ".")
            }
        }
        cleaned += exponent
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite else { return nil }
        // `Double` reads "nan", "inf" and hexadecimal; none of them is a typed range end.
        guard cleaned.allSatisfy({ $0.isNumber || "+-.eE".contains($0) }) else { return nil }
        return value
    }

    /// A single comma followed by exactly three digits and nothing else ("1,800").
    private static func groupsThousands(_ text: String) -> Bool {
        guard let comma = text.firstIndex(of: ",") else { return false }
        let after = text[text.index(after: comma)...]
        return after.count == 3 && after.allSatisfy(\.isNumber)
    }

    /// Commas only between groups of three digits in the integer part.
    private static func validGrouping(_ text: String) -> Bool {
        let parts = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2, parts[1].contains(",") { return false }
        let groups = parts[0].split(separator: ",", omittingEmptySubsequences: false)
        guard groups.count > 1 else { return true }
        for group in groups.dropFirst() where group.count != 3 || !group.allSatisfy(\.isNumber) { return false }
        let first = groups[0].drop { $0 == "-" }
        return !first.isEmpty && first.count <= 3 && first.allSatisfy(\.isNumber)
    }

    /// `value` with enough decimals to show a window `span` wide to about a thousandth
    /// of its width, "." as the decimal mark and no grouping; trailing zeros dropped.
    public static func format(_ value: Double, span: Double) -> String {
        let digits: Int
        if span > 0, span.isFinite {
            digits = max(0, min(8, 3 - Int(log10(span).rounded(.down))))
        } else {
            digits = 4
        }
        var text = PlotFigureBuilder.format(value, digits: digits)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }
}

extension PlotAxisRangeInput.Request {
    /// The view to go to: x clipped to `dataX` (typing past the data's end does not
    /// shift the window, as a pan against the edge would), and y as typed, or
    /// `fitY` of the clipped x window with the plot's usual 5 % padding. When nothing
    /// is drawn there (`fitY` returns nil), y stays `currentY`.
    public func viewport(
        dataX: ClosedRange<Double>,
        currentY: ClosedRange<Double>,
        fitY: (ClosedRange<Double>) -> ClosedRange<Double>?
    ) -> PlotViewport {
        let lower = max(x.lowerBound, dataX.lowerBound), upper = min(x.upperBound, dataX.upperBound)
        let window = lower < upper ? lower...upper : x
        if let y { return PlotViewport(x: window, y: y) }
        guard let fitted = fitY(window) else { return PlotViewport(x: window, y: currentY) }
        return .fitting(x: window, y: fitted, yPadding: 0.05)
    }
}

extension PlotAxisRangeInput.Field {
    /// The field's name in the sheet and its messages.
    public var title: String {
        switch self {
        case .xFrom: "x from"
        case .xTo: "x to"
        case .yFrom: "y from"
        case .yTo: "y to"
        }
    }
}
