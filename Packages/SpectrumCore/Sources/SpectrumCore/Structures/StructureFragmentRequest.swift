import Foundation

/// A functional-group query diagram, not a candidate molecule. The SMARTS is
/// drawn as a query graph, retaining its atom/bond constraints. Its one highlight
/// covers that graph; the resulting indices describe the drawing, not a match in
/// a sample. Confidence belongs to the spectral rule result, not this picture.
public struct StructureFragmentRequest: Sendable, Hashable {
    public var smarts: String
    public var color: RGBAColor
    public var width: Int
    public var height: Int
    public var transparentBackground: Bool

    public init(smarts: String, color: RGBAColor, width: Int = 300, height: Int = 200, transparentBackground: Bool = true) {
        self.smarts = smarts
        self.color = color
        self.width = width
        self.height = height
        self.transparentBackground = transparentBackground
    }

    public func validate() throws {
        guard width > 0, height > 0 else {
            throw StructureDrawingError.invalidSize(width: width, height: height)
        }
        guard !smarts.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StructureDrawingError.invalidSMARTS(smarts)
        }
    }
}

extension StructureDrawer {
    /// Existing drawers that only support molecules fail explicitly. In particular,
    /// never route SMARTS through a SMILES parser as a fallback.
    public func drawFragment(_ request: StructureFragmentRequest) throws -> StructureDrawing {
        try request.validate()
        throw StructureDrawingError.drawingFailed
    }
}
