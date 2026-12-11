import AppKit
import ScreenSaver

// MARK: - Configure sheet

/// Top-aligned scroll document for the Options sheet.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Programmatic options panel shown from System Settings ("Options…").
/// The owning view must keep this controller alive for the sheet's lifetime,
/// and dismissal must go through sheetParent.endSheet — System Settings hangs
/// on close()/stopModal.
final class ConfigureSheetController: NSObject, NSTextFieldDelegate {

    private var weatherSettings = WeatherSettings.load()
    private var tournamentSettings = TournamentSettings.load()
    private var drillSettings = DrillSettings.load()
    private var themeSettings = ThemeSettings.load()
    private var matchSettings = MatchSettings.load()
    private var motionSettings = MotionSettings.load()
    private var renderSettings = RenderSettings.load()
    private var pictureSettings = PictureSettings.load()
    private var pendingPlace: GeocodedPlace?
    private let onAppearanceChanged: ((AppearancePreset) -> Void)?

    init(onAppearanceChanged: ((AppearancePreset) -> Void)? = nil) {
        self.onAppearanceChanged = onAppearanceChanged
        super.init()
    }

    private let appearancePopup = NSPopUpButton()
    private let rotationCheck = NSButton(checkboxWithTitle: "Rotate appearances", target: nil, action: nil)
    private let rotationIntervalPopup = NSPopUpButton()
    private var rotationAppearanceChecks: [NSButton] = []
    private let formatPopup = NSPopUpButton()
    private let profilePopup = NSPopUpButton()
    private let profileHintLabel = NSTextField(wrappingLabelWithString: "")
    private let motionPopup = NSPopUpButton()
    private let fullResolutionCheck = NSButton(checkboxWithTitle: "Always render at full resolution",
                                               target: nil, action: nil)
    private let fullResolutionHintLabel = NSTextField(wrappingLabelWithString:
        "Off: on a large display, a Mac that can't keep 60 fps draws the moving court at a lower resolution. Text stays sharp.")
    private let pictureSourcePopup = NSPopUpButton()
    private let photosOpenHelperButton = NSButton(title: "Open Pickleball Photos", target: nil, action: nil)
    private let photosFolderButton = NSButton(title: "Choose Pickleball Photos Folder…", target: nil, action: nil)
    private let folderChooseButton = NSButton(title: "Choose Folder…", target: nil, action: nil)
    private let photosStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let weatherCheck = NSButton(checkboxWithTitle: "Show weather", target: nil, action: nil)
    private let cityField = NSTextField(string: "")
    private let lookupButton = NSButton(title: "Look Up", target: nil, action: nil)
    private let locationLabel = NSTextField(labelWithString: "No location set")
    private let fahrenheitRadio = NSButton(radioButtonWithTitle: "°F", target: nil, action: nil)
    private let celsiusRadio    = NSButton(radioButtonWithTitle: "°C", target: nil, action: nil)
    private let tournamentsCheck = NSButton(checkboxWithTitle: "Show nearby tournaments", target: nil, action: nil)
    private let tournamentsWindowPopup = NSPopUpButton()
    private let tournamentsHintLabel = NSTextField(wrappingLabelWithString:
        "Uses the weather city above — works best near a major US metro area.")
    private let drillCheck = NSButton(checkboxWithTitle: "Show drill of the day", target: nil, action: nil)
    private let drillLevelPopup = NSPopUpButton()

    private static let drillLevelChoices = ["all", "3.0", "3.5", "4.0", "5.0"]
    private static let drillLevelTitles = ["All levels", "3.0 Beginner", "3.5 Intermediate",
                                           "4.0 Advanced", "5.0 Pro"]
    private static let tournamentWindowChoices = [1, 3]
    private static let tournamentWindowTitles = ["Next 1 month", "Next 3 months"]
    private static let appearances = AppearancePreset.allCases
    private static let rotationIntervals = [1, 5, 10, 15, 30, 60]
    private static let rotationIntervalTitles = ["Every minute", "Every 5 minutes", "Every 10 minutes",
                                                  "Every 15 minutes", "Every 30 minutes", "Every hour"]
    private static let formatChoices = ["doubles", "singles"]
    private static let formatTitles = ["Doubles", "Singles"]
    private static let profiles = MatchProfile.allCases
    /// Rebuilt on each refresh: Photos albums appear only while the helper is installed.
    private var pictureSources = PictureSource.available(helperInstalled: PhotosBridge.isHelperInstalled())
    private static let motionChoices: [CourtMotion] = [.slow, .standard, .still]
    private static let motionTitles = ["Slow spin (12 seconds)", "Original spin (6 seconds)", "No spin"]

