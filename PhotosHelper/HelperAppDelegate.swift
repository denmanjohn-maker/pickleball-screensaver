import AppKit
import OSLog
import Photos
import ServiceManagement

final class HelperAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, PHPhotoLibraryChangeObserver {
    private enum Keys {
        static let album = "AlbumIdentifier"
        static let configuredLoginItem = "ConfiguredLoginItem"
        static let folderAccessGranted = "FolderAccessGranted"
        /// Set just before the helper relaunches itself to ask for folder
        /// access again, so it relaunches at most once per request.
        static let relaunchedForFolderAccess = "RelaunchedForFolderAccess"
    }

    private static let photosPrivacyURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!
    private static let screenSaverSettingsURL = URL(string: "x-apple.systempreferences:com.apple.ScreenSaver-Settings.extension")!
    /// Catches iCloud downloads and edits Photos doesn't report as album changes.
    private static let periodicSync: TimeInterval = 6 * 60 * 60

    private let defaults = UserDefaults.standard
    private let exporter = AlbumExporter()
    private var statusItem: NSStatusItem!
    private var statusText = "Starting…"
    private var syncing = false
    private var observingLibrary = false
    private var periodicTimer: Timer?
    /// Last known write access to the screensaver's folder; nil while checking.
    private var folderAccess: AlbumExporter.FolderAccess?

