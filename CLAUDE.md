# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build commands

```sh
make                    # build PickleballScreensaver.saver
make install            # install to ~/Library/Screen Savers
make clean              # remove the build artifact
make test               # deterministic engine and projection regression checks
make helper             # build the Pickleball Photos menu bar helper (build/Pickleball Photos.app)
make install-helper     # copy the helper to /Applications and open it
make pkg                # product installer: required saver + opt-out Photos helper
```

The project uses `swiftc` directly via Makefile. `scripts/tests/run.sh` builds
and runs the regression executables; pass `--engine-only`, `--camera-only`,
`--art-only`, `--preview-only`, `--release-only`, or `--website-only` for a
focused check. Website checks exercise the appearance gallery in WebKit at
desktop/mobile sizes and with page JavaScript disabled.

`assets/icon/generate.sh` regenerates `AppIcon.icns`, the System Settings thumbnails, `docs/icon.png` (the download-page nav logo), and the favicons (`docs/favicon.svg`, `favicon-16/32.png`, `apple-touch-icon.png`; `favicon.svg` is a simplified small-size version of `icon.svg`) from the SVG sources in `assets/icon/`. When the favicon changes, bump the `?v=` query on its `<link>` tags in `docs/index.html` so browsers drop their cached copy. Edit the SVGs, not the PNGs/icns — the rasterized files are derived. macOS only (swiftc + iconutil).

`node scripts/og/render.js` regenerates `docs/og.jpg` (the 1200x630 social preview) from
`assets/og/og.html` using the preinstalled Playwright Chromium; it serves repo files to the
page through a Playwright route, so no web server is needed. Edit the HTML, not the JPEG.

## Preview harness

`scripts/preview/main.swift` renders the screensaver offscreen to numbered PNGs so animation changes can be reviewed without installing the saver. Build and run from the repo root (asset loading falls back to CWD-relative paths):

```sh
swiftc -sdk "$(xcrun --show-sdk-path)" -target "$(uname -m)-apple-macos14.0" \
  -framework Cocoa -framework ScreenSaver \
  PickleballScreensaver/*.swift scripts/preview/main.swift -o /tmp/pbpreview
/tmp/pbpreview <outDir> [seconds] [startClock] [flags]
```

`startClock` is the synthetic wall clock in seconds — the turntable spin fires at each minute boundary (55 shows a spin 5 s in; 90 keeps short runs flat). Flags:

- `--seed=N` — deterministic simulation (replays identical rallies each run)
- `--stats` — per-shot log lines plus end-of-run aggregates (rally-length histogram, backhand %, cross-court dink %, ending mix)
- `--sim-only` — run the simulation without rendering; use long durations (600+) with `--stats` for distribution checks
- `--singles` / `--doubles` — force the game format
- `--profile=casual|dink-battle|fast-hands|power-game` — override rally personality
- `--blacklight` — force the neon-on-black theme
- `--appearance=classic|blacklight|living-court|ink-and-paper|rally-painting|picture-reveal|valentines|halloween|christmas|fourth-of-july|holiday-auto|…` —
  override saved Appearance; `--classic` and `--blacklight` remain supported
- `--date=YYYY-MM-DD` — synthetic calendar date (UTC) for the clock, daily drill, and
  Holiday Auto's month (seeded runs otherwise use a fixed October day)
