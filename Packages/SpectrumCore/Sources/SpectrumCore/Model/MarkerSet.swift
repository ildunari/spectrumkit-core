import Foundation

/// A named color group for band assignments, such as "appears with drug".
/// Marker sets belong to the project and the user can rename, recolor or add them.
public struct MarkerSet: Sendable, Hashable, Identifiable, Codable {
    public let id: UUID
    public var name: String
    public var color: ColorReference

    public init(id: UUID = UUID(), name: String, color: ColorReference) {
        self.id = id
        self.name = name
        self.color = color
    }

    /// The three sets every new project starts with (docs/design/DESIGN.md).
    /// Fixed ids, so assignments made by the band rules can refer to them.
    public static let defaults: [MarkerSet] = [
        MarkerSet(
            id: UUID(uuidString: "6F1C2B4E-0001-4C8A-9A51-5E4B0C3D2A10")!,
            name: "Appears with drug",
            color: .asset("MarkerNew")
        ),
        MarkerSet(
            id: UUID(uuidString: "6F1C2B4E-0002-4C8A-9A51-5E4B0C3D2A10")!,
            name: "Unchanged",
            color: .asset("MarkerSame")
        ),
        MarkerSet(
            id: UUID(uuidString: "6F1C2B4E-0003-4C8A-9A51-5E4B0C3D2A10")!,
            name: "Overlaps",
            color: .asset("MarkerClash")
        ),
    ]
}
