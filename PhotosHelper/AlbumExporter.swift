import AppKit
import CryptoKit
import ImageIO
import OSLog
import Photos
import UniformTypeIdentifiers

/// `log stream --predicate 'subsystem == "com.pickleball.screensaver.photos-helper"'`
enum HelperLog {
    static let folder = Logger(subsystem: PhotosBridge.helperBundleIdentifier, category: "folder")
}

struct PhotosAlbum: Equatable {
    let identifier: String
    let title: String
}

/// Exports the chosen album as resized JPEGs into
/// `~/Pictures/Pickleball Photos` (see `PhotosBridge`). Writing is idempotent: files already there
/// are kept, files that left the album are deleted, and the manifest is
/// written last, atomically, so the saver never lists a file that isn't
/// there yet.
final class AlbumExporter {
    enum Outcome: Equatable {
        case synced(count: Int)
        case noAccess
        case noAlbum
        case albumMissing
        case empty
        /// The export folder refused writes (permissions changed by hand).
        case folderAccessDenied
        case writeFailed(String)
    }

    private let queue = DispatchQueue(label: "com.pickleball.screensaver.photos-helper.export", qos: .utility)
    private let imageManager = PHImageManager.default()
    // Main-thread state: one export at a time, and requests made meanwhile
    // collapse into a single rerun with the latest album.
    private var inFlight = false
    private var pending: (album: String?, completion: (Outcome) -> Void)?

