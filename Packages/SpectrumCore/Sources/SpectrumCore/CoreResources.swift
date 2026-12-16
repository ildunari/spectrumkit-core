import Foundation
#if os(macOS)
import Darwin
#endif

/// Finds SpectrumCore's resource folder (the band-rule catalog and the bundled
/// reference spectra).
///
/// Usually that is `Bundle.module`. The one exception is the `spectrumkit`
/// command-line tool that release builds embed at
/// `SpectrumKit.app/Contents/Helpers/spectrumkit` (docs/cli.md). SwiftPM's
/// `Bundle.module` looks for the resources next to the executable and then in the
/// build folder, which does not exist on the person's Mac. Inside the app the
/// resources already sit in `Contents/Resources`, so the tool uses the app's copy
/// instead of carrying a second one. The tool is usually started through a link in
/// `/usr/local/bin`, so the executable's path is followed through links first.
enum CoreResources {
    static let bundleName = "SpectrumCore_SpectrumCore.bundle"

    static var bundle: Bundle {
        if let executable = currentExecutableURL(),
           let url = appResourceBundleURL(forHelperExecutable: executable),
           let bundle = Bundle(url: url) {
            return bundle
        }
        return Bundle.module
    }

    /// For an executable at `<App>.app/Contents/Helpers/<tool>` (after resolving
    /// links), the app's `Contents/Resources/SpectrumCore_SpectrumCore.bundle`
    /// when that folder exists; otherwise nil.
    static func appResourceBundleURL(
        forHelperExecutable executable: URL,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL? {
        let helpers = executable.resolvingSymlinksInPath().deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        guard helpers.lastPathComponent == "Helpers",
              contents.lastPathComponent == "Contents",
              contents.deletingLastPathComponent().pathExtension == "app" else { return nil }
        let candidate = contents
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent(bundleName, isDirectory: true)
        return exists(candidate) ? candidate : nil
    }

    /// The running executable's path as the kernel started it (a link stays a link
    /// here; `appResourceBundleURL` resolves it). Only macOS embeds the tool in an
    /// app, so other systems always use `Bundle.module`.
    private static func currentExecutableURL() -> URL? {
        #if os(macOS)
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        guard size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return URL(fileURLWithPath: path)
        #else
        return nil
        #endif
    }
}