- `--rotation=classic,blacklight,…` / `--rotation-minutes=N` — synthetic appearance rotation
- `--prepare-async` — prepare a new appearance off the main thread and switch when it
  is ready, as a window does (for benches: frames then depend on thread timing). A
  bench prints the frame and cost of each switch in its timed frames (with `--bench-spans`,
  that frame's spans too)
- `--weather=CODE --local-time=HH:MM [--day|--night]` — synthetic atmosphere
- `--widgets[=METRO]` — weather and tournament cards with fixed sample data (no
  network) for a tracked metro (default Dallas); the sample weather leaves the
  atmosphere unchanged
- `--picture=PATH` — image hidden under the Picture Reveal court (default: bundled
  `background.png`; previews never download photos)
- `--force-drop` / `--force-drive` — every third shot is a drop / drive
- `--force-speedup` / `--force-lob` / `--lefty` — force those behaviors (a `--force-lob`
  bench warms up to the next lob, so timing starts with its zoom, and prints how many
  lobs fell in each timed run)
- `--no-runaround` — time-rich backhands are never run around for a forehand
- `--clean` — rallies end on winners only (no scripted errors)
- `--size=WxH` — override the 1280x720 render size
- `--motion=slow|standard|still` — override saved court motion
- `--yaw=N` — hold the scene at N degrees for an occlusion snapshot
- `--frame=N` — write only sampled frame N
- `--sample-every=N` — write every Nth display step (default 2 at 60 fps)
- `--fps=N` — display cadence, 4–240 fps; the simulation always runs at 120 Hz
- `--bench` / `--bench-all` — time `step()` and `draw()` per display step (no PNGs) and
  print mean / p95 / max ms, for one appearance or every appearance. Use
  `--size=3840x2160` for a 4K TV and build with `-O -whole-module-optimization` as
  `make` does; CI prints these tables (informational) on every PR. The first frame
  builds every cache, so it is printed as `cold` and left out of mean / p95 / max.
  `window` is the CPU a window spends per frame (sky + scene + overlay keys); `comp`
  is the background and overlay blits, which a window leaves to Core Animation.
- `--bench-layers` — draw the way the window path does: sky, floor art and scene into
  their own cleared bitmaps (the sky and floor skipped while their layers would be
  hidden); the background, court, lines, sky sprites and overlays are composited, so
  only their cache keys are checked
- `--bench-spans` — also print the mean ms of each `RenderSpan` (fog, weather, court,
  lines, paddles, net decor, …); spans nest, so they don't sum to the passes. Wrap new
  per-frame drawing in `RenderProfiler.measure(_:)` so it shows up here. A `cold spans`
  line splits the first frame (every cache built) the same way, in ms, spans ≥ 1 ms.
- `--bench-warmup=SECONDS` — simulate (no drawing) before timing, e.g. 120 for a long
  Rally Painting game; `--ghosts` keeps the ambient ghosts in a seeded run
- `--reduce-motion` / `--no-reduce-motion` — force macOS Reduce motion (it stops the
  spin, lob zooms, animated skies and ghosts). Benches run with it off unless
  `--reduce-motion` (CI runners have it on); other runs follow the machine's setting
- `--render-scale=N` — bench only: draw into a bitmap N× the view size (0.25–4)
- `--bench-fills` — time one full-screen translucent fill and image blit several ways
  (color spaces; stretched, unscaled, half-pixel and tiled images; RGBA and BGRA bitmaps),
  and small disjoint shapes (rain streaks, firework sparks) as one path or one path each

Seeded previews disable ambient ghosts and use a fixed date, UTC time zone,
Gregorian calendar, and `en_US_POSIX` locale for the clock and daily drill,
making repeated screenshots reproducible across locale settings. Frame selection
is checked against the actual integer display-step count, including fractional
durations. Simulation tunables
are forwarded from the view to `RallyEngine`.

`scripts/preview/appearance-frames.sh <pbpreview> <outDir>` renders one gallery-matched
1920x1080 PNG per appearance with a prebuilt harness (run it from that build's checkout),
and `scripts/preview/imagediff.swift` compares two such directories (changed-pixel share,
max and mean channel delta). On pull requests CI renders both the base branch and the
head, prints the diff and uploads the frames as the `appearance-frames` artifact, so a
rendering change can be checked for unintended visual differences.

`scripts/preview/theme-shots.sh` regenerates the download page's eleven fixed appearance-gallery
screenshots. All but Rally Painting use the same seed and frame; Rally Painting
uses a later frame to show accumulated artwork. All use no-spin framing.
Defaults are seed 42, frame 210 (about 7 seconds), and painting frame 3000
(about 100 seconds). Override with `--seed N`,
`--frame N`, `--painting-frame N`, or `--singles` / `--doubles`. Shots include the
weather and tournament cards (`--widgets`, Dallas sample data); pass
`--widgets METRO` for another tracked metro or `--no-widgets` to leave them out.
macOS only (needs `swiftc` and `sips`).

## Architecture

### Screensaver — `PickleballScreensaver/`

The `.saver` bundle is a shared library loaded by the system screen-saver process. Its entry point is `PickleballScreensaverView.swift` (an `NSView` subclass), which owns the animation loop, camera/projection, and all drawing.

**Simulation** — `RallyEngine.swift` owns the ball, players, rally lifecycle,
and side-out score. Doubles favors cross-court dinks and hands battles; singles
uses passing shots and deeper recovery. Service turns begin on the correct
court, kitchen volleys and follow-through are constrained, and contacts share
an exact ball/paddle pose. Rally scripts shape reachable shots but do not
disable defenders to force winners. Error flights are re-solved to actual
net/wide/long outcomes, and receivers leave clearly outgoing balls.
`step(dt:)` accepts 0–0.25 seconds and accumulates fixed 120 Hz substeps.
Floor crossings use analytic flight times. Read-only `lastContact`,
`contactCount`, and per-display-step `frameEvents` expose exact impacts and
live floor bounces without parsing logs.

**Rendering** — all drawing is done with CoreGraphics. A frame is a cached
static background plus a sky pass (holiday sky, weather, ghosts), a scene pass
(court, net, ball, paddles, effects) and an overlay pass (rail cards, scoreboard,
clock, scanlines). In a window the view composites them as Core Animation layers
(`setUpLayers`): base, court, court lines, overlays and `CompositeSprite`s
(Valentine's bokeh, Halloween's fog) are `contents` images that change only when
their cache key does, moved and faded by the compositor; only the sky, scene and
(for live floor art) floor layers redraw each frame. The floor layer covers the
court's box, its `bounds` origin set so it draws in view coordinates. While the
camera moves (`ImageSlot.settle` returns nil) the court and line layers hide: the
floor layer draws the court surface (and any floor art), the scene pass strokes the
lines, and the glow themes' line glow becomes a reduced-resolution `CompositeSprite`
the compositor stretches. The court's drop shadow is always such a sprite in a
window, never part of the court image (`courtSprites`). A new appearance in a window
is prepared before it is shown: its background, paddle sprites, court surface,
lines and shadow sprite (while the camera is still), sky sprites (Halloween's fog,
Valentine's bokeh) and clock are drawn on a background queue by pure static builders
(`drawBase`, `makePaddleSprite`, `makePaddleShadow`, `drawCourtBody`, `drawCourtLines`,
`makeCourtShadow`, `HolidayEffects.prepareSky`, `drawClock`, projecting through the
`Camera` value) while the current
look stays up; the rail and score read view state, so they are drawn on the main thread
in one of the waiting frames with the new theme swapped in (`prerenderOverlays`); a prepared
image is kept only if its key still matches, and `step` switches once they
are ready (`prepareAppearance` / `finishPreparation`); keep those builders free of
view state. The preview harness and tests have no window and
draw all passes into one context in `draw(_:)`, through the same caches, sprites
included; `--bench-layers` times the window's split. `RenderCache.swift` holds the offscreen
bitmap helpers, `ImageSlot` (one cached image per key; `settle` draws directly
while the key changes every frame, as during spins and lob zooms), and
`FrameGovernor`, which lowers the sky/scene `contentsScale` in steps (1.0 → 0.5 of
backing, never below 1080 rows) only while the measured draw time or frame
interval misses 60 fps, and restores it when there is headroom.
`RenderSettings` (`RenderQuality` = `adaptive`|`full`, hidden `ShowFrameStats`)
pins full resolution or shows a frame-time readout. The court surface, court
lines and net are cached by the projection key; the court's drop shadow, the
paddles' shadows and Christmas bulb halos are pre-blurred sprites instead of live
`setShadow` blurs, and the Halloween moon is drawn into the cached background. Keep new per-frame work out of
`setShadow`/transparency layers, and add static content to a cache slot. A
per-frame image draw is cheap only unscaled, on whole device pixels and at alpha 1
(CoreGraphics' copy path, ~0.5 ms per megapixel at 4K): a global alpha, a sub-pixel
offset or a stretch makes it slower than a translucent fill (~2.5 ms/Mpx; see
`--bench-fills`). So the Halloween fog is a full-width image moved by whole pixels,
the Christmas bulb halos are pre-rendered at 16 opacities, and the static weather
tints (fog haze, storm dimming) are part of the cached background. The rail cards'
drop shadows are a quarter-scale overlay image under the rail (`rail-shadow`; one-context drawing stretches it once when
built), and
the rail and score images are cropped to what they draw (`RenderCache.crop`); bound
any transparency layer with a clip, or its shadow blurs the whole bitmap. Large
translucent shapes whose only motion is position or opacity belong in a
`CompositeSprite`, not a pass. Stroke or fill small disjoint shapes one path at a
time when together they would span much of the screen: CoreGraphics rasterizes a
path over its bounding box (see `--bench-fills`'s `paths` line). The view
renders a perspective-projected pickleball court with animated paddles, a
scoreboard, and a left-rail widget stack. The clock and TEAM A/B labels use Monoton, the
download page's brand face: `BrandFont.swift` registers the bundled
`Resources/Monoton-Regular.ttf` for the process (falling back to SF Rounded).
Each `Theme` carries a `clockGradient` and optional `clockGlow`; Classic uses
the site's sunset brand gradient and pink glow, other appearances complementary ones. `AppearancePreset.swift` defines the
thirteen mutually exclusive choices and their `Theme` palettes. Holiday Auto
resolves by month (Feb/Jul/Oct/Dec → Love Match/Star-Spangled Smash/Haunted
Court/Candy Cane Classic, else Classic); the view keeps `selectedPreset` and the
drawn `appearancePreset`, re-resolving at minute boundaries and on `previewDate`. The Appearance and
game format are chosen in Options (`ThemeSettings` / `MatchSettings`, existing
keys `Theme` / `GameFormat`).

`AppearanceRotation.swift` owns a stable elapsed-time rotation schedule; the
view applies selected presets without reseeding the rally.

**Artwork** — `ArtEffects.swift` owns bounded ripple/halo lifetimes and
court-space brushstrokes. The view adapts the engine's ordered `frameEvents`
once after each step; drawing never advances artwork or gameplay. Living Court
uses exact live bounce/contact positions. Rally Painting retains strokes across
rallies, dissolves a finished game over two seconds, and caps history at 96
strokes of 128 points. Finished strokes are kept in one court-sized bitmap
(`PaintBake`), added to as strokes finish and rebuilt on a background queue when
older strokes start to dissolve (in line in previews, so frames repeat); the stroke
being painted and dissolving ones draw live, and a whole game's dissolve fades the
bitmap. Projection-keyed path caches follow resize and rotation.
`ArtTextures.swift` supplies deterministic paper grain, court-space watercolor
washes/fibers, and the ink trail. Its noise is independent of simulation
randomness. `PictureReveal.swift` owns Picture Reveal: a court-space gray mask
the ball's ground track erases during live play, warped with the photo onto the
projected court by Core Image (cached per mask revision/projection). In a window the
photos are instead composited flat in court space (`layerImages`, recomposed only when
the mask changes) as `CompositeSprite`s with a `transform` from `RenderCache.quadTransform`,
so Core Animation does the perspective warp and camera motion costs no CPU. A game end
shows the full photo; the next game's first contact swaps in a queued photo from
`PictureProvider` (Picsum), `HelperPictureProvider` (a Photos album exported by
the Pickleball Photos helper), or `FolderPictureProvider` (security-scoped local
bookmarks). Photos are never
copied or uploaded and decoding stays off the render thread. Appearance changes,
reseeds, and format changes reset visual history.
`HolidayEffects.swift` owns the four holiday looks: sky decor (hearts, bats and
moon, snow, fireworks), court decals, net decorations, impact bursts, and costumed
ball/trail renderers (Cupid's arrow, eyeball, snowball, bottle rocket; the arrow
and rocket follow the ball's on-screen heading). `HolidayCostumes.swift` renders
each holiday's paddle costume (upside-down heart, jack-o'-lantern, Christmas
tree, stars-and-stripes star) once per theme into a `paddle.png`-sized bitmap
that keeps the sprite's handle, so the grip pivot and face-center contact are
unchanged; holidays also rename TEAM A/B (`Holiday.teamNames`). HolidayEffects
reads the same `ArtFrame` events, uses its own SplitMix64
RNG (never the rally RNG), caps sky/burst/firework counts, and freezes the sky
under Reduce motion.

Framing is cached for the whole rotation envelope; sprites and trails are
layered relative to the camera's side of the net. Team colors are stable
across rotations. `MotionSettings` persists `CourtMotion` (`slow`, `standard`,
or `still`) and the view also honors macOS Reduce motion. Animation dt uses
system uptime; wall-clock time only schedules the minute-boundary spin.
High lobs use a flight-aware, eased zoom; Reduce motion uses fixed extra headroom.
`Atmosphere.swift` maps time-of-day and Open-Meteo WMO conditions to restrained
background tint, haze, clouds, rain, or snow; gameplay and court colors do not change.

**Widget rail** — the left rail shows weather, tournaments, and drill of the day. Each card is toggled from the Options sheet and drawn each frame from a cached snapshot. The clock and stable Team A/Team B score sit below the court.

**Providers** — asynchronous providers are called from `animateOneFrame`. Network providers self-throttle using a `nextFetch: TimeInterval` sentinel so they never block the render loop:
- `WeatherProvider` — fetches Open-Meteo every 30 min (2 min retry). No API key.
- `TournamentProvider` — fetches pickleballtournamentapi.com every hour (10 min retry). Matches the weather city to the nearest of 25 hard-coded US metros; shows an "unsupported region" message if the city is >60 miles from any of them. No API key.
- `PictureProvider`, `HelperPictureProvider`, and `FolderPictureProvider` — one queued image at a time for Picture Reveal.

### Pickleball Photos helper — `PhotosHelper/`

The saver can't use PhotoKit: macOS runs it inside Apple's sandboxed
`legacyScreenSaver` host, and Photos privacy (TCC) checks that host, which has no
usage string, so access is denied silently and the saver never appears under
Privacy & Security → Photos. `PhotosHelper/` is a separate `LSUIElement` menu bar
app (`com.pickleball.screensaver.photos-helper`, installed to `/Applications` by
the pkg's opt-out choice). It asks for Photos access, lets the user pick an album,
and `AlbumExporter` writes up to 500 of the album's newest images as metadata-free
2048 px JPEGs (hashed names) plus `manifest.json` into the host's container:
`~/Library/Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data/Library/Application Support/Pickleball Photos/`.
It re-syncs on `PHPhotoLibraryChangeObserver` changes and registers itself as a
login item (`SMAppService`). It needs exactly two permissions, requested up front
at launch and listed in its menu's Permissions section: Photos, and macOS 14+ App
Data protection ("access data from other apps") for writing into the host's
container. A denied App Data answer has no System Settings switch, so **Allow
Access to Screen Saver Folder…** runs `tccutil reset SystemPolicyAppData` for the
helper's bundle id only (reporting a failed reset in the menu) and asks again; if the
retry is still refused it relaunches the helper once (`RelaunchedForFolderAccess`),
since macOS may not ask a process it already refused. Folder probe failures and resets
are logged under subsystem `com.pickleball.screensaver.photos-helper`. Ad-hoc signed
builds (`SIGN_ID=-`) may never get the App Data prompt; ship with a Developer ID
`SIGN_ID`. Never require Full Disk Access. `PickleballScreensaver/PhotosBridge.swift` is
compiled into both targets. It holds the paths, the manifest format (written
last, atomically) and `isHelperInstalled`. The saver offers the Photos source
only when the helper is installed. A saved Photos choice plays as online photos
until the helper returns. `HelperPictureProvider` re-reads the manifest at most
once a minute. The saver links no Photos framework.

`installer/Distribution.xml` lays out `make pkg`'s product installer
(`customize="always"`: the screensaver is required, the helper is selected by
default). `installer/helper-scripts/postinstall` opens the helper for the console user.

**Settings** — all user preferences are stored in `ScreenSaverDefaults` under module `com.pickleball.screensaver`. Settings structs include rotation choices, the named `MatchProfile`, picture source, weather, tournaments, drills, and motion. `ConfigureSheetController` in `ConfigureSheet.swift` is a programmatic `NSPanel` (no XIB).

**Geocoding** — `GeocodingClient` in `WeatherProvider.swift` calls the Open-Meteo geocoding API to resolve city names to lat/lon; it is only used from the configure sheet's "Look Up" button.

**Drills** — `PickleballDrills.swift` decodes `Resources/drills.json` and picks a deterministic daily drill based on the day-of-year.

## External APIs

| Service | URL | Key required |
|---|---|---|
| Weather | `https://api.open-meteo.com/v1/forecast` | No |
| Geocoding | `https://geocoding-api.open-meteo.com/v1/search` | No |
| Tournaments | `https://pickleballtournamentapi.com/api/tournaments` | No |
| Picture Reveal photos | `https://picsum.photos/seed/<random>/640/1408` | No |