    private(set) lazy var window: NSWindow = buildWindow()

    /// Sync control state from persisted settings; the view calls this each
    /// time the sheet is requested so a cancelled edit doesn't linger.
    func refresh() {
        _ = window
        weatherSettings = WeatherSettings.load()
        tournamentSettings = TournamentSettings.load()
        drillSettings = DrillSettings.load()
        themeSettings = ThemeSettings.load()
        matchSettings = MatchSettings.load()
        motionSettings = MotionSettings.load()
        renderSettings = RenderSettings.load()
        pictureSettings = PictureSettings.load()
        pendingPlace = nil
        appearancePopup.selectItem(at: Self.appearances.firstIndex(of: themeSettings.appearance) ?? 0)
        rotationCheck.state = themeSettings.rotationEnabled ? .on : .off
        rotationIntervalPopup.selectItem(at: Self.rotationIntervals.firstIndex(of: themeSettings.safeRotationMinutes) ?? 2)
        let selectedRotationIDs = Set(themeSettings.rotationPresets.map(\.rawValue))
        for button in rotationAppearanceChecks {
            button.state = selectedRotationIDs.contains(button.identifier?.rawValue ?? "") ? .on : .off
        }
        formatPopup.selectItem(at: Self.formatChoices.firstIndex(of: matchSettings.format) ?? 0)
        profilePopup.selectItem(at: Self.profiles.firstIndex(of: matchSettings.matchProfile) ?? 0)
        profileHintLabel.stringValue = matchSettings.matchProfile.summary
        pictureSources = PictureSource.available(helperInstalled: PhotosBridge.isHelperInstalled())
        pictureSourcePopup.removeAllItems()
        pictureSourcePopup.addItems(withTitles: pictureSources.map(\.title))
        // A saved Photos choice without the helper shows (and plays) as online photos.
        pictureSourcePopup.selectItem(
            at: pictureSources.firstIndex(of: pictureSettings.pictureSource)
                ?? pictureSources.firstIndex(of: .online) ?? 0
        )
        motionPopup.selectItem(at: Self.motionChoices.firstIndex(of: motionSettings.courtMotion) ?? 0)
        fullResolutionCheck.state = renderSettings.fullResolution ? .on : .off
        weatherCheck.state = weatherSettings.enabled ? .on : .off
        cityField.stringValue = weatherSettings.locationName
        locationLabel.stringValue = weatherSettings.hasLocation
            ? weatherSettings.locationName
            : "No location set — enter a city and click Look Up."
        fahrenheitRadio.state = weatherSettings.useFahrenheit ? .on : .off
        celsiusRadio.state = weatherSettings.useFahrenheit ? .off : .on
        tournamentsCheck.state = tournamentSettings.enabled ? .on : .off
        tournamentsWindowPopup.selectItem(at: Self.tournamentWindowChoices.firstIndex(of: tournamentSettings.windowMonths) ?? 1)
        drillCheck.state = drillSettings.drillEnabled ? .on : .off
        drillLevelPopup.selectItem(at: Self.drillLevelChoices.firstIndex(of: drillSettings.drillLevel) ?? 0)
        updateEnabledState()
        refreshPictureStatus()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    // MARK: Layout

    private func buildWindow() -> NSWindow {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
                            styleMask: [.titled], backing: .buffered, defer: true)
        panel.title = "Pickleball Screensaver Options"

        weatherCheck.target = self
        weatherCheck.action = #selector(weatherToggled(_:))
        for b in [fahrenheitRadio, celsiusRadio] {
            b.target = self
            b.action = #selector(unitChanged(_:))
        }
        appearancePopup.addItems(withTitles: Self.appearances.map(\.title))
        rotationCheck.target = self
        rotationCheck.action = #selector(rotationToggled(_:))
        rotationIntervalPopup.addItems(withTitles: Self.rotationIntervalTitles)
        formatPopup.addItems(withTitles: Self.formatTitles)
        profilePopup.addItems(withTitles: Self.profiles.map(\.title))
        profilePopup.target = self
        profilePopup.action = #selector(profileChanged(_:))
        profileHintLabel.textColor = .secondaryLabelColor
        profileHintLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        motionPopup.addItems(withTitles: Self.motionTitles)
        fullResolutionHintLabel.textColor = .secondaryLabelColor
        fullResolutionHintLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pictureSourcePopup.addItems(withTitles: pictureSources.map(\.title))
        pictureSourcePopup.target = self
        pictureSourcePopup.action = #selector(pictureSourceChanged(_:))
        photosOpenHelperButton.target = self
        photosOpenHelperButton.action = #selector(openPhotosHelper(_:))
        photosFolderButton.target = self
        photosFolderButton.action = #selector(choosePhotosFolder(_:))
        folderChooseButton.target = self
        folderChooseButton.action = #selector(choosePictureFolder(_:))
        photosStatusLabel.textColor = .secondaryLabelColor
        photosStatusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        drillLevelPopup.addItems(withTitles: Self.drillLevelTitles)
        drillCheck.target = self
        drillCheck.action = #selector(drillToggled(_:))

        tournamentsWindowPopup.addItems(withTitles: Self.tournamentWindowTitles)
        tournamentsCheck.target = self
        tournamentsCheck.action = #selector(tournamentsToggled(_:))
        tournamentsHintLabel.textColor = .secondaryLabelColor
        tournamentsHintLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        lookupButton.target = self
        lookupButton.action = #selector(lookupCity(_:))
        cityField.placeholderString = "City, e.g. Austin"
        cityField.delegate = self
        locationLabel.textColor = .secondaryLabelColor
        locationLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        locationLabel.lineBreakMode = .byTruncatingTail

        let okButton = NSButton(title: "OK", target: self, action: #selector(ok(_:)))
        okButton.keyEquivalent = "\r"
        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancelButton.keyEquivalent = "\u{1b}"

        let extrasHeader = NSTextField(labelWithString: "Overlays:")
        extrasHeader.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let gameHeader = NSTextField(labelWithString: "Game:")
        gameHeader.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        rotationAppearanceChecks = Self.appearances.map { preset in
            let button = NSButton(checkboxWithTitle: preset.title, target: self, action: #selector(appearanceSelectionChanged(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(preset.rawValue)
            return button
        }
        var rotationRows: [[NSView]] = []
        var index = 0
        while index < rotationAppearanceChecks.count {
            var row: [NSView] = [rotationAppearanceChecks[index]]
            index += 1
            if index < rotationAppearanceChecks.count {
                row.append(rotationAppearanceChecks[index])
                index += 1
            } else {
                row.append(NSView())
            }
            rotationRows.append(row)
        }
        let appearanceGrid = NSGridView(views: rotationRows)
        appearanceGrid.columnSpacing = 16
        appearanceGrid.rowSpacing = 4

        let settingsStack = NSStackView(views: [
            gameHeader,
            indent(hstack([NSTextField(labelWithString: "Appearance:"), appearancePopup])),
            indent(rotationCheck),
            indent(hstack([NSTextField(labelWithString: "Change:"), rotationIntervalPopup])),
            indent(appearanceGrid),
            indent(hstack([NSTextField(labelWithString: "Format:"), formatPopup])),
            indent(hstack([NSTextField(labelWithString: "Rally style:"), profilePopup])),
            indent(profileHintLabel),
            indent(hstack([NSTextField(labelWithString: "Court motion:"), motionPopup])),
            indent(fullResolutionCheck),
            indent(fullResolutionHintLabel),
            indent(hstack([NSTextField(labelWithString: "Picture Reveal:"), pictureSourcePopup])),
            indent(photosOpenHelperButton),
            indent(photosFolderButton),
            indent(folderChooseButton),
            indent(photosStatusLabel),
            extrasHeader,
            weatherCheck,
            indent(hstack([cityField, lookupButton])),
            indent(locationLabel),
            indent(hstack([NSTextField(labelWithString: "Units:"), fahrenheitRadio, celsiusRadio])),
            tournamentsCheck,
            indent(hstack([NSTextField(labelWithString: "Show:"), tournamentsWindowPopup])),
            indent(tournamentsHintLabel),
            drillCheck,
            indent(hstack([NSTextField(labelWithString: "Drill level:"), drillLevelPopup])),
        ])
        settingsStack.orientation = .vertical
        settingsStack.alignment = .leading
        settingsStack.spacing = 10
        settingsStack.translatesAutoresizingMaskIntoConstraints = false
        for label in [locationLabel, tournamentsHintLabel, profileHintLabel, photosStatusLabel,
                      fullResolutionHintLabel] {
            label.preferredMaxLayoutWidth = 380
        }

        // The document sizes itself from the stack via Auto Layout, so rows
        // stay inside it when refresh() fills the wrapping labels. Flipped so
        // the settings start at the top of the scroll view.
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(settingsStack)

        let scroll = NSScrollView()
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let buttonRow = hstack([spacer(), cancelButton, okButton])
        let root = NSStackView(views: [scroll, buttonRow])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false

        let content = panel.contentView!
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            cityField.widthAnchor.constraint(equalToConstant: 220),
            locationLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            tournamentsHintLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            profileHintLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            fullResolutionHintLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            photosStatusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            // Pop-up and button frames extend a few points past their
            // alignment rects (bezel/shadow), so pad the document edges to
            // keep the first and last rows' frames inside it.
            settingsStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 4),
            settingsStack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 4),
            settingsStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -4),
            settingsStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -12),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        buttonRow.trailingAnchor.constraint(equalTo: root.trailingAnchor).isActive = true
        scroll.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        let usableHeight = (NSScreen.main?.visibleFrame.height ?? 900) - 80
        let maximumHeight = min(760, max(520, usableHeight))
        let desiredHeight = settingsStack.fittingSize.height + 16 + buttonRow.fittingSize.height + 72
        panel.setContentSize(NSSize(width: 460, height: min(maximumHeight, desiredHeight)))
        content.layoutSubtreeIfNeeded()
        return panel
    }

    private func hstack(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = 8
        return s
    }

    private func indent(_ view: NSView) -> NSStackView {
        let pad = NSView()
        pad.widthAnchor.constraint(equalToConstant: 18).isActive = true
        return hstack([pad, view])
    }

    private func spacer() -> NSView {
        let v = NSView()
        v.setContentHuggingPriority(.init(1), for: .horizontal)
        return v
    }

    // MARK: Actions

    private func updateEnabledState() {
        let rotationOn = rotationCheck.state == .on
        rotationIntervalPopup.isEnabled = rotationOn
        for button in rotationAppearanceChecks {
            button.isEnabled = rotationOn
        }
        let weatherOn = weatherCheck.state == .on
        cityField.isEnabled = weatherOn
        lookupButton.isEnabled = weatherOn
        fahrenheitRadio.isEnabled = weatherOn
        celsiusRadio.isEnabled = weatherOn
        drillLevelPopup.isEnabled = drillCheck.state == .on
        tournamentsCheck.isEnabled = weatherOn
        tournamentsWindowPopup.isEnabled = weatherOn && tournamentsCheck.state == .on
        let photosOn = pictureSourcePopup.indexOfSelectedItem == pictureSources.firstIndex(of: .photos)
        photosOpenHelperButton.isEnabled = photosOn
        photosFolderButton.isEnabled = photosOn
        // Without the helper, the Photos source and its buttons aren't offered at all.
        photosOpenHelperButton.superview?.isHidden = !pictureSources.contains(.photos)
        photosFolderButton.superview?.isHidden = !pictureSources.contains(.photos)
        let folderOn = pictureSourcePopup.indexOfSelectedItem == pictureSources.firstIndex(of: .folder)
        folderChooseButton.isEnabled = folderOn
    }

    @objc private func weatherToggled(_ sender: Any?) {
        updateEnabledState()
    }

    @objc private func rotationToggled(_ sender: Any?) {
        updateEnabledState()
    }

    @objc private func appearanceSelectionChanged(_ sender: Any?) {
        guard let button = sender as? NSButton, rotationCheck.state == .on else { return }
        let selectedCount = rotationAppearanceChecks.filter { $0.state == .on }.count
        if selectedCount == 0 { button.state = .on }
    }

    @objc private func profileChanged(_ sender: Any?) {
        let index = max(0, profilePopup.indexOfSelectedItem)
        profileHintLabel.stringValue = Self.profiles[index].summary
    }

    @objc private func pictureSourceChanged(_ sender: Any?) {
        updateEnabledState()
        let selected = pictureSourcePopup.indexOfSelectedItem
        if selected == pictureSources.firstIndex(of: .photos) {
            showPhotosHelperStatus()
        } else if selected == pictureSources.firstIndex(of: .folder) {
            updateFolderStatus()
        } else {
            photosStatusLabel.stringValue = "Random online photos with an offline bundled fallback."
        }
    }

    @objc private func choosePictureFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                self.pictureSettings.folderBookmark = try url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                self.photosStatusLabel.stringValue = "Using \(url.lastPathComponent). Photos are not copied or uploaded."
            } catch {
                self.photosStatusLabel.stringValue = "Could not remember access to that folder: \(error.localizedDescription)"
            }
        }
    }

    /// The sandboxed screensaver can read the helper's export folder only
    /// once the user picks it here; the bookmark keeps that access.
    @objc private func choosePhotosFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the Pickleball Photos folder in your Pictures folder."
        panel.directoryURL = PhotosBridge.exportDirectory()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            guard PhotosBridge.isExportFolder(url) else {
                self.photosStatusLabel.stringValue = "That folder has no Pickleball Photos export. Choose an album in Pickleball Photos, then choose its folder (Pictures › Pickleball Photos)."
                return
            }
            do {
                self.pictureSettings.photosFolderBookmark = try url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                self.showPhotosHelperStatus()
            } catch {
                self.photosStatusLabel.stringValue = "Could not remember access to that folder: \(error.localizedDescription)"
            }
        }
    }

    @objc private func openPhotosHelper(_ sender: Any?) {
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: PhotosBridge.helperBundleIdentifier)
                ?? (FileManager.default.fileExists(atPath: PhotosBridge.helperInstallPath)
                    ? URL(fileURLWithPath: PhotosBridge.helperInstallPath) : nil) else {
            photosStatusLabel.stringValue = "Pickleball Photos isn't installed. Run the installer again to add it."
            return
        }
        workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        photosStatusLabel.stringValue = "Choose an album from the Pickleball Photos menu bar icon."
    }

    @objc private func tournamentsToggled(_ sender: Any?) {
        updateEnabledState()
    }

    @objc private func drillToggled(_ sender: Any?) {
        updateEnabledState()
    }

    @objc private func unitChanged(_ sender: NSButton) {
        // Manual radio behaviour — the two buttons live in different stack
        // cells, so AppKit won't group them automatically.
        fahrenheitRadio.state = sender == fahrenheitRadio ? .on : .off
        celsiusRadio.state = sender == celsiusRadio ? .on : .off
    }

    // Editing the city invalidates an earlier lookup; OK must not persist
    // coordinates that no longer match the typed text.
    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSTextField === cityField, pendingPlace != nil else { return }
        pendingPlace = nil
        locationLabel.stringValue = "Click Look Up to confirm this location."
    }

    @objc private func lookupCity(_ sender: Any?) {
        let query = cityField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        locationLabel.stringValue = "Looking up “\(query)”…"
        GeocodingClient.lookup(query) { [weak self] place in
            guard let self else { return }
            if let place {
                self.pendingPlace = place
                self.locationLabel.stringValue = "Found: \(place.displayName)"
            } else {
                self.locationLabel.stringValue = "No match for “\(query)” — check the spelling."
            }
        }
    }

    @objc private func ok(_ sender: Any?) {
        weatherSettings.enabled = weatherCheck.state == .on
        if let place = pendingPlace {
            weatherSettings.locationName = place.name
            weatherSettings.latitude = place.latitude
            weatherSettings.longitude = place.longitude
        }
        weatherSettings.useFahrenheit = fahrenheitRadio.state == .on
        weatherSettings.save()
        tournamentSettings.enabled = tournamentsCheck.state == .on && weatherSettings.enabled
        tournamentSettings.windowMonths = Self.tournamentWindowChoices[max(0, tournamentsWindowPopup.indexOfSelectedItem)]
        tournamentSettings.save()
        drillSettings.drillEnabled = drillCheck.state == .on
        drillSettings.drillLevel = Self.drillLevelChoices[max(0, drillLevelPopup.indexOfSelectedItem)]
        drillSettings.save()
        themeSettings.appearance = Self.appearances[max(0, appearancePopup.indexOfSelectedItem)]
        themeSettings.rotationEnabled = rotationCheck.state == .on
        themeSettings.rotationMinutes = Self.rotationIntervals[
            max(0, rotationIntervalPopup.indexOfSelectedItem)
        ]
        let selectedThemes = rotationAppearanceChecks.compactMap { button -> AppearancePreset? in
            guard button.state == .on, let raw = button.identifier?.rawValue else { return nil }
            return AppearancePreset(rawValue: raw)
        }
        themeSettings.rotationPresets = selectedThemes.isEmpty ? [themeSettings.appearance] : selectedThemes
        themeSettings.save()
        matchSettings.format = Self.formatChoices[max(0, formatPopup.indexOfSelectedItem)]
        matchSettings.profile = Self.profiles[max(0, profilePopup.indexOfSelectedItem)].rawValue
        matchSettings.save()
        let chosenSource = pictureSources[max(0, pictureSourcePopup.indexOfSelectedItem)]
        // Keep a saved Photos choice while the helper is missing. It plays as
        // online photos and comes back if the helper is reinstalled.
        let keepSavedPhotos = pictureSettings.pictureSource == .photos
            && !pictureSources.contains(.photos) && chosenSource == .online
        if !keepSavedPhotos { pictureSettings.source = chosenSource.rawValue }
        pictureSettings.save()
        motionSettings.courtMotion = Self.motionChoices[max(0, motionPopup.indexOfSelectedItem)]
        motionSettings.save()
        renderSettings.fullResolution = fullResolutionCheck.state == .on
        renderSettings.save()
        onAppearanceChanged?(themeSettings.appearance)
        dismiss(.OK)
    }

    private func showPhotosHelperStatus() {
        photosStatusLabel.stringValue = photosManifest()?.summary
            ?? (pictureSettings.photosFolderBookmark == nil
                ? "Open Pickleball Photos and choose an album from its menu bar icon, then click Choose Pickleball Photos Folder…."
                : "Open Pickleball Photos and choose an album from its menu bar icon.")
        updateEnabledState()
    }

    /// The export manifest, from the chosen folder or else the pre-2.9 export.
    private func photosManifest() -> PhotosBridgeManifest? {
        if let bookmark = pictureSettings.photosFolderBookmark,
           let url = HelperPictureProvider.resolve(bookmark: bookmark) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let manifest = PhotosBridge.loadManifest(from: url) { return manifest }
        }
        return PhotosBridge.loadManifest(from: PhotosBridge.legacyBridgeDirectory())
    }

    private func refreshPictureStatus() {
        switch pictureSources.contains(pictureSettings.pictureSource) ? pictureSettings.pictureSource : .online {
        case .online:
            photosStatusLabel.stringValue = "Random online photos with an offline bundled fallback."
        case .photos:
            showPhotosHelperStatus()
        case .folder:
            updateFolderStatus()
        }
    }

    private func updateFolderStatus() {
        guard let bookmark = pictureSettings.folderBookmark else {
            photosStatusLabel.stringValue = "Choose a folder of local images. Access stays on this Mac."
            return
        }
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) else {
            photosStatusLabel.stringValue = "The selected folder is no longer available; choose it again."
            return
        }
        photosStatusLabel.stringValue = "Using \(url.lastPathComponent). Photos are not copied or uploaded."
    }

    @objc private func cancel(_ sender: Any?) {
        dismiss(.cancel)
    }

    private func dismiss(_ code: NSApplication.ModalResponse) {
        if let parent = window.sheetParent {
            parent.endSheet(window, returnCode: code)
        } else {
            window.orderOut(nil)   // standalone test host
        }
    }
}
