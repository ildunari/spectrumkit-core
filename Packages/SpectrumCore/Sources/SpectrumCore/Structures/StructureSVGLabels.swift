import Foundation

/// A group's letter to draw beside its highlighted atoms in a structure drawing.
public struct StructureAtomLabel: Sendable, Hashable {
    /// Which of the request's highlights it names.
    public var highlightIndex: Int
    /// The group's letter on the plot and in the groups card, such as "A".
    public var text: String
    /// The group's marker color, for the tag's ring.
    public var color: RGBAColor

    public init(highlightIndex: Int, text: String, color: RGBAColor) {
        self.highlightIndex = highlightIndex
        self.text = text
        self.color = color
    }
}

/// Adds group letters to an RDKit drawing, each on a small round tag next to the
/// atoms its highlight covers, so the letter on the plot's band, the groups card
/// and the structure name the same group (docs/design/plot.md, Structures).
///
/// RDKit marks every highlighted atom with an `<ellipse cx cy class='atom-N'>`, and
/// every bond with a `<path class='bond-M atom-I atom-J' d='M x,y L x,y'>`. The tag
/// goes at the centre of the group's first match, pushed outward from the middle of
/// the molecule so it sits beside the group rather than on top of other bonds.
public enum StructureSVGLabels {
    /// The tag radius on a drawing with room for it; smaller canvases get a smaller
    /// tag (``radius(canvas:)``) so it does not cover the atoms around it.
    public static let radius = 7.0

    /// 10 % of the canvas's shorter side, between 4.5 and 7 px: 5.8 px on the plot's
    /// 92 × 58 thumbnails, the full 7 px from a 70 px tall drawing up.
    public static func radius(canvas size: (width: Double, height: Double)?) -> Double {
        guard let size else { return radius }
        return min(max(min(size.width, size.height) * 0.1, 4.5), radius)
    }

    public static func apply(
        _ labels: [StructureAtomLabel],
        matches: [[StructureMatch]],
        to svg: String,
        background: String,
        foreground: String
    ) -> String {
        guard !labels.isEmpty, let end = svg.range(of: "</svg>", options: .backwards) else { return svg }
        let atoms = atomCenters(in: svg)
        let center = moleculeCenter(in: svg) ?? average(Array(atoms.values))
        let size = canvasSize(of: svg)
        let radius = radius(canvas: size)
        let letters = labelBoxes(in: svg)
        let bonds = bondSegments(in: svg)
        var tags = ""
        var placed: [(x: Double, y: Double)] = []
        for label in labels {
            guard matches.indices.contains(label.highlightIndex),
                  let match = matches[label.highlightIndex].first else { continue }
            let points = match.atoms.compactMap { atoms[$0] }
            guard let groupCenter = average(points), let center else { continue }
            var dx = groupCenter.x - center.x, dy = groupCenter.y - center.y
            let length = (dx * dx + dy * dy).squareRoot()
            if length < 0.5 { dx = 0; dy = -1 } else { dx /= length; dy /= length }
            // Past the group's own atoms, outward from the molecule's middle first;
            // then turned further round, or a little further out, until the tag
            // clears the atom letters, the bond lines and the tags already placed.
            let reach = points.map { (($0.x - groupCenter.x) * dx + ($0.y - groupCenter.y) * dy) }.max() ?? 0
            var best: (x: Double, y: Double, cost: Double)?
            for (turnIndex, turn) in [0.0, 25, -25, 50, -50, 75, -75, 100, -100, 135, -135, 180].enumerated() {
                let angle = turn * Double.pi / 180
                let ux = dx * cos(angle) - dy * sin(angle), uy = dx * sin(angle) + dy * cos(angle)
                for (stepIndex, extra) in [2.0, 5, 9].enumerated() {
                    let distance = reach + radius + extra
                    var x = groupCenter.x + ux * distance, y = groupCenter.y + uy * distance
                    let free = (x, y)
                    if let size {
                        x = min(max(x, radius + 1), size.width - radius - 1)
                        y = min(max(y, radius + 1), size.height - radius - 1)
                    }
                    var cost = Double(turnIndex) * 0.4 + Double(stepIndex) * 0.3 + hypot(x - free.0, y - free.1) * 0.5
                    for box in letters where circleOverlapsBox(x: x, y: y, radius: radius + 0.5, box: box) { cost += 100 }
                    for other in placed where hypot(other.x - x, other.y - y) < radius * 2 + 1 { cost += 100 }
                    for bond in bonds {
                        let gap = radius + 0.5 - distanceToSegment(x: x, y: y, bond)
                        if gap > 0 { cost += 10 * gap }
                    }
                    if best == nil || cost < best!.cost { best = (x, y, cost) }
                }
            }
            guard let spot = best else { continue }
            placed.append((spot.x, spot.y))
            tags += tag(label, x: spot.x, y: spot.y, radius: radius, background: background, foreground: foreground)
        }
        var result = svg
        result.insert(contentsOf: tags, at: end.lowerBound)
        return result
    }

