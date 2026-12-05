import Foundation
import Photos
import ScreenSaver

enum PictureSource: String, CaseIterable {
    case online
    case photos
    case folder

    var title: String {
        switch self {
        case .online: return "Random online photos"
        case .photos: return "Photos library album"
        case .folder: return "Local photo folder"
        }
    }
}

struct PictureSettings: Equatable {
    var source = PictureSource.online.rawValue
    var photosAlbumIdentifier = ""
    var folderBookmark: Data?

    var pictureSource: PictureSource {
        PictureSource(rawValue: source) ?? .online
    }

    private static var defaults: ScreenSaverDefaults? {
        ScreenSaverDefaults(forModuleWithName: "com.pickleball.screensaver")
    }

    static func load() -> PictureSettings {
        var settings = PictureSettings()
        guard let defaults else { return settings }
        settings.source = PictureSource(rawValue: defaults.string(forKey: "PictureSource") ?? "")?.rawValue
            ?? PictureSource.online.rawValue
        settings.photosAlbumIdentifier = defaults.string(forKey: "PicturePhotosAlbum") ?? ""
        settings.folderBookmark = defaults.data(forKey: "PictureFolderBookmark")
        return settings
    }

    func save() {
        guard let defaults = Self.defaults else { return }
        defaults.set(pictureSource.rawValue, forKey: "PictureSource")
        defaults.set(photosAlbumIdentifier, forKey: "PicturePhotosAlbum")
        if let folderBookmark {
            defaults.set(folderBookmark, forKey: "PictureFolderBookmark")
        } else {
            defaults.removeObject(forKey: "PictureFolderBookmark")
        }
        defaults.synchronize()
    }
}

enum PictureAuthorizationState: Equatable {
    case notDetermined
    case ready
    case limited
    case denied
    case restricted

    init(status: PHAuthorizationStatus) {
        switch status {
        case .authorized: self = .ready
        case .limited: self = .limited
        case .denied: self = .denied
        case .restricted: self = .restricted
        case .notDetermined: self = .notDetermined
        @unknown default: self = .restricted
        }
    }

    var message: String {
        switch self {
        case .notDetermined: return "Choose “Authorize Photos…” to select an album."
        case .ready: return "Photos access is enabled; images stay on this Mac."
        case .limited: return "Limited access is enabled; choose from an approved album."
        case .denied: return "Photos access is denied. Change it in System Settings > Privacy & Security > Photos."
        case .restricted: return "Photos access is restricted on this Mac."
        }
    }
}
