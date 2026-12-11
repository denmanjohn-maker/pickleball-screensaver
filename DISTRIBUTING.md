# Distributing the screensaver

## Cutting a release

Releases are built and published automatically by
[.github/workflows/release.yml](.github/workflows/release.yml) whenever a
new `vX.Y` or `vX.Y.Z` tag is pushed. The packages are signed and notarized.
The publishing job waits for the macOS build, uploads a draft, and makes it
public only after all uploads succeed.

1. Bump `CFBundleShortVersionString` in `PickleballScreensaver/Info.plist`.
   Use a fresh version higher than the previous release; the workflow fails
   if the tag and the version disagree.
2. Commit to `main`, then:

   ```sh
   git tag v1.9
   git push origin v1.9
   ```

3. After the build, notarization and uploads succeed, the release appears at
   https://github.com/denmanjohn-maker/pickleball-screensaver/releases
   with four assets: versioned ZIP/DMG plus versionless
   `PickleballScreensaver.zip` / `PickleballScreensaver.dmg`. Versionless names
   keep the download page's `releases/latest/download/...` URLs stable across
   versions.

You can also run **Release** manually from the Actions tab as a build-only
dry run. It uploads artifacts without creating a release, **even if you
select a tag**.

Do not reuse existing tags. An existing release or draft for the tag stops
publication without replacing any assets. If an upload fails after creating a
draft, inspect and explicitly remove that failed draft before retrying the
failed job; nothing is silently overwritten.

### One-time GitHub setup

The workflow needs these repository secrets
(**Settings → Secrets and variables → Actions**):

| Secret | Value |
|---|---|
| `APPLE_CERT_APPLICATION_P12` | base64 of your Developer ID **Application** certificate exported as `.p12` |
| `APPLE_CERT_INSTALLER_P12` | base64 of your Developer ID **Installer** certificate exported as `.p12` |
| `APPLE_CERT_PASSWORD` | the password you set when exporting the `.p12` files |
| `APPLE_SIGN_ID` | `Developer ID Application: Your Name (TEAMID)` |
| `APPLE_INSTALLER_SIGN_ID` | `Developer ID Installer: Your Name (TEAMID)` |
| `APPLE_ID` | the Apple ID email for notarization |
| `APPLE_TEAM_ID` | your 10-character team ID |
| `APPLE_APP_PASSWORD` | an [app-specific password](https://account.apple.com) for that Apple ID |

To produce the cert values: in **Keychain Access**, select the certificate
(with its private key), File → Export Items… as `.p12` with a password, then
`base64 -i cert.p12 | pbcopy`. Find your identity strings with
`security find-identity -v -p codesigning` (Application) and
`security find-identity -v` (Installer). Export both certificates with the
same password, or store them separately and adjust the workflow.

The workflow checks notarization credentials before importing certificates or
building. If Apple returns HTTP 401 ("Invalid credentials"), verify that
`APPLE_ID` and `APPLE_TEAM_ID` match your developer account, generate a new
app-specific password at https://account.apple.com, and update the repository's
`APPLE_APP_PASSWORD` secret. Use an app-specific password, not your Apple ID
login password. Apple revokes app-specific passwords when the account password
is changed or reset. Retry the failed release after correcting the secrets;
rebuilding or changing the signing certificates does not fix this error.

The download page at
https://pickleball-screensaver.pages.jdtechprojects.net/ (custom domain set by `docs/CNAME`) is GitHub Pages
serving the `docs/` folder — enable it once under **Settings → Pages →
Deploy from a branch → `main` / `docs`**.

## Build a release zip

```sh
make dist
```

This builds a universal (Apple Silicon + Intel) `PickleballScreensaver.saver`,
ad-hoc signs it, and produces `PickleballScreensaver-<version>.zip`. Bump
`CFBundleShortVersionString` in `PickleballScreensaver/Info.plist` for each
release.

Share the zip however you like (GitHub Releases is the usual choice).

## What recipients do (zip)

1. Unzip and double-click `PickleballScreensaver.saver`. macOS asks whether to
   install for the current user or all users.
2. Open **System Settings → Screen Saver** and select it.

## Build a pkg-in-dmg instead

If you'd rather ship a standard macOS installer experience (double-click,
Installer.app walks them through it, no manual drag-and-drop) instead of a
raw `.saver` file:

```sh
make dmg
```

This builds the signed `.saver` and the **Pickleball Photos** menu bar helper,
then wraps them in a product installer (`PickleballScreensaver-<version>.pkg`,
laid out by `installer/Distribution.xml`) with two choices:

- **Pickleball Screensaver** (required) goes to `/Library/Screen Savers` for
  every user on the Mac.