    private static func tag(_ label: StructureAtomLabel, x: Double, y: Double, radius: Double, background: String, foreground: String) -> String {
        let ring = String(format: "#%02X%02X%02X", Int((min(max(label.color.red, 0), 1) * 255).rounded()),
                          Int((min(max(label.color.green, 0), 1) * 255).rounded()), Int((min(max(label.color.blue, 0), 1) * 255).rounded()))
        let cx = String(format: "%.1f", x), cy = String(format: "%.1f", y)
        // A 10 px bold letter on the full-size tag, scaled with the tag.
        let fontSize = 10 * radius / Self.radius
        let baseline = String(format: "%.1f", y + 0.36 * fontSize)
        let text = label.text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return "<circle class='group-label' cx='\(cx)' cy='\(cy)' r='\(String(format: "%.1f", radius))' style='fill:\(background);stroke:\(ring);stroke-width:\(String(format: "%.2f", 1.5 * radius / Self.radius))px' />\n"
            + "<text class='group-label' x='\(cx)' y='\(baseline)' style='font-size:\(String(format: "%.1f", fontSize))px;font-weight:bold;font-family:sans-serif;text-anchor:middle;fill:\(foreground)' >\(text)</text>\n"
    }

    /// Boxes around RDKit's atom letters (one `<text>` per character, placed at its
    /// baseline): about 0.65 em wide and 0.8 em tall above the baseline.
    static func labelBoxes(in svg: String) -> [(minX: Double, minY: Double, maxX: Double, maxY: Double)] {
        elements(named: "text", in: svg).compactMap { element in
            guard attribute("class", in: element)?.hasPrefix("atom-") == true,
                  let x = attribute("x", in: element).flatMap(Double.init),
                  let y = attribute("y", in: element).flatMap(Double.init) else { return nil }
            let style = attribute("style", in: element) ?? ""
            let size = style.split(separator: ";").first { $0.hasPrefix("font-size:") }
                .flatMap { Double($0.dropFirst(10).replacingOccurrences(of: "px", with: "")) } ?? 8
            let anchor = style.contains("text-anchor:middle") ? 0.5 : style.contains("text-anchor:end") ? 1 : 0
            let width = 0.65 * size
            let left = x - anchor * width
            return (left, y - 0.8 * size, left + width, y + 0.1 * size)
        }
    }

