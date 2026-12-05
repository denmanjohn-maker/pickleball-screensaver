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
    private let decodeQueue = DispatchQueue(label: "com.pickleball.screensaver.picture-folder", qos: .utility)

    var sourceUnavailable: Bool { loaded && (!hasAccess || files.isEmpty) }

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
        hasAccess = resolved.startAccessingSecurityScopedResource()
        files = []
        if hasAccess {
            statusMessage = "Loading local images…"
            decodeQueue.async { [weak self] in
                let keys: [URLResourceKey] = [.isRegularFileKey]
                let enumerator = FileManager.default.enumerator(
                    at: resolved, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
                )
                let files = enumerator?.compactMap { item -> URL? in
                    guard let url = item as? URL,
                          Self.supportedExtensions.contains(url.pathExtension.lowercased()),
                          (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
                    return url
                }.shuffled() ?? []
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.files = files
                    self.loaded = true
                    self.statusMessage = files.isEmpty
                        ? "The selected folder contains no supported images."
                        : "\(files.count) local image\(files.count == 1 ? "" : "s") ready."
                }
            }
        } else {
            loaded = true
            statusMessage = "Access to the selected photo folder is no longer available."
        }
    }

    deinit {
        if hasAccess { folder.stopAccessingSecurityScopedResource() }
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
                        kCGImageSourceThumbnailMaxPixelSize: PhotosPictureProvider.maxPixelSize,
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
