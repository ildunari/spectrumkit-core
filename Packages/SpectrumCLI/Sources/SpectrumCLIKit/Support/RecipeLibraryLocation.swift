import Foundation

/// Where `spectrumkit recipe` finds the recipe library when neither `--library`
/// nor `SPECTRUMKIT_RECIPES` names one.
///
/// The app is sandboxed, so its `RecipeLibrary` writes `Recipes.json` under its
/// container (`~/Library/Containers/<bundle id>/Data/Library/Application Support/
/// SpectrumKit`), not under the user's own Application Support folder, which is
/// what the same API returns to this unsandboxed tool. On macOS the default
/// therefore points into the app's container once the app has run (the container
/// exists), and otherwise at the plain Application Support folder. A library this
/// tool already wrote at the plain location before the container existed stays in
/// use until the container has its own `Recipes.json`, so upgrading does not hide it.
enum RecipeLibraryLocation {
    /// `PRODUCT_BUNDLE_IDENTIFIER` of the app target in project.yml.
    static let appBundleIdentifier = "com.ildunari.SpectrumKit"
    static let folderName = "SpectrumKit"
    static let fileName = "Recipes.json"

    /// The app's sandbox container, which macOS creates on the app's first launch.
    static func appContainer(home: URL) -> URL {
        home.appendingPathComponent("Library/Containers", isDirectory: true)
            .appendingPathComponent(appBundleIdentifier, isDirectory: true)
    }

    /// The default library file. Parameters are injectable so tests can check the
    /// macOS rule on any platform.
    static func defaultURL(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationSupport: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        checksAppContainer: Bool = isMacOS,
        directoryExists: (URL) -> Bool = RecipeLibraryLocation.directoryExists,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL? {
        let plain = applicationSupport?.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent(fileName)
        if checksAppContainer {
            let container = appContainer(home: home)
            if directoryExists(container) {
                let sandboxed = container.appendingPathComponent("Data/Library/Application Support", isDirectory: true)
                    .appendingPathComponent(folderName, isDirectory: true)
                    .appendingPathComponent(fileName)
                if !fileExists(sandboxed), let plain, fileExists(plain) { return plain }
                return sandboxed
            }
        }
        return plain
    }

    static var isMacOS: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    static func directoryExists(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