    static func albums() -> [PhotosAlbum] {
        var albums: [PhotosAlbum] = []
        let smart = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum, subtype: .smartAlbumUserLibrary, options: nil
        )
        smart.enumerateObjects { collection, _, _ in
            albums.append(PhotosAlbum(identifier: collection.localIdentifier,
                                      title: collection.localizedTitle ?? "All Photos"))
        }
        let user = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        var userAlbums: [PhotosAlbum] = []
        user.enumerateObjects { collection, _, _ in
            userAlbums.append(PhotosAlbum(identifier: collection.localIdentifier,
                                          title: collection.localizedTitle ?? "Untitled Album"))
        }
        userAlbums.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return albums + userAlbums
    }

    static func album(withIdentifier identifier: String) -> PHAssetCollection? {
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [identifier], options: nil).firstObject
    }

    static func isAuthorized(_ status: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)) -> Bool {
        status == .authorized || status == .limited
    }

    /// Exports `albumIdentifier` in the background. Call on the main thread.
    func sync(albumIdentifier: String?, completion: @escaping (Outcome) -> Void) {
        guard !inFlight else {
            pending = (albumIdentifier, completion)
            return
        }
        inFlight = true
        queue.async { [weak self] in
            guard let self else { return }
            let outcome = self.export(albumIdentifier: albumIdentifier)
            DispatchQueue.main.async {
                self.inFlight = false
                completion(outcome)
                if let next = self.pending {
                    self.pending = nil
                    self.sync(albumIdentifier: next.album, completion: next.completion)
                }
            }
        }
    }

    // MARK: - Export (runs on `queue`)

    /// Creates the export folder and writes and removes a small file in it.
    /// Nil when the folder is writable, else why not.
    private static func prepareFolder(_ directory: URL) -> Outcome? {
        let fileManager = FileManager.default
        // Hidden `.tmp` name, so `removeStaleFiles` cleans up a leftover.
        let probe = directory.appendingPathComponent(".access-probe.tmp", isDirectory: false)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: probe)
            try fileManager.removeItem(at: probe)
            return nil
        } catch {
            let nsError = error as NSError
            HelperLog.folder.error("Export folder not writable: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public): \(nsError.localizedDescription, privacy: .public)")
            return failure(error)
        }
    }

    private static func isWritable(_ directory: URL) -> Bool {
        FileManager.default.isWritableFile(atPath: directory.path)
    }

    private static func failure(_ error: Error) -> Outcome {
        PhotosBridge.isPermissionError(error) ? .folderAccessDenied : .writeFailed(error.localizedDescription)
    }

    private func export(albumIdentifier: String?) -> Outcome {
        let fileManager = FileManager.default
        let directory = PhotosBridge.exportDirectory()
        if let problem = Self.prepareFolder(directory) { return problem }

        guard Self.isAuthorized() else {
            return finish(.noAccess, files: [], album: nil, in: directory)
        }
        guard let albumIdentifier, !albumIdentifier.isEmpty else {
            return finish(.noAlbum, files: [], album: nil, in: directory)
        }
        guard let collection = Self.album(withIdentifier: albumIdentifier) else {
            return finish(.albumMissing, files: [], album: nil, in: directory)
        }
        let album = PhotosAlbum(identifier: albumIdentifier,
                                title: collection.localizedTitle ?? "Untitled Album")

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.fetchLimit = PhotosBridge.maxPhotos
        let assets = PHAsset.fetchAssets(in: collection, options: options)

        var wanted: [String] = []
        var lastError: Outcome?
        for index in 0..<assets.count {
            let asset = assets.object(at: index)
            let name = Self.fileName(for: asset)
            let url = directory.appendingPathComponent(name, isDirectory: false)
            if fileManager.fileExists(atPath: url.path) {
                wanted.append(name)
                continue
            }
            switch autoreleasepool(invoking: { writeImage(for: asset, to: url) }) {
            case .success:
                wanted.append(name)
            case .failure(let outcome):
                // Access withdrawn mid-export: stop rather than fail every photo.
                if outcome == .folderAccessDenied { return outcome }
                lastError = outcome
            }
        }

        if wanted.isEmpty, let lastError, assets.count > 0 {
            return lastError
        }
        return finish(wanted.isEmpty ? .empty : .ok, files: wanted, album: album, in: directory)
    }

    private enum WriteResult { case success, failure(Outcome) }

    private func writeImage(for asset: PHAsset, to url: URL) -> WriteResult {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current
        var data: Data?
        imageManager.requestImageDataAndOrientation(for: asset, options: options) { result, _, _, _ in
            data = result
        }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: PhotosBridge.maxPixelSize,
                ] as CFDictionary
              ) else {
            return .failure(.writeFailed("A photo could not be read from Photos."))
        }
        // Encode only pixels: no EXIF, GPS or other metadata leaves Photos.
        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
        guard let destination = CGImageDestinationCreateWithURL(
            temp as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ) else {
            // ImageIO reports no error; check whether access was withdrawn.
            if !Self.isWritable(url.deletingLastPathComponent()) { return .failure(.folderAccessDenied) }
            return .failure(.writeFailed("Could not write to the Pickleball Photos folder."))
        }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: 0.85,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: temp)
            // As above: a refusal only if the folder itself is no longer writable.
            if !Self.isWritable(url.deletingLastPathComponent()) { return .failure(.folderAccessDenied) }
            return .failure(.writeFailed("Could not write to the Pickleball Photos folder."))
        }
        do {
            try FileManager.default.moveItem(at: temp, to: url)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            return .failure(Self.failure(error))
        }
        return .success
    }

    /// Writes the manifest, then removes images that are no longer listed.
    private func finish(_ status: PhotosBridgeManifest.Status, files: [String],
                        album: PhotosAlbum?, in directory: URL) -> Outcome {
        let previous = PhotosBridge.loadManifest(from: directory)
        let manifest = PhotosBridgeManifest(
            generation: (previous?.generation ?? 0) + 1,
            albumIdentifier: album?.identifier,
            albumTitle: album?.title,
            files: files,
            status: status,
            updatedAt: Date()
        )
        guard let data = manifest.encoded() else { return .writeFailed("Could not encode the album list.") }
        do {
            try data.write(to: directory.appendingPathComponent(PhotosBridge.manifestFileName), options: .atomic)
        } catch {
            return Self.failure(error)
        }
        removeStaleFiles(keeping: Set(files), in: directory)
        switch status {
        case .ok: return .synced(count: files.count)
        case .noAccess: return .noAccess
        case .noAlbum: return .noAlbum
        case .albumMissing: return .albumMissing
        case .empty: return .empty
        }
    }

    private func removeStaleFiles(keeping keep: Set<String>, in directory: URL) {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name != PhotosBridge.manifestFileName && !keep.contains(name) {
            // Only touch files this helper writes: exported JPEGs and temp files.
            guard PhotosBridge.isSafeFileName(name) || (name.hasPrefix(".") && name.hasSuffix(".tmp")) else { continue }
            try? fileManager.removeItem(at: directory.appendingPathComponent(name, isDirectory: false))
        }
    }

    /// Opaque name: a hash of the asset ID and its last edit, so filenames reveal
    /// nothing about the photo and an edited photo (crop, rotation) is exported
    /// again. The old copy drops out of the manifest and is deleted.
    static func fileName(for asset: PHAsset) -> String {
        let edited = asset.modificationDate.map { String($0.timeIntervalSinceReferenceDate) } ?? ""
        let digest = SHA256.hash(data: Data("\(asset.localIdentifier)|\(edited)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }
}
