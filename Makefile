BUNDLE     = PickleballScreensaver.saver
CONTENTS   = $(BUNDLE)/Contents
MACOS_DIR  = $(CONTENTS)/MacOS
RES_DIR    = $(CONTENTS)/Resources
BINARY     = $(MACOS_DIR)/PickleballScreensaver
SOURCES    = $(wildcard PickleballScreensaver/*.swift)
PLIST_SRC  = PickleballScreensaver/Info.plist
RESOURCES  = PickleballScreensaver/Resources/paddle.png \
             PickleballScreensaver/Resources/background.png \
             PickleballScreensaver/Resources/thumbnail.png \
             PickleballScreensaver/Resources/thumbnail@2x.png \
             PickleballScreensaver/Resources/drills.json \
             PickleballScreensaver/Resources/AppIcon.icns \
             PickleballScreensaver/Resources/Monoton-Regular.ttf \
             PickleballScreensaver/Resources/OFL-Monoton.txt
SDK        = $(shell xcrun --show-sdk-path)
# Universal binary so the saver runs on both Apple Silicon and Intel Macs.
ARCHS      = arm64 x86_64
BUILD_DIR  = build
ARCH_BINS  = $(foreach arch,$(ARCHS),$(BUILD_DIR)/$(arch)/PickleballScreensaver)
INSTALL_DIR = $(HOME)/Library/Screen\ Savers

VERSION    = $(shell /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" $(PLIST_SRC))
BUILD_NUMBER = $(shell /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" $(PLIST_SRC))

# Pickleball Photos: the menu bar helper that exports a Photos album for
# Picture Reveal (a .saver can't be granted Photos access itself). The app
# name has a space, so make tracks it through a stamp file and recipes quote it.
HELPER_NAME    = Pickleball Photos
HELPER_APP     = $(BUILD_DIR)/$(HELPER_NAME).app
HELPER_STAMP   = $(BUILD_DIR)/helper.stamp
HELPER_SOURCES = $(wildcard PhotosHelper/*.swift) PickleballScreensaver/PhotosBridge.swift
HELPER_PLIST   = PhotosHelper/Info.plist
HELPER_ENTITLEMENTS = PhotosHelper/PhotosHelper.entitlements
HELPER_ARCH_BINS = $(foreach arch,$(ARCHS),$(BUILD_DIR)/helper-$(arch)/PickleballPhotos)
HELPER_PKG_ID  = com.pickleball.screensaver.photos-helper.pkg
HELPER_INSTALL_DIR = /Applications
BRIDGE_DIR     = $(HOME)/Library/Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data/Library/Application Support/$(HELPER_NAME)
DIST_ZIP   = PickleballScreensaver-$(VERSION).zip
# Override for notarized releases, e.g. make dist SIGN_ID="Developer ID Application: Your Name (TEAMID)"
SIGN_ID   ?= -

PKG        = PickleballScreensaver-$(VERSION).pkg
DMG        = PickleballScreensaver-$(VERSION).dmg
PKG_ROOT   = pkgroot
PKG_PARTS  = pkgparts
DMG_ROOT   = dmgroot
PKG_ID     = com.pickleball.screensaver.pkg
# Unescaped (used only inside double-quoted make/shell strings below).
PKG_INSTALL_DIR = /Library/Screen Savers
# Signing the pkg requires a *Developer ID Installer* certificate (distinct
# from Developer ID Application). Leave unset to build an unsigned pkg.
# e.g. make pkg INSTALLER_SIGN_ID="Developer ID Installer: Your Name (TEAMID)"
INSTALLER_SIGN_ID ?=

.PHONY: all clean install uninstall dist pkg dmg test helper install-helper

all: $(BUNDLE)

test:
	bash scripts/tests/run.sh

$(BUILD_DIR)/%/PickleballScreensaver: $(SOURCES)
	@mkdir -p $(dir $@)
	swiftc \
		-sdk "$(SDK)" \
		-target "$*-apple-macos14.0" \
		-framework Cocoa \
		-framework ScreenSaver \
		-O -whole-module-optimization \
		-module-name PickleballScreensaver \
		$(SOURCES) \
		-emit-library \
		-Xlinker -bundle \
		-o "$@"

$(BUILD_DIR)/helper-%/PickleballPhotos: $(HELPER_SOURCES)
	@mkdir -p $(dir $@)
	swiftc \
		-sdk "$(SDK)" \
		-target "$*-apple-macos14.0" \
		-framework Cocoa \
		-framework Photos \
		-framework ServiceManagement \
		-module-name PickleballPhotos \
		$(HELPER_SOURCES) \
		-o "$@"

helper: $(HELPER_STAMP)

# Ad-hoc signed so a local build launches; `make pkg` re-signs for release.
$(HELPER_STAMP): $(HELPER_ARCH_BINS) $(HELPER_PLIST) $(HELPER_ENTITLEMENTS) $(PLIST_SRC) PickleballScreensaver/Resources/AppIcon.icns
	rm -rf "$(HELPER_APP)"
	mkdir -p "$(HELPER_APP)/Contents/MacOS" "$(HELPER_APP)/Contents/Resources"
	lipo -create $(HELPER_ARCH_BINS) -output "$(HELPER_APP)/Contents/MacOS/$(HELPER_NAME)"
	cp $(HELPER_PLIST) "$(HELPER_APP)/Contents/Info.plist"
	cp PickleballScreensaver/Resources/AppIcon.icns "$(HELPER_APP)/Contents/Resources/"
	/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(VERSION)" "$(HELPER_APP)/Contents/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(BUILD_NUMBER)" "$(HELPER_APP)/Contents/Info.plist"
	codesign --force --sign - --entitlements $(HELPER_ENTITLEMENTS) "$(HELPER_APP)"
	@touch $@
	@echo "Built $(HELPER_APP)"

$(BUNDLE): $(ARCH_BINS) $(PLIST_SRC) $(RESOURCES)
	@mkdir -p $(MACOS_DIR) $(RES_DIR)
	lipo -create $(ARCH_BINS) -output "$(BINARY)"
	@cp $(PLIST_SRC) $(CONTENTS)/Info.plist
	@cp $(RESOURCES) $(RES_DIR)/
	@/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable PickleballScreensaver"       $(CONTENTS)/Info.plist
	@/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.pickleball.screensaver"  $(CONTENTS)/Info.plist
	@/usr/libexec/PlistBuddy -c "Set :CFBundleName PickleballScreensaver"             $(CONTENTS)/Info.plist
	@echo "Built $(BUNDLE)"

install: $(BUNDLE)
	@mkdir -p $(INSTALL_DIR)
	cp -r $(BUNDLE) $(INSTALL_DIR)/
	@echo "Installed to $(INSTALL_DIR)/$(BUNDLE)"
	@echo "Open System Settings → Screen Saver to enable it."

# Local testing of the Photos helper; the pkg installs it for recipients.
install-helper: $(HELPER_STAMP)
	-pkill -x "$(HELPER_NAME)"
	rm -rf "$(HELPER_INSTALL_DIR)/$(HELPER_NAME).app"
	cp -R "$(HELPER_APP)" "$(HELPER_INSTALL_DIR)/"
	open "$(HELPER_INSTALL_DIR)/$(HELPER_NAME).app"
	@echo "Installed $(HELPER_INSTALL_DIR)/$(HELPER_NAME).app"
	@echo "note: this copy is ad-hoc signed; if macOS never asks about data from other apps,"
	@echo "note: install a Developer ID signed build (make pkg SIGN_ID=...)."

uninstall:
	rm -rf $(INSTALL_DIR)/$(BUNDLE)
	-pkill -x "$(HELPER_NAME)"
	rm -rf "$(HELPER_INSTALL_DIR)/$(HELPER_NAME).app" "$(BRIDGE_DIR)"
	@echo "Uninstalled."

# Sign and zip the bundle for distribution. Ad-hoc signed by default;
# pass SIGN_ID="Developer ID Application: ..." to sign for notarization.
dist: $(BUNDLE)
ifeq ($(SIGN_ID),-)
	codesign --force --sign - "$(BUNDLE)"
else
	codesign --force --options runtime --timestamp --sign "$(SIGN_ID)" "$(BUNDLE)"
endif
	codesign --verify --verbose=2 "$(BUNDLE)"
	ditto -c -k --keepParent "$(BUNDLE)" "$(DIST_ZIP)"
	@echo "Created $(DIST_ZIP)"

# Build a signed .saver and the Pickleball Photos helper, then wrap them in a
# product installer (installer/Distribution.xml). The screensaver goes to
# /Library/Screen Savers for all users and is required. The helper goes to
# /Applications and is an opt-out choice in Installer's Customize pane.
pkg: $(BUNDLE) $(HELPER_STAMP)
ifeq ($(SIGN_ID),-)
	@echo "warning: ad-hoc signing (SIGN_ID=-). macOS may never show Pickleball Photos'"
	@echo "warning: 'access data from other apps' prompt; pass SIGN_ID=\"Developer ID Application: ...\"."
	codesign --force --sign - "$(BUNDLE)"
	codesign --force --sign - --entitlements $(HELPER_ENTITLEMENTS) "$(HELPER_APP)"
else
	codesign --force --options runtime --timestamp --sign "$(SIGN_ID)" "$(BUNDLE)"
	codesign --force --options runtime --timestamp --entitlements $(HELPER_ENTITLEMENTS) \
		--sign "$(SIGN_ID)" "$(HELPER_APP)"
endif
	codesign --verify --verbose=2 "$(BUNDLE)"
	codesign --verify --strict --verbose=2 "$(HELPER_APP)"
	rm -rf "$(PKG_ROOT)" "$(PKG_PARTS)"
	mkdir -p "$(PKG_ROOT)/saver$(PKG_INSTALL_DIR)" "$(PKG_ROOT)/helper$(HELPER_INSTALL_DIR)" "$(PKG_PARTS)"
	cp -R "$(BUNDLE)" "$(PKG_ROOT)/saver$(PKG_INSTALL_DIR)/"
	cp -R "$(HELPER_APP)" "$(PKG_ROOT)/helper$(HELPER_INSTALL_DIR)/"
	# Install the helper exactly at /Applications, even if a copy exists elsewhere.
	pkgbuild --analyze --root "$(PKG_ROOT)/helper" "$(PKG_PARTS)/helper-components.plist"
	/usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$(PKG_PARTS)/helper-components.plist"
	pkgbuild --root "$(PKG_ROOT)/saver" --identifier $(PKG_ID) --version $(VERSION) \
		--install-location / "$(PKG_PARTS)/PickleballScreensaver-component.pkg"
	pkgbuild --root "$(PKG_ROOT)/helper" --component-plist "$(PKG_PARTS)/helper-components.plist" \
		--scripts installer/helper-scripts --identifier $(HELPER_PKG_ID) --version $(VERSION) \
		--install-location / "$(PKG_PARTS)/PickleballPhotos-component.pkg"
ifeq ($(INSTALLER_SIGN_ID),)
	productbuild --distribution installer/Distribution.xml --package-path "$(PKG_PARTS)" \
		--version $(VERSION) "$(PKG)"
else
	productbuild --distribution installer/Distribution.xml --package-path "$(PKG_PARTS)" \
		--version $(VERSION) --sign "$(INSTALLER_SIGN_ID)" "$(PKG)"
endif
	rm -rf "$(PKG_ROOT)" "$(PKG_PARTS)"
	@echo "Created $(PKG)"

# Wrap the installer package in a disk image for distribution.
dmg: pkg
	rm -rf "$(DMG_ROOT)"
	mkdir -p "$(DMG_ROOT)"
	cp "$(PKG)" "$(DMG_ROOT)/"
	rm -f "$(DMG)"
	hdiutil create -volname "PickleballScreensaver" -srcfolder "$(DMG_ROOT)" \
		-ov -format UDZO "$(DMG)"
	rm -rf "$(DMG_ROOT)"
	@echo "Created $(DMG)"

clean:
	rm -rf $(BUNDLE) $(BUILD_DIR) $(PKG_ROOT) $(PKG_PARTS) $(DMG_ROOT) \
		PickleballScreensaver-*.zip PickleballScreensaver-*.pkg PickleballScreensaver-*.dmg