    /// Every bond line as end points, from the `M x,y L x,y` data RDKit writes.
    static func bondSegments(in svg: String) -> [(x1: Double, y1: Double, x2: Double, y2: Double)] {
        var segments: [(Double, Double, Double, Double)] = []
        for element in elements(named: "path", in: svg) where attribute("class", in: element)?.hasPrefix("bond-") == true {
            guard let d = attribute("d", in: element) else { continue }
            var points: [(Double, Double)] = []
            for token in d.split(separator: " ") where token.contains(",") {
                let parts = token.split(separator: ",")
                if parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) { points.append((x, y)) }
            }
            for (a, b) in zip(points, points.dropFirst()) { segments.append((a.0, a.1, b.0, b.1)) }
        }
        return segments.map { (x1: $0.0, y1: $0.1, x2: $0.2, y2: $0.3) }
    }

    static func circleOverlapsBox(x: Double, y: Double, radius: Double, box: (minX: Double, minY: Double, maxX: Double, maxY: Double)) -> Bool {
        let nearestX = min(max(x, box.minX), box.maxX), nearestY = min(max(y, box.minY), box.maxY)
        return hypot(x - nearestX, y - nearestY) < radius
    }

    static func distanceToSegment(x: Double, y: Double, _ s: (x1: Double, y1: Double, x2: Double, y2: Double)) -> Double {
        let vx = s.x2 - s.x1, vy = s.y2 - s.y1
        let lengthSquared = vx * vx + vy * vy
        let t = lengthSquared > 0 ? min(max(((x - s.x1) * vx + (y - s.y1) * vy) / lengthSquared, 0), 1) : 0
        return hypot(x - (s.x1 + t * vx), y - (s.y1 + t * vy))
    }

    /// Highlighted atoms' centres by atom index, from RDKit's highlight ellipses.
    static func atomCenters(in svg: String) -> [Int: (x: Double, y: Double)] {
        var centers: [Int: (x: Double, y: Double)] = [:]
        for element in elements(named: "ellipse", in: svg) {
            guard let cx = attribute("cx", in: element).flatMap(Double.init),
                  let cy = attribute("cy", in: element).flatMap(Double.init),
                  let index = attribute("class", in: element)?.split(separator: " ").first(where: { $0.hasPrefix("atom-") }).flatMap({ Int($0.dropFirst(5)) })
            else { continue }
            centers[index] = (cx, cy)
        }
        return centers
    }

    /// The middle of every bond end point.
    static func moleculeCenter(in svg: String) -> (x: Double, y: Double)? {
        var points: [(x: Double, y: Double)] = []
        for element in elements(named: "path", in: svg) where attribute("class", in: element)?.hasPrefix("bond-") == true {
            guard let d = attribute("d", in: element) else { continue }
            for token in d.split(separator: " ") where token.contains(",") {
                let parts = token.split(separator: ",")
                if parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) { points.append((x, y)) }
            }
        }
        return average(points)
    }

    static func canvasSize(of svg: String) -> (width: Double, height: Double)? {
        guard let root = elements(named: "svg", in: svg).first,
              let width = attribute("width", in: root).flatMap({ Double($0.replacingOccurrences(of: "px", with: "")) }),
              let height = attribute("height", in: root).flatMap({ Double($0.replacingOccurrences(of: "px", with: "")) })
        else { return nil }
        return (width, height)
    }

    private static func average(_ points: [(x: Double, y: Double)]) -> (x: Double, y: Double)? {
        guard !points.isEmpty else { return nil }
        let n = Double(points.count)
        return (points.map(\.x).reduce(0, +) / n, points.map(\.y).reduce(0, +) / n)
    }

    /// The opening tags of every `<name …>` element, as text.
    private static func elements(named name: String, in svg: String) -> [Substring] {
        var result: [Substring] = []
        var search = svg.startIndex..<svg.endIndex
        while let start = svg.range(of: "<\(name) ", range: search) ?? svg.range(of: "<\(name)\n", range: search),
              let close = svg.range(of: ">", range: start.upperBound..<svg.endIndex) {
            result.append(svg[start.lowerBound..<close.upperBound])
            search = close.upperBound..<svg.endIndex
        }
        return result
    }

    /// The value of `name='…'` (or `name="…"`) in an element's opening tag.
    private static func attribute(_ name: String, in element: Substring) -> String? {
        for quote in ["'", "\""] {
            var search = element.startIndex..<element.endIndex
            while let found = element.range(of: "\(name)=\(quote)", range: search) {
                search = found.upperBound..<element.endIndex
                // A whole attribute name: preceded by whitespace, not "rx" inside "cx".
                guard found.lowerBound > element.startIndex,
                      element[element.index(before: found.lowerBound)].isWhitespace else { continue }
                let rest = element[found.upperBound...]
                guard let end = rest.range(of: quote) else { break }
                return String(rest[..<end.lowerBound])
            }
        }
        return nil
    }
}
