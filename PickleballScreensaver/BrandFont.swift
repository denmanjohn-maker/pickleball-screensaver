import Cocoa
import CoreText

/// Monoton, the download page's brand typeface, bundled so the clock and team
/// labels match the site. Registered once for this process only; nothing is
/// installed system-wide.
enum BrandFont {
    static let postScriptName = "Monoton-Regular"

    /// Registers the bundled TTF on first use. The extra paths let the offscreen
    /// preview harness (which compiles the view outside the saver bundle) find it.
    private static let registered: Bool = {
        if NSFont(name: postScriptName, size: 12) != nil { return true }
        let candidates: [URL?] = [
            Bundle(for: PickleballScreensaverView.self).url(forResource: postScriptName, withExtension: "ttf"),
            Bundle.main.url(forResource: postScriptName, withExtension: "ttf"),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent("\(postScriptName).ttf"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("PickleballScreensaver/Resources/\(postScriptName).ttf"),
        ]
        for case let url? in candidates where FileManager.default.fileExists(atPath: url.path) {
            // A second saver instance in the same process gets "already
            // registered"; the name lookup below is the real check.
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            if NSFont(name: postScriptName, size: 12) != nil { return true }
        }
        return false
    }()

    /// Monoton at `size`, or nil when the font could not be loaded.
    static func font(_ size: CGFloat) -> NSFont? {
        guard registered else { return nil }
        return NSFont(name: postScriptName, size: size)
    }
}
