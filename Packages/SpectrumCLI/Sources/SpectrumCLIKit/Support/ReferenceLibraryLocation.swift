import Foundation

/// Where `spectrumkit library` keeps the user's reference spectra when neither
/// `--library` nor `SPECTRUMKIT_REFERENCES` names a folder: `SpectrumKit/References`
/// next to the recipe library, under the same sandbox-container rule as
/// ``RecipeLibraryLocation`` so the tool and the app share one folder.
enum ReferenceLibraryLocation {
    static let folderName = "References"

    static func defaultURL(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationSupport: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        checksAppContainer: Bool = RecipeLibraryLocation.isMacOS,
        directoryExists: (URL) -> Bool = RecipeLibraryLocation.directoryExists,
        alreadyCopied: (URL) -> Bool = ReferenceLibraryLocation.alreadyCopied(_:),
        copyFolder: (URL, URL) throws -> Void = ReferenceLibraryLocation.copyFolder(_:to:)
    ) -> URL? {
        let plain = applicationSupport?
            .appendingPathComponent(RecipeLibraryLocation.folderName, isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
        if checksAppContainer {
            let container = RecipeLibraryLocation.appContainer(home: home)
            if directoryExists(container) {
                let sandboxed = container.appendingPathComponent("Data/Library/Application Support", isDirectory: true)
                    .appendingPathComponent(RecipeLibraryLocation.folderName, isDirectory: true)
                    .appendingPathComponent(folderName, isDirectory: true)
                // The sandboxed app reads only its container. References this tool
                // kept outside it (before the app's first launch) are copied in
                // once, even if the app has since made its own folder, so the app
                // and the tool share one folder from then on. The original folder
                // is left in place and marked as copied; if the copy fails and the
                // app has no folder yet, the original stays in use. The mark counts
                // only while the app's folder exists, so a reset container is
                // filled again.
                let appHasFolder = directoryExists(sandboxed)
                if let plain, directoryExists(plain), !alreadyCopied(plain) || !appHasFolder {
                    do {
                        try copyFolder(plain, sandboxed)
                    } catch {
                        // A partial copy into a folder the app never used is not
                        // the library yet; keep using the original.
                        if !appHasFolder { return plain }
                    }
                }
                return sandboxed
            }
        }
        return plain
    }

    /// Written into the outside folder once its references are in the container.
    static let copiedMarker = ".copied-into-app"

    static func alreadyCopied(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(copiedMarker).path)
    }

    /// Copies every reference file from `source` into `destination` (created if
    /// needed). A file whose name is already there is skipped, so a reference the
    /// app holds under the same id is kept, then `source` is marked as copied.
    /// If the copy fails into a destination this call created, the files it
    /// copied are removed, and the folder too if nothing else has written there
    /// since, so a half-copied folder is never mistaken for the app's library.
    static func copyFolder(_ source: URL, to destination: URL) throws {
        let files = FileManager.default
        let created = !files.fileExists(atPath: destination.path)
        var copied: [URL] = []
        do {
            try files.createDirectory(at: destination, withIntermediateDirectories: true)
            // One unreadable file does not stop the others; the folder is marked
            // only once every file is in, so a later run retries the rest.
            var firstFailure: (any Error)?
            for name in try files.contentsOfDirectory(atPath: source.path) where name.hasSuffix(".json") {
                let target = destination.appendingPathComponent(name)
                guard !files.fileExists(atPath: target.path) else { continue }
                do {
                    try files.copyItem(at: source.appendingPathComponent(name), to: target)
                    copied.append(target)
                } catch {
                    firstFailure = firstFailure ?? error
                }
            }
            if let firstFailure { throw firstFailure }
            try Data().write(to: source.appendingPathComponent(copiedMarker))
        } catch {
            if created {
                for file in copied { try? files.removeItem(at: file) }
                if (try? files.contentsOfDirectory(atPath: destination.path))?.isEmpty == true {
                    try? files.removeItem(at: destination)
                }
            }
            throw error
        }
    }
}