    private var albumIdentifier: String? {
        get { defaults.string(forKey: Keys.album) }
        set { defaults.set(newValue, forKey: Keys.album) }
    }

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "photo.on.rectangle.angled",
                                accessibilityDescription: "Pickleball Photos")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Pickleball Photos"
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        configureLoginItemOnFirstLaunch()
        periodicTimer = Timer.scheduledTimer(timeInterval: Self.periodicSync, target: self,
                                             selector: #selector(syncNow(_:)), userInfo: nil, repeats: true)

        let relaunched = defaults.bool(forKey: Keys.relaunchedForFolderAccess)
        defaults.removeObject(forKey: Keys.relaunchedForFolderAccess)

        // Ask for both permissions up front: Photos first, then the
        // screensaver's folder, so neither prompt surprises a later sync.
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .notDetermined:
            statusText = "Photos access needed"
            requestAccess()
        default:
            startObservingIfAuthorized()
            // Come to the front only until folder access has worked once, so
            // a first prompt isn't hidden but logins stay quiet afterwards.
            checkFolderAccess(prompting: relaunched || !defaults.bool(forKey: Keys.folderAccessGranted)) { [weak self] in
                guard let self else { return }
                if relaunched, self.folderAccess == .denied {
                    // A fresh process was refused too: macOS didn't ask.
                    HelperLog.folder.error("Folder access denied after relaunch without a prompt")
                    self.statusText = Self.noPromptMessage
                    self.showMenu()
                    return
                }
                self.sync()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if observingLibrary { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
    }

    /// Opening the app again (from Finder, Options or the installer) shows the menu.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMenu()
        return false
    }

    private func showMenu() {
        DispatchQueue.main.async { self.statusItem.button?.performClick(nil) }
    }

    // MARK: Photos

    private func requestAccess() {
        NSApp.activate(ignoringOtherApps: true)
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            DispatchQueue.main.async {
                self.startObservingIfAuthorized()
                // Next, the screensaver's folder ("access data from other apps").
                self.checkFolderAccess(prompting: true) {
                    self.sync()
                    if AlbumExporter.isAuthorized(status), self.albumIdentifier == nil {
                        // First run: open the menu so the album choice is obvious.
                        self.showMenu()
                    }
                }
            }
        }
    }

    // MARK: Screensaver folder access

    /// Checks (and on first use, asks macOS for) write access to the
    /// screensaver's folder. `prompting` brings the app to the front so the
    /// system's "access data from other apps" prompt isn't hidden behind
    /// other windows.
    private func checkFolderAccess(prompting: Bool, then: (() -> Void)? = nil) {
        if prompting { NSApp.activate(ignoringOtherApps: true) }
        exporter.checkFolderAccess { [weak self] access in
            guard let self else { return }
            self.setFolderAccess(access)
            then?()
        }
    }

    private func setFolderAccess(_ access: AlbumExporter.FolderAccess) {
        folderAccess = access
        if access == .granted { defaults.set(true, forKey: Keys.folderAccessGranted) }
    }

    static let noPromptMessage = "macOS didn't ask about data from other apps. Quit Pickleball Photos, reopen it from Applications, and choose Allow."

    /// macOS remembers a denied "access data from other apps" answer and
    /// System Settings has no switch for it. Reset only this app's answer
    /// for that one permission, then ask again. macOS may not ask a process
    /// it has already refused, so if the retry is still denied, relaunch once
    /// and let the new process make the first access.
    @objc private func allowFolderAccess(_ sender: Any?) {
        let resetFailure = Self.resetAppDataPermission()
        if let resetFailure {
            HelperLog.folder.error("tccutil reset failed: \(resetFailure, privacy: .public)")
            statusText = "Couldn't reset the folder permission: \(resetFailure)"
        } else {
            statusText = "Waiting for macOS to ask about access…"
        }
        folderAccess = nil
        checkFolderAccess(prompting: true) { [weak self] in
            guard let self else { return }
            guard self.folderAccess == .denied else {
                self.sync()
                return
            }
            // Without a reset, a relaunch would be refused the same way.
            if resetFailure != nil { return }
            HelperLog.folder.notice("Folder access still denied after reset; relaunching to ask again")
            self.relaunch()
        }
    }

    /// Runs `tccutil reset SystemPolicyAppData` for this app only. Returns
    /// nil on success, otherwise what went wrong.
    private static func resetAppDataPermission() -> String? {
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", "SystemPolicyAppData", PhotosBridge.helperBundleIdentifier]
        let errors = Pipe()
        reset.standardOutput = FileHandle.nullDevice
        reset.standardError = errors
        do {
            try reset.run()
        } catch {
            return error.localizedDescription
        }
        let output = errors.fileHandleForReading.readDataToEndOfFile()
        reset.waitUntilExit()
        guard reset.terminationStatus != 0 else { return nil }
        let message = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? "tccutil exited with status \(reset.terminationStatus)" : message
    }

    /// Quits and reopens the helper (once per request), so a new process
    /// makes the first access to the screensaver's folder.
    private func relaunch() {
        defaults.set(true, forKey: Keys.relaunchedForFolderAccess)
        defaults.synchronize()
        let opener = Process()
        opener.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for this process to exit, so `open` launches a new one.
        opener.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"",
                            Bundle.main.bundleURL.path, String(ProcessInfo.processInfo.processIdentifier)]
        do {
            try opener.run()
        } catch {
            defaults.removeObject(forKey: Keys.relaunchedForFolderAccess)
            statusText = Self.noPromptMessage
            return
        }
        NSApp.terminate(nil)
    }

    private func startObservingIfAuthorized() {
        guard !observingLibrary, AlbumExporter.isAuthorized() else { return }
        PHPhotoLibrary.shared().register(self)
        observingLibrary = true
    }

    /// Called on a background queue. Hop to the main thread, then let a burst
    /// of changes settle into one sync.
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        performSelector(onMainThread: #selector(libraryChanged), with: nil, waitUntilDone: false)
    }

    @objc private func libraryChanged() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(syncNow(_:)), object: nil)
        perform(#selector(syncNow(_:)), with: nil, afterDelay: 5)
    }

    private func sync() {
        // Access may have been granted in System Settings since launch.
        startObservingIfAuthorized()
        syncing = true
        if AlbumExporter.isAuthorized(), albumIdentifier != nil { statusText = "Syncing…" }
        exporter.sync(albumIdentifier: albumIdentifier) { [weak self] outcome in
            guard let self else { return }
            self.syncing = false
            switch outcome {
            case .folderAccessDenied: self.setFolderAccess(.denied)
            case .containerMissing: self.setFolderAccess(.containerMissing)
            case .writeFailed: break
            default: self.setFolderAccess(.granted)
            }
            self.statusText = self.describe(outcome)
        }
    }

    private func describe(_ outcome: AlbumExporter.Outcome) -> String {
        let title = albumIdentifier.flatMap { AlbumExporter.album(withIdentifier: $0)?.localizedTitle } ?? "Album"
        switch outcome {
        case .synced(let count):
            let capped = count >= PhotosBridge.maxPhotos ? " (newest \(PhotosBridge.maxPhotos))" : ""
            return "\(title): \(count) photo\(count == 1 ? "" : "s") ready\(capped)"
        case .noAccess: return "Photos access needed"
        case .noAlbum: return "Choose an album below"
        case .albumMissing: return "The chosen album was deleted. Choose another."
        case .empty: return "\(title) has no photos"
        case .containerMissing: return "Start Pickleball Screensaver once, then Sync Now"
        case .folderAccessDenied: return "Screen saver folder access needed"
        case .writeFailed(let message): return "Couldn't save photos: \(message)"
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        addPermissionItems(to: menu)
        menu.addItem(.separator())

        if AlbumExporter.isAuthorized() {
            let albumItem = NSMenuItem(title: "Choose Album", action: nil, keyEquivalent: "")
            let albums = NSMenu()
            for album in AlbumExporter.albums() {
                let item = NSMenuItem(title: album.title, action: #selector(chooseAlbum(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = album.identifier
                item.state = album.identifier == albumIdentifier ? .on : .off
                albums.addItem(item)
            }
            if albums.items.isEmpty {
                let none = NSMenuItem(title: "No albums found", action: nil, keyEquivalent: "")
                none.isEnabled = false
                albums.addItem(none)
            }
            albumItem.submenu = albums
            menu.addItem(albumItem)
            let syncItem = NSMenuItem(title: syncing ? "Syncing…" : "Sync Now",
                                      action: syncing ? nil : #selector(syncNow(_:)), keyEquivalent: "")
            syncItem.target = self
            menu.addItem(syncItem)
        }

        menu.addItem(.separator())
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLoginItem(_:)), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        let settings = NSMenuItem(title: "Open Screen Saver Settings…", action: #selector(openScreenSaverSettings(_:)), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Pickleball Photos", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    /// The two permissions the helper needs, each with its state or the
    /// action that grants it. Nothing else (no Full Disk Access) is required.
    private func addPermissionItems(to menu: NSMenu) {
        menu.addItem(.sectionHeader(title: "Permissions"))

        let photos: NSMenuItem
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized:
            photos = NSMenuItem(title: "Photos", action: nil, keyEquivalent: "")
            photos.state = .on
        case .limited:
            // Only the photos picked in Photos are visible; change it in Settings.
            photos = NSMenuItem(title: "Photos (selected photos only)…",
                                action: #selector(openPhotosPrivacy(_:)), keyEquivalent: "")
            photos.state = .on
        default:
            photos = NSMenuItem(title: "Grant Photos Access…", action: #selector(grantAccess(_:)), keyEquivalent: "")
        }
        photos.target = self
        menu.addItem(photos)

        let folder: NSMenuItem
        switch folderAccess {
        case .granted:
            folder = NSMenuItem(title: "Screen Saver Folder", action: nil, keyEquivalent: "")
            folder.state = .on
        case .denied:
            folder = NSMenuItem(title: "Allow Access to Screen Saver Folder…",
                                action: #selector(allowFolderAccess(_:)), keyEquivalent: "")
        case .containerMissing:
            folder = NSMenuItem(title: "Start Pickleball Screensaver Once…",
                                action: #selector(openScreenSaverSettings(_:)), keyEquivalent: "")
        case .failed:
            folder = NSMenuItem(title: "Check Screen Saver Folder Again",
                                action: #selector(recheckFolderAccess(_:)), keyEquivalent: "")
        case nil:
            folder = NSMenuItem(title: "Checking Screen Saver Folder…", action: nil, keyEquivalent: "")
        }
        folder.target = self
        menu.addItem(folder)

        // Pick up changes made elsewhere (the screensaver ran, access was
        // reset) for the next time the menu opens; sync once it's granted.
        if folderAccess != .granted && folderAccess != nil {
            let before = folderAccess
            exporter.checkFolderAccess { [weak self] access in
                guard let self else { return }
                self.setFolderAccess(access)
                if access == .granted, before != .granted, AlbumExporter.isAuthorized() { self.sync() }
            }
        }
    }

    @objc private func recheckFolderAccess(_ sender: Any?) {
        folderAccess = nil
        checkFolderAccess(prompting: true) { [weak self] in self?.sync() }
    }

    @objc private func openPhotosPrivacy(_ sender: Any?) {
        NSWorkspace.shared.open(Self.photosPrivacyURL)
    }

    @objc private func chooseAlbum(_ sender: NSMenuItem) {
        guard let identifier = sender.representedObject as? String else { return }
        albumIdentifier = identifier
        sync()
    }

    @objc private func syncNow(_ sender: Any?) {
        sync()
    }

    @objc private func grantAccess(_ sender: Any?) {
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
            requestAccess()
        } else {
            // Once denied, macOS won't ask again; the user turns it on in Settings.
            NSWorkspace.shared.open(Self.photosPrivacyURL)
        }
    }

    @objc private func openScreenSaverSettings(_ sender: Any?) {
        NSWorkspace.shared.open(Self.screenSaverSettingsURL)
    }

    // MARK: Login item

    private func configureLoginItemOnFirstLaunch() {
        guard !defaults.bool(forKey: Keys.configuredLoginItem) else { return }
        defaults.set(true, forKey: Keys.configuredLoginItem)
        try? SMAppService.mainApp.register()
    }

    @objc private func toggleLoginItem(_ sender: Any?) {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            statusText = "Couldn't change Open at Login: \(error.localizedDescription)"
        }
    }
}
