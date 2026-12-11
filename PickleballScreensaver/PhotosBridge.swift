import AppKit
import Darwin

/// Shared contract between the screensaver and the "Pickleball Photos" menu
/// bar helper. Compiled into both.
///
/// macOS runs a `.saver` inside Apple's sandboxed `legacyScreenSaver` host,
/// and Photos privacy (TCC) checks that host, not this bundle, so the saver
/// can never be granted Photos access itself. The helper is an ordinary app
/// that users can grant access to. It exports resized, metadata-free JPEGs of
/// the chosen album into `~/Pictures/Pickleball Photos`, writing
/// `manifest.json` last, after every listed image is in place.
///
/// `~/Pictures` isn't a protected folder, so the helper needs only Photos
/// access. The sandboxed saver can't read it on its own: the user chooses the
/// folder once in Options, and the saver keeps a security-scoped bookmark,
/// like the Local photo folder source. (Writing into the host's container
/// instead needs Full Disk Access: macOS doesn't offer its "access data from
/// other apps" prompt for that Apple app's container.)
enum PhotosBridge {
    static let helperBundleIdentifier = "com.pickleball.screensaver.photos-helper"
    static let helperAppName = "Pickleball Photos"
    static let helperInstallPath = "/Applications/Pickleball Photos.app"
    static let hostContainerIdentifier = "com.apple.ScreenSaver.Engine.legacyScreenSaver"
    static let manifestFileName = "manifest.json"
    /// Longest edge of exported and decoded images.
    static let maxPixelSize = 2048
    /// Most recent album images exported, so a huge album can't fill the disk.
    static let maxPhotos = 500

    /// The user's real home folder. Inside the sandboxed host,
    /// `NSHomeDirectory()` points into the container instead, so ask the
    /// password database. That gives the same path in the helper, the host and System Settings.
    static var realHomeDirectory: URL {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// The folder the helper exports to and the user chooses in Options.
    static func exportDirectory(home: URL = realHomeDirectory) -> URL {
        home.appendingPathComponent("Pictures", isDirectory: true)
            .appendingPathComponent(helperAppName, isDirectory: true)
    }

    /// Where helpers before 2.9 exported: inside the screensaver host's
    /// container, which the saver can read without a bookmark. Read only, as
    /// a fallback until the user chooses the export folder in Options.
    static func legacyBridgeDirectory(home: URL = realHomeDirectory) -> URL {
        home.appendingPathComponent("Library/Containers", isDirectory: true)
            .appendingPathComponent(hostContainerIdentifier, isDirectory: true)
            .appendingPathComponent("Data/Library/Application Support", isDirectory: true)
            .appendingPathComponent(helperAppName, isDirectory: true)
    }

    /// Whether `directory` holds a helper export (a readable manifest).
    static func isExportFolder(_ directory: URL) -> Bool {
        loadManifest(from: directory) != nil
    }

    /// Whether the helper app is installed. The Photos picture source is
    /// offered only when it is. Replaceable so tests can simulate both cases.
    static var isHelperInstalled: () -> Bool = {
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: helperBundleIdentifier) != nil {
            return true
        }
        return FileManager.default.fileExists(atPath: helperInstallPath)
    }

    static func loadManifest(from directory: URL) -> PhotosBridgeManifest? {
        let url = directory.appendingPathComponent(manifestFileName, isDirectory: false)
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
              data.count <= 1_048_576 else { return nil }
        return PhotosBridgeManifest.decode(data)
    }

    /// Whether a file error means macOS refused access (privacy protection or
    /// file permissions), as opposed to a full disk or a missing file.
    static func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == Int(EPERM) || nsError.code == Int(EACCES)
        }
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileWriteNoPermissionError || nsError.code == NSFileReadNoPermissionError {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isPermissionError(underlying)
        }
        return false
    }

    /// Only bare, visible JPEG names the helper could have written. Nothing
    /// in the manifest can point the saver outside the bridge folder.
    static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 128, !name.hasPrefix("."),
              !name.contains("/"), !name.contains("\\"), !name.contains(":") else { return false }
        return name.lowercased().hasSuffix(".jpg")
    }
}

struct PhotosBridgeManifest: Codable, Equatable {
    static let currentVersion = 1

    enum Status: String, Codable {
        /// The album's images are exported and listed in `files`.
        case ok
        /// The helper has no Photos access.
        case noAccess
        /// No album has been chosen in the helper yet.
        case noAlbum
        /// The chosen album was deleted from Photos.
        case albumMissing
        /// The album has no still images.
        case empty
    }

    var version = Self.currentVersion
    /// Increments on every write so the saver can see that the set changed.
    var generation: Int
    var albumIdentifier: String?
    var albumTitle: String?
    var files: [String]
    var status: Status
    var updatedAt: Date

    static func decode(_ data: Data) -> PhotosBridgeManifest? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var manifest = try? decoder.decode(Self.self, from: data),
              manifest.version == currentVersion else { return nil }
        manifest.files = manifest.files.filter(PhotosBridge.isSafeFileName)
        return manifest
    }

    func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(self)
    }

    /// One line for the screensaver's Options sheet.
    var summary: String {
        let title = albumTitle.map { "“\($0)”" } ?? "the chosen album"
        switch status {
        case .ok:
            return "Showing \(title): \(files.count) photo\(files.count == 1 ? "" : "s"). Change the album from the Pickleball Photos menu bar icon."
        case .noAccess:
            return "Pickleball Photos needs Photos access. Open it from the menu bar and choose Grant Photos Access."
        case .noAlbum:
            return "Choose an album from the Pickleball Photos menu bar icon."
        case .albumMissing:
            return "The chosen album is no longer in Photos. Choose another from the Pickleball Photos menu bar icon."
        case .empty:
            return "\(albumTitle.map { "“\($0)”" } ?? "The chosen album") has no still photos yet."
        }
    }
}
