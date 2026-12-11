import Foundation
import ImageIO

final class FolderPictureProvider: PictureProviding {
    private static let supportedExtensions = Set(["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "gif"])

    private(set) var ready: CGImage?
    private(set) var statusMessage: String
    private var files: [URL]
    private var nextIndex = 0
    private var inFlight = false
    private var loaded = false
    private let folder: URL
    private let hasAccess: Bool
    private let securityScoped: Bool
    private let decodeQueue = DispatchQueue(label: "com.pickleball.screensaver.picture-folder", qos: .utility)

    var sourceUnavailable: Bool { loaded && (!hasAccess || files.isEmpty) }

    /// A folder the user chose in Options, reopened from its security-scoped bookmark.
    init?(bookmark: Data) {
        var stale = false
        guard let resolved = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ), resolved.hasDirectoryPath else {
            statusMessage = "The selected photo folder is unavailable."
            return nil
        }
        folder = resolved
        securityScoped = true
        hasAccess = resolved.startAccessingSecurityScopedResource()
        files = []
        if hasAccess {
            statusMessage = "Loading local images…"
            loadFiles(emptyMessage: "The selected folder contains no supported images.") {
                let keys: [URLResourceKey] = [.isRegularFileKey]
                let enumerator = FileManager.default.enumerator(
                    at: resolved, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
                )
                return enumerator?.compactMap { item -> URL? in
                    guard let url = item as? URL,
                          Self.supportedExtensions.contains(url.pathExtension.lowercased()),
                          Self.isRegularFile(url) else { return nil }
                    return url
                } ?? []
            }
        } else {
            loaded = true
            statusMessage = "Access to the selected photo folder is no longer available."
        }
    }

    /// A directory this process can already read, limited to the named files.
    /// Used for the Pickleball Photos helper's export folder.
    init(directory: URL, allowedFiles: [String]) {
        folder = directory
        securityScoped = false
        hasAccess = true
        files = []
        statusMessage = "Loading Photos album images…"
        loadFiles(emptyMessage: "The Photos album has no exported images yet.") {
            allowedFiles.compactMap { name -> URL? in
                guard PhotosBridge.isSafeFileName(name) else { return nil }
                let url = directory.appendingPathComponent(name, isDirectory: false)
                return Self.isRegularFile(url) ? url : nil
            }
        }
    }

    deinit {
        if securityScoped && hasAccess { folder.stopAccessingSecurityScopedResource() }
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    private func loadFiles(emptyMessage: String, _ list: @escaping () -> [URL]) {
        decodeQueue.async { [weak self] in
            let files = list().shuffled()
            DispatchQueue.main.async {
                guard let self else { return }
                self.files = files
                self.loaded = true
                self.statusMessage = files.isEmpty
                    ? emptyMessage
                    : "\(files.count) local image\(files.count == 1 ? "" : "s") ready."
            }
        }
    }

    func takeNext() -> CGImage? {
        defer { ready = nil }
        return ready
    }

    func updateIfNeeded() {
        guard ready == nil, !inFlight, hasAccess, !files.isEmpty else { return }
        inFlight = true
        let url = files[nextIndex]
        nextIndex = (nextIndex + 1) % files.count
        decodeQueue.async { [weak self] in
            let image: CGImage?
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
                image = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: PhotosBridge.maxPixelSize,
                        kCGImageSourceShouldCacheImmediately: true,
                    ] as CFDictionary
                )
            } else {
                image = nil
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlight = false
                if let image {
                    self.ready = image
                } else {
                    self.removeFailedFile(url)
                    self.statusMessage = "Could not decode \(url.lastPathComponent)."
                }
            }
        }

    }

    private func removeFailedFile(_ url: URL) {
        files.removeAll { $0 == url }
        nextIndex = files.isEmpty ? 0 : nextIndex % files.count
    }
}

/// Photos album images exported by the Pickleball Photos helper. Re-reads the
/// manifest at most once a minute and switches to the new set when the helper
/// re-syncs. It never reports itself unavailable, so an album chosen later
/// (or after a helper restart) still appears without reopening Options. When
/// the album goes away or changes, it asks the view to drop photos already shown.
final class HelperPictureProvider: PictureProviding {
    static let manifestPollInterval: TimeInterval = 60

    let sourceUnavailable = false
    private let directory: URL
    private let pollInterval: TimeInterval
    private var generation: Int?
    private var albumIdentifier: String?
    private var inner: FolderPictureProvider?
    private var nextManifestCheck: TimeInterval = 0
    private var clearRequested = false

    /// Set while this provider holds a security-scoped grant to `directory`.
    private let scoped: Bool

    /// A directory this process can already read: tests, and the pre-2.9
    /// export inside the screensaver host's container.
    init(directory: URL,
         pollInterval: TimeInterval = HelperPictureProvider.manifestPollInterval) {
        self.directory = directory
        self.pollInterval = pollInterval
        scoped = false
    }

    /// The export folder the user chose in Options, reopened from its
    /// security-scoped bookmark. Nil if the bookmark no longer resolves.
    init?(bookmark: Data,
          pollInterval: TimeInterval = HelperPictureProvider.manifestPollInterval) {
        guard let url = Self.resolve(bookmark: bookmark) else { return nil }
        directory = url
        self.pollInterval = pollInterval
        scoped = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if scoped { directory.stopAccessingSecurityScopedResource() }
    }

    static func resolve(bookmark: Data) -> URL? {
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ), url.hasDirectoryPath else { return nil }
        return url
    }

    func takeClearRequest() -> Bool {
        defer { clearRequested = false }
        return clearRequested
    }

    func takeNext() -> CGImage? {
        inner?.takeNext()
    }

    func updateIfNeeded() {
        let now = Date().timeIntervalSinceReferenceDate
        if now >= nextManifestCheck {
            nextManifestCheck = now + pollInterval
            reloadManifest()
        }
        inner?.updateIfNeeded()
    }

    private func reloadManifest() {
        guard let manifest = PhotosBridge.loadManifest(from: directory),
              manifest.status == .ok, !manifest.files.isEmpty else {
            // Album removed, emptied, or access revoked: stop showing its photos.
            if inner != nil { clearRequested = true }
            generation = nil
            albumIdentifier = nil
            inner = nil
            return
        }
        guard manifest.generation != generation else { return }
        if inner != nil && manifest.albumIdentifier != albumIdentifier { clearRequested = true }
        generation = manifest.generation
        albumIdentifier = manifest.albumIdentifier
        inner = FolderPictureProvider(directory: directory, allowedFiles: manifest.files)
    }
}
