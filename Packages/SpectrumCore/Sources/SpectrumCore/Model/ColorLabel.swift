import Foundation

/// One of Finder's seven label colors, which a person can give a spectrum to group
/// it at a glance. Stored by name in `project.json`; never rename a case.
public enum ColorLabel: String, Sendable, Hashable, CaseIterable, Codable, Identifiable {
    case red, orange, yellow, green, blue, purple, gray

    public var id: String { rawValue }

    /// The color's name as menus and search use it ("Red").
    public var title: String {
        switch self {
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .purple: "Purple"
        case .gray: "Gray"
        }
    }
}

extension Project {
    /// Gives the entries with `ids` the color `label`, or none. Returns whether
    /// anything changed.
    @discardableResult
    public mutating func setColorLabel(_ label: ColorLabel?, on ids: Set<UUID>) -> Bool {
        var changed = false
        for index in entries.indices where ids.contains(entries[index].id) && entries[index].colorLabel != label {
            entries[index].colorLabel = label
            changed = true
        }
        return changed
    }
}