- **Pickleball Photos** (selected by default, can be unchecked) goes to
  `/Applications`. Its postinstall script opens it for the logged-in user so
  the menu bar icon and the Photos access prompt appear right away.

The helper exists because a `.saver` runs inside Apple's `legacyScreenSaver`
host, and Photos privacy checks that host, so the screen saver can't be granted
Photos access itself. The helper exports the chosen album to
`~/Pictures/Pickleball Photos`, the user chooses that folder once in the saver's
Options (a security-scoped bookmark, since the host is sandboxed), and the saver
only offers the Photos source when the helper is installed. It is signed with the hardened runtime and the
`com.apple.security.personal-information.photos-library` entitlement
(`PhotosHelper/PhotosHelper.entitlements`). The pkg is then wrapped in
`PickleballScreensaver-<version>.dmg`, whose notarization covers both bundles.
The `make dist` zip contains only the `.saver`, so zip users don't see the
Photos source. `make pkg` alone stops after the pkg if
you don't need the disk image.

### What recipients do (pkg/dmg)

1. Double-click the `.dmg` to mount it, then double-click the `.pkg` inside.
2. Follow the Installer.app prompts (admin password required, since it
   installs to `/Library/Screen Savers` for every user on the machine). The
   **Installation Type** step lists Pickleball Photos; uncheck it to skip
   Photos album support.
3. Open **System Settings → Screen Saver** and select it.
4. If Pickleball Photos was installed, it asks for Photos access on first
   launch (its only permission; Full Disk Access is not needed). Allow it, then
   choose an album from its menu bar icon; the photos appear in **Pictures ›
   Pickleball Photos**. In the screen saver's **Options…**, set **Picture
   Reveal** to **Photos album (via Pickleball Photos)** and click **Choose
   Pickleball Photos Folder…**, then choose that folder (the panel opens there).

### Signing the pkg itself

`SIGN_ID` (see below) signs the `.saver` bundle, but the outer `.pkg`
installer needs its own signature from a **Developer ID Installer**
certificate — a different certificate type than Developer ID Application,
requested the same way from the [Certificates
page](https://developer.apple.com/account/resources/certificates/list) once
you're enrolled in the Developer Program. Without it, `make pkg`/`make dmg`
produce an *unsigned* pkg — installable, but Gatekeeper will warn (see
below), and it can't be notarized as a pkg.

```sh
make dmg SIGN_ID="Developer ID Application: Your Name (TEAMID)" \
         INSTALLER_SIGN_ID="Developer ID Installer: Your Name (TEAMID)"
```

## Gatekeeper: the ad-hoc-signed zip will be blocked at first

Anything downloaded from the internet is quarantined, and an ad-hoc signature
doesn't satisfy Gatekeeper on someone else's Mac. Recipients will see
*"PickleballScreensaver.saver" can't be opened because Apple cannot verify it*.
They have two ways past it:

- After the blocked attempt, open **System Settings → Privacy & Security**,
  scroll to the Security section, and click **Open Anyway** (macOS 15 asks
  for an admin password).
- Or clear quarantine in Terminal before double-clicking:
  `xattr -dr com.apple.quarantine ~/Downloads/PickleballScreensaver.saver`

Include one of these in your release notes — on macOS 15+ the old
right-click → Open shortcut no longer works.

## Removing the friction: Developer ID + notarization

To make installs "just work" (no warnings), you need a **Developer ID
Application** certificate, which requires the Apple Developer Program
($99/year, https://developer.apple.com/programs/):

1. In Xcode → Settings → Accounts (or the developer portal), create a
   **Developer ID Application** certificate and install it in your keychain.
2. Sign the bundle with it:

   ```sh
   make dist SIGN_ID="Developer ID Application: Your Name (TEAMID)"
   ```

   This signs with the hardened runtime and a secure timestamp, both required
   for notarization.
3. Store your notarization credentials once
   (app-specific password from https://account.apple.com):

   ```sh
   xcrun notarytool store-credentials pickleball \
     --apple-id you@example.com --team-id TEAMID
   ```

4. Notarize the zip and wait for approval (usually a couple of minutes):

   ```sh
   xcrun notarytool submit PickleballScreensaver-<version>.zip \
     --keychain-profile pickleball --wait
   ```

5. Staple the ticket to the bundle and re-zip, so it verifies even offline:

   ```sh
   xcrun stapler staple PickleballScreensaver.saver
   ditto -c -k --keepParent PickleballScreensaver.saver \
     PickleballScreensaver-<version>.zip
   ```

Ship that final zip. Recipients just double-click — no warnings.
