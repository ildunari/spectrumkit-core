import Foundation

/// Filing spectra in the sidebar's folders: move, new folder from a selection,
/// rename. Folders nest at most two levels (docs/design/components.md).
extension Project {
    /// Moves the entries with `ids` into the folder `folderID`, or to the top level
    /// when nil. Does nothing for a folder the project does not have. Returns
    /// whether any entry moved.
    @discardableResult
    public mutating func moveEntries(_ ids: Set<UUID>, toFolder folderID: UUID?) -> Bool {
        if let folderID, !folders.contains(where: { $0.id == folderID }) { return false }
        var changed = false
        for index in entries.indices where ids.contains(entries[index].id) && entries[index].folderID != folderID {
            entries[index].folderID = folderID
            changed = true
        }
        return changed
    }

    /// Makes a folder holding the entries with `ids`, as Finder's New Folder with
    /// Selection does. It goes where they are: inside their folder when they share a
    /// top-level one, beside it when they share a subfolder (two levels at most),
    /// else at the top level. Named "New Folder" ("New Folder 2", ... when taken).
    @discardableResult
    public mutating func addFolder(id: UUID = UUID(), containing ids: Set<UUID>) -> ProjectFolder {
        let folder = ProjectFolder(id: id, name: newFolderName(), parentID: parentForNewFolder(containing: ids))
        folders.append(folder)
        moveEntries(ids, toFolder: folder.id)
        return folder
    }

    /// Renames the folder with `id`. Blank names are ignored and spaces trimmed.
    /// Returns whether the name changed.
    @discardableResult
    public mutating func renameFolder(_ id: UUID, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = folders.firstIndex(where: { $0.id == id }),
              folders[index].name != trimmed else { return false }
        folders[index].name = trimmed
        return true
    }

    func newFolderName() -> String {
        let names = Set(folders.map(\.name))
        let base = "New Folder"
        guard names.contains(base) else { return base }
        var number = 2
        while names.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    func parentForNewFolder(containing ids: Set<UUID>) -> UUID? {
        let shared = Set(entries.filter { ids.contains($0.id) }.map(\.folderID))
        guard shared.count == 1, let folderID = shared.first ?? nil,
              let folder = folders.first(where: { $0.id == folderID }) else { return nil }
        return folder.parentID ?? folder.id
    }
}
