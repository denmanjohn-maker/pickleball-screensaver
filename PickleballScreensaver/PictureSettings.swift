import Foundation
import ScreenSaver

enum PictureSource: String, CaseIterable {
    case online
    case photos
    case folder

    var title: String {
        switch self {
        case .online: return "Random online photos"
        case .photos: return "Photos album (via Pickleball Photos)"
        case .folder: return "Local photo folder"
        }
    }

    /// Sources offered in Options. Photos albums need the Pickleball Photos
    /// helper, so that choice is hidden when the helper isn't installed.
    static func available(helperInstalled: Bool) -> [PictureSource] {
        allCases.filter { $0 != .photos || helperInstalled }
    }
}

struct PictureSettings: Equatable {
    var source = PictureSource.online.rawValue
    var folderBookmark: Data?
    /// The Pickleball Photos export folder, chosen in Options for the Photos source.
    var photosFolderBookmark: Data?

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
        settings.folderBookmark = defaults.data(forKey: "PictureFolderBookmark")
        settings.photosFolderBookmark = defaults.data(forKey: "PicturePhotosFolderBookmark")
        return settings
    }

    func save() {
        guard let defaults = Self.defaults else { return }
        defaults.set(pictureSource.rawValue, forKey: "PictureSource")
        // The album is chosen in the helper, so drop the old PhotoKit album ID.
        defaults.removeObject(forKey: "PicturePhotosAlbum")
        if let folderBookmark {
            defaults.set(folderBookmark, forKey: "PictureFolderBookmark")
        } else {
            defaults.removeObject(forKey: "PictureFolderBookmark")
        }
        if let photosFolderBookmark {
            defaults.set(photosFolderBookmark, forKey: "PicturePhotosFolderBookmark")
        } else {
            defaults.removeObject(forKey: "PicturePhotosFolderBookmark")
        }
        defaults.synchronize()
    }
}
