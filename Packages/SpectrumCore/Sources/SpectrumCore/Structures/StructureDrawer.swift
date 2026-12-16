import Foundation

/// Draws a 2D chemical structure from SMILES and highlights functional groups
/// on it (D18, docs/design/plot.md#structures).
///
/// SpectrumCore only describes the request and the result, so it stays free of
/// native code and builds on any platform. The RDKit implementation lives in the
/// `RDKitStructures` package, which links the RDKit MinimalLib C library built
/// by `scripts/build-rdkit-xcframework.sh`.
public protocol StructureDrawer: Sendable {
    func draw(_ request: StructureDrawingRequest) throws -> StructureDrawing
    /// Draws the rule's SMARTS query graph, without inventing a complete molecule.
    func drawFragment(_ request: StructureFragmentRequest) throws -> StructureDrawing
    /// Reads an MDL molfile (V2000 or V3000 `.mol` text) and returns its canonical
    /// SMILES, which is what a ``StructureEntry`` stores. Throws
    /// ``StructureDrawingError/invalidMolFile`` when the text is not a molecule.
    func smiles(fromMolBlock molBlock: String) throws -> String
}

/// One functional group to highlight: the atoms matching `smarts` are filled in
/// `color`, under the bond lines.
public struct StructureHighlight: Sendable, Hashable, Codable {
    /// SMARTS pattern naming the group's atoms, as carried by a band rule.
    public var smarts: String
    /// Usually the band's marker color with the highlight opacity applied.
    public var color: RGBAColor

    public init(smarts: String, color: RGBAColor) {
        self.smarts = smarts
        self.color = color
    }
}

public struct StructureDrawingRequest: Sendable, Hashable {
    public var smiles: String
    /// Drawn in order; where two groups share an atom, the later one's color wins.
    public var highlights: [StructureHighlight]
    /// Drawing size in points.
    public var width: Int
    public var height: Int
    /// Leaves the background unpainted so the drawing sits on the window or card.
    public var transparentBackground: Bool

    public init(
        smiles: String,
        highlights: [StructureHighlight] = [],
        width: Int = 300,
        height: Int = 200,
        transparentBackground: Bool = true
    ) {
        self.smiles = smiles
        self.highlights = highlights
        self.width = width
        self.height = height
        self.transparentBackground = transparentBackground
    }
}

public struct StructureDrawing: Sendable, Hashable {
    /// The drawing as an SVG document.
    public var svg: String
    /// For each request highlight, in the same order, every place its SMARTS
    /// matched. Empty when the group is not in the molecule.
    public var matches: [[StructureMatch]]

    public init(svg: String, matches: [[StructureMatch]]) {
        self.svg = svg
        self.matches = matches
    }

    /// Atom indices covered by at least one match of any highlight.
    public var highlightedAtoms: Set<Int> {
        Set(matches.joined().flatMap(\.atoms))
    }
}

/// Atom and bond indices (0-based, in SMILES input order) of one SMARTS match.
public struct StructureMatch: Sendable, Hashable, Codable {
    public var atoms: [Int]
    public var bonds: [Int]

    public init(atoms: [Int], bonds: [Int]) {
        self.atoms = atoms
        self.bonds = bonds
    }
}

public enum StructureDrawingError: Error, Hashable, Sendable {
    case invalidSMILES(String)
    case invalidSMARTS(String)
    case invalidSize(width: Int, height: Int)
    case invalidMolFile
    case drawingFailed
}

extension StructureDrawingRequest {
    /// Checks what can be checked without a chemistry toolkit.
    public func validate() throws {
        guard width > 0, height > 0 else {
            throw StructureDrawingError.invalidSize(width: width, height: height)
        }
        if smiles.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw StructureDrawingError.invalidSMILES(smiles)
        }
        for highlight in highlights
        where highlight.smarts.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw StructureDrawingError.invalidSMARTS(highlight.smarts)
        }
    }
}
