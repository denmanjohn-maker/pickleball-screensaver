import ScreenSaver
import AppKit
import QuartzCore

// MARK: - Types

// Ambient wallpaper animation: a paddle or ball drawn over the background
// pattern in the same muted style, fading in, moving/spinning, fading out.
private enum GhostKind { case paddle, ball }

private struct Ghost {
    var kind: GhostKind
    var pos: CGPoint       // screen-space center
    var vel: CGVector      // pts/sec drift (ball rolls; paddle stays put)
    var angle: CGFloat     // current rotation, rad
    var spin: CGFloat      // rad/sec
    var size: CGFloat      // half-height (paddle) / radius (ball), pts
    var t: CGFloat = 0     // elapsed seconds
    var duration: CGFloat  // total lifetime

    // Trapezoid fade: in over the first 20% of life, out over the last 25%
    var alpha: CGFloat {
        let f = t / duration
        return max(0, min(1, min(f / 0.20, (1 - f) / 0.25)))
    }
}

// 3D vector in feet: l = along court length (0 at net), w = across width, y = up
private struct F3 {
    var l: CGFloat, w: CGFloat, y: CGFloat
    static func - (a: F3, b: F3) -> F3 { F3(l: a.l - b.l, w: a.w - b.w, y: a.y - b.y) }
    func dot(_ o: F3) -> CGFloat { l * o.l + w * o.w + y * o.y }
    func cross(_ o: F3) -> F3 {
        F3(l: w * o.y - y * o.w, w: y * o.l - l * o.y, y: l * o.w - w * o.l)
    }
    var length: CGFloat { sqrt(dot(self)) }
    var normalized: F3 { let m = length; return F3(l: l / m, w: w / m, y: y / m) }
}

// MARK: - Screensaver

class PickleballScreensaverView: ScreenSaverView {

    // The rally simulation — ball, players, shots, score. The view only reads
    // its state for drawing and forwards the harness tunables.
    private let engine = RallyEngine()

    // Harness tunables forwarded to the engine (scripts/preview sets these)
    var thirdDriveFrac:  CGFloat { get { engine.thirdDriveFrac }  set { engine.thirdDriveFrac = newValue } }
    var dinkCrossFrac:   CGFloat { get { engine.dinkCrossFrac }   set { engine.dinkCrossFrac = newValue } }
    var endingErrorFrac: CGFloat { get { engine.endingErrorFrac } set { engine.endingErrorFrac = newValue } }
    var leftyProb:       CGFloat { get { engine.leftyProb }       set { engine.leftyProb = newValue } }
    var speedupProbPerDink: CGFloat { get { engine.speedupProbPerDink } set { engine.speedupProbPerDink = newValue } }
    var lobProb:         CGFloat { get { engine.lobProb }         set { engine.lobProb = newValue } }
    var runAroundProb:   CGFloat { get { engine.runAroundProb }   set { engine.runAroundProb = newValue } }
    var simStats: ((String) -> Void)? { get { engine.statsSink } set { engine.statsSink = newValue } }
    func reseed(_ seed: UInt64) { engine.reseed(seed); art.reset(); reveal.reset(); holiday.reset() }
    func setFormat(_ f: GameFormat) { engine.setFormat(f); art.reset(); reveal.reset(); holiday.reset() }

    // Camera — 10 ft behind the near-left court corner (on the center-corner diagonal,
    // extended), looking down 45° at the court center
    private let ftPerX = Court.ftPerX
    private let ftPerZ = Court.ftPerZ
    private let ftPerY = Court.ftPerY
    private let camPitch:    CGFloat = .pi / 4   // downward tilt from horizontal
    private let camBehindFt: CGFloat = 10.0      // horizontal distance beyond the corner

    // Real-world equipment sizes (drawn intentionally oversized for readability)
    private let paddleLenFt: CGFloat = (16.0 / 12.0) * 2.0   // regulation ~16 in, drawn 2x
    private let ballRFt: CGFloat = 0.121 * 3.5               // regulation 1.45 in radius, drawn 3.5x
    private var minBallPx: CGFloat { max(2.0, bounds.height * 0.004) }   // keep the ball visible at the far court

    /// The saved choice; Holiday Auto resolves to a different `appearancePreset` by month.
    private(set) var selectedPreset: AppearancePreset = .classic
    /// The appearance actually drawn.
    private(set) var appearancePreset: AppearancePreset = .classic
    private var appearanceRotation: AppearanceRotationSchedule?
    private let art = ArtEffects()
    private let holiday = HolidayEffects()
    private var artFrameNumber = 0

    // Picture Reveal: hidden photo uncovered by the ball's ground track
    private let reveal = PictureReveal()
    private var pictureProvider: PictureProviding?
    private var pictureSettings = PictureSettings.load()
    private var activePictureSettings: PictureSettings?
    /// Harness override for the bundled stand-in photo (no network in previews).
    var previewPicture: CGImage?
    private var previewWeatherCode: Int?
    private var previewWeatherIsDay: Bool?
    private var previewWeatherMinute: Int?
    private var atmosphereTime: CGFloat = 0

    func setPreviewWeather(code: Int?, isDay: Bool?, localMinute: Int?) {
        previewWeatherCode = code
        previewWeatherIsDay = isDay
        previewWeatherMinute = localMinute
        atmosphereDirty = true
    }

    /// Harness only: show the weather and tournament cards with fixed sample
    /// data for `metro`, with dates counted from `date`. Nothing is fetched.
    func setPreviewWidgets(metro: TournamentMetro, date: Date) {
        var weather = WeatherSettings()
        weather.enabled = true
        weather.locationName = metro.name
        weather.latitude = metro.latitude
        weather.longitude = metro.longitude
        weatherProvider = WeatherProvider(settings: weather, fixedSnapshot: .previewSample)
        var tournaments = TournamentSettings()
        tournaments.enabled = true
        tournamentProvider = TournamentProvider(settings: tournaments, weatherSettings: weather,
                                                fixedSnapshot: .previewSample(metro: metro, from: date))
        atmosphereDirty = true
    }

    // Every drawing color comes from the active appearance's palette.
    private var theme: Theme = .classic

    func applyAppearance(_ preset: AppearancePreset) {
        selectedPreset = preset
        resolveAppearance()
    }

    func applyThemeSettings(_ settings: ThemeSettings, now: TimeInterval) {
        if settings.rotationEnabled,
           let schedule = AppearanceRotationSchedule(
               presets: settings.rotationPresets,
               interval: TimeInterval(settings.safeRotationMinutes * 60),
               startingAt: now,
               initial: settings.appearance
           ) {
            appearanceRotation = schedule
            applyAppearance(schedule.current)
        } else {
            appearanceRotation = nil
            applyAppearance(settings.appearance)
        }
    }

    func setMatchProfile(_ profile: MatchProfile) {
        profile.apply(to: engine)
    }

    func setAppearanceRotation(_ presets: [AppearancePreset], intervalMinutes: Int,
                               startingAt now: TimeInterval) {
        appearanceRotation = AppearanceRotationSchedule(
            presets: presets,
            interval: TimeInterval(max(1, intervalMinutes) * 60),
            startingAt: now,
            initial: appearancePreset
        )
        if let current = appearanceRotation?.current {
            applyAppearance(current)
        }
    }

    func clearAppearanceRotation() {
        appearanceRotation = nil
    }

    /// Re-resolves Holiday Auto against today's month (the preview clock when set).
    private func resolveAppearance() {
        let calendar = previewDate == nil ? Calendar.current : Self.previewCalendar
        let preset = selectedPreset.resolved(on: previewDate ?? Date(), calendar: calendar)
        guard appearancePreset != preset else {
            pendingPreset = nil      // switched back before a preparation finished
            preparation = nil
            return
        }
        guard pendingPreset != preset else { return }
        if (layerMode && hasShownFrame) || preparesAppearanceAsync {
            prepareAppearance(preset)
        } else {
            switchAppearance(to: preset, prepared: nil)
        }
    }

    // MARK: - Preparing an appearance
    // A new appearance's background (a full-screen gradient or wallpaper,
    // 90-180 ms at 4K) and paddle sprites (12-28 ms) are drawn on a background
    // queue while the current one stays on screen, and the switch happens on
    // the first step after they are ready: a rotation, a Holiday Auto month or
    // a new choice in Options then shows no pause for them. A window always
    // prepares this way once it has shown a frame; the preview harness and
    // tests switch at once (so frames repeat) unless `preparesAppearanceAsync`.

    /// What a preparation made, handed from the background queue.
    fileprivate struct PreparedAppearance {
        let preset: AppearancePreset
        let base: CachedImage?
        let baseSize: CGSize
        let baseScale: CGFloat
        let state: AtmosphereState
        let sprites: [Int: CGImage]
        let shadows: [Int: (image: CGImage, pad: CGFloat)]
        /// The paddle sprites' smaller copies, at the levels the current look uses.
        var mips: [Int: CGImage] = [:]
        /// The court surface (without its shadow) and lines for `projection`.
        var court: (projection: Projection, scale: CGFloat, surface: CachedImage, lines: CachedImage)?
        /// The clock for `text` at `size` and `scale`.
        var clock: (size: CGSize, scale: CGFloat, text: String, image: CachedImage)?
        /// The court's drop shadow sprite for `projection` (a window only).
        var courtShadow: (projection: Projection, scale: CGFloat, image: CachedImage)?
        /// The holiday's sky sprites (a window only).
        var sky: HolidayEffects.PreparedSky?
    }

    fileprivate final class PreparationBox {
        private let lock = NSLock()
        private var result: PreparedAppearance?
        func put(_ value: PreparedAppearance) { lock.lock(); result = value; lock.unlock() }
        func take() -> PreparedAppearance? {
            lock.lock(); defer { lock.unlock() }
            let value = result
            result = nil
            return value
        }
    }

    private static let prepareQueue = DispatchQueue(label: "com.pickleball.screensaver.prepare",
                                                    qos: .userInitiated)
    /// Harness only: prepare appearances off the main thread as a window does.
    var preparesAppearanceAsync = false
    private var hasShownFrame = false
    private var pendingPreset: AppearancePreset?
    private var preparation: PreparationBox?
    /// The scale the background was last drawn at (the backing scale in a window).
    private var lastBaseScale: CGFloat?

    private func prepareAppearance(_ preset: AppearancePreset) {
        pendingPreset = preset
        let box = PreparationBox()
        preparation = box
        let theme = preset.theme
        let state = atmosphere ?? currentAtmosphere()
        let rect = bounds
        let scale = lastBaseScale ?? backingScale
        let paddle = Self.paddleImage
        let mipKeys = Array(paddleMipCache.keys)
        // The court and lines, when the camera is still and they are drawn as
        // images without their shadow (a window); otherwise the switch frame
        // builds them, as before.
        var courtJob: (projection: Projection, camera: Camera, corners: [CGPoint], scale: CGFloat,
                       surfaceArea: CGRect, linesArea: CGRect, glowBlur: CGFloat)?
        if let request = lastCourtRequest, !request.shadow, !courtSlot.bypassed {
            let corners = courtCorners
            let blur = bounds.height * 0.012 * theme.glowStrength
            courtJob = (projection, camera, corners, request.scale, region(corners, margin: 2),
                        region(corners, margin: blur * 2.5 + 4), blur)
        }
        // The clock, for the minute it is now.
        var clockJob: (scale: CGFloat, time: String, date: String)?
        if let overlayScale = lastOverlayScale {
            let text = clockStrings(at: previewDate ?? Date())
            clockJob = (overlayScale, text.time, text.date)
        }
        // The court's shadow sprite and the holiday's sky sprites, when a
        // window composites them; else they are drawn with the court and sky.
        var shadowJob: (projection: Projection, quad: CGPath, height: CGFloat, scale: CGFloat)?
        var skyJob: (holiday: Holiday, bounds: CGRect, scale: CGFloat)?
        if let compositeScale = lastCompositeScale {
            if !courtSlot.bypassed {
                shadowJob = (projection, Self.closedPath(courtCorners), bounds.height, compositeScale)
            }
            if let h = preset.holiday, Self.showsHolidaySky(preset: preset, theme: theme) {
                skyJob = (h, bounds, compositeScale)
            }
        }
        let courtWork = courtJob, clockWork = clockJob, shadowWork = shadowJob, skyWork = skyJob
        Self.prepareQueue.async {
            let base = RenderCache.render(rect, scale: scale) {
                PickleballScreensaverView.drawBase($0, rect: rect, theme: theme, preset: preset, state: state)
            }
            var sprites: [Int: CGImage] = [:]
            var shadows: [Int: (image: CGImage, pad: CGFloat)] = [:]
            if let paddle {
                for (key, facing) in [(0, CGFloat(1)), (1, CGFloat(-1))] {
                    let sprite = PickleballScreensaverView.makePaddleSprite(base: paddle, theme: theme, preset: preset, facing: facing)
                    sprites[key] = sprite
                    shadows[key] = PickleballScreensaverView.makePaddleShadow(sprite)
                }
            }
            var prepared = PreparedAppearance(preset: preset, base: base, baseSize: rect.size, baseScale: scale,
                                              state: state, sprites: sprites, shadows: shadows)
            for key in mipKeys {
                if let sprite = sprites[key & 1],
                   let mip = PickleballScreensaverView.makePaddleMip(sprite, height: key >> 1) {
                    prepared.mips[key] = mip
                }
            }
            if let job = courtWork {
                let project = { (wx: CGFloat, wz: CGFloat, wy: CGFloat) -> CGPoint in
                    job.camera.point(job.projection, wx, wz, wy)
                }
                let decor = HolidayEffects()
                let surface = RenderCache.render(job.surfaceArea, scale: job.scale) {
                    PickleballScreensaverView.drawCourtBody($0, corners: job.corners, theme: theme, preset: preset,
                                                            decor: decor, project: project)
                }
                let lines = RenderCache.render(job.linesArea, scale: job.scale) {
                    PickleballScreensaverView.drawCourtLines($0, corners: job.corners, theme: theme, glow: true,
                                                             glowBlur: job.glowBlur, glowClip: job.linesArea,
                                                             project: project)
                }
                if let surface, let lines {
                    prepared.court = (job.projection, job.scale, surface, lines)
                }
            }
            if let job = clockWork,
               let clock = RenderCache.render(PickleballScreensaverView.clockArea(rect), scale: job.scale, {
                   PickleballScreensaverView.drawClock($0, rect: rect, time: job.time, date: job.date,
                                                       theme: theme, preset: preset,
                                                       mask: { PickleballScreensaverView.makeTextMask($0, size: $1, scale: $2) })
               }) {
                prepared.clock = (rect.size, job.scale, job.time + "|" + job.date, clock)
            }
            if let job = shadowWork,
               let shadow = PickleballScreensaverView.makeCourtShadow(job.quad, viewHeight: job.height, preset: preset,
                                                                      scale: job.scale, draft: false) {
                prepared.courtShadow = (job.projection, job.scale, shadow)
            }
            if let job = skyWork {
                prepared.sky = HolidayEffects.prepareSky(holiday: job.holiday, bounds: job.bounds, scale: job.scale)
            }
            box.put(prepared)
        }
    }

    /// Switches to a prepared appearance once its preparation is done.
    private func finishPreparation() {
        guard let box = preparation, let prepared = box.take() else { return }
        preparation = nil
        guard prepared.preset == pendingPreset else { return }
        pendingPreset = nil
        switchAppearance(to: prepared.preset, prepared: prepared)
    }

    private func switchAppearance(to preset: AppearancePreset, prepared: PreparedAppearance?) {
        pendingPreset = nil
        preparation = nil
        appearancePreset = preset
        theme = preset.theme
        art.reset()
        reveal.reset()
        holiday.reset()
        // Photos are downloaded only by the full-screen saver, never previews.
        rebuildPictureProvider()
        ghosts.removeAll()
        cacheGeneration += 1      // every cached image depends on the palette
        tintedPaddleCache.removeAll()
        paddleShadowCache.removeAll()
        paddleMipCache.removeAll()
        if let prepared {
            tintedPaddleCache = prepared.sprites
            paddleMipCache = prepared.mips
            for (key, shadow) in prepared.shadows { paddleShadowCache[key] = shadow }
            // Kept only if the view still has that size, scale and sky;
            // otherwise the next frame draws the background as before.
            if let base = prepared.base {
                baseSlot.store(base, for: BaseKey(generation: cacheGeneration, size: prepared.baseSize,
                                                  scale: prepared.baseScale, period: prepared.state.period,
                                                  condition: prepared.state.condition))
            }
            // Kept only if the camera hasn't moved since, as the clock only
            // for the same size and minute; the next frame asks for these keys.
            if let court = prepared.court, court.projection == projection {
                let key = CourtKey(generation: cacheGeneration, scale: court.scale, projection: court.projection)
                courtSlot.store(court.surface, for: CourtSurfaceKey(court: key, shadow: false))
                courtLinesSlot.store(court.lines, for: key)
            }
            if let shadow = prepared.courtShadow, shadow.projection == projection {
                let key = CourtKey(generation: cacheGeneration, scale: shadow.scale, projection: shadow.projection)
                courtShadowSlot.store(shadow.image, for: CourtShadowKey(court: key, draft: false))
            }
            // Kept by their own keys (the view's size and scale).
            if let sky = prepared.sky { holiday.install(sky) }
            if let clock = prepared.clock, clock.size == bounds.size,
               clock.text == clockText(at: previewDate ?? Date()) {
                clockSlot.store(clock.image, for: overlayCommonKey(bounds, scale: clock.scale) + "|" + clock.text)
            }
            installPreparedOverlays(for: preset)
        } else {
            preparedOverlays = nil
        }
        setNeedsDisplay(bounds)
    }

    // Weather (fetched by WeatherProvider from the animation loop)
    private var weatherProvider: WeatherProvider?

    // Nearby tournaments (fetched by TournamentProvider from the animation loop)
    private var tournamentProvider: TournamentProvider?

    // Drill of the day (deterministic per calendar day)
    private var drillEnabled = true
    private var drillLevel = "all"

    // Shared formatters and accent — the overlays redraw every frame
    private static let previewCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private static func overlayFormatter(_ format: String, calendar: Calendar? = nil) -> DateFormatter {
        let formatter = DateFormatter()
        if let calendar {
            formatter.locale = calendar.locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
        }
        formatter.dateFormat = format
        return formatter
    }

    /// The formatted time and date, re-formatted only when the minute (or the
    /// formatter) changes rather than twice every frame.
    private var clockTextCache: (minute: Int, formatter: ObjectIdentifier, time: String, date: String)?

    private func clockText(at now: Date) -> String {
        let text = clockStrings(at: now)
        return text.time + "|" + text.date
    }

    private func clockStrings(at now: Date) -> (time: String, date: String) {
        let minute = Int((now.timeIntervalSince1970 / 60).rounded(.down))
        let formatter = ObjectIdentifier(timeFmt)
        if let cached = clockTextCache, cached.minute == minute, cached.formatter == formatter {
            return (cached.time, cached.date)
        }
        let time = timeFmt.string(from: now), date = dayFmt.string(from: now)
        clockTextCache = (minute, formatter, time, date)
        return (time, date)
    }

    private var timeFmt = PickleballScreensaverView.overlayFormatter("h:mm a")
    private var dayFmt = PickleballScreensaverView.overlayFormatter("EEEE, MMMM d")
    private var accentYellow: NSColor { theme.accent }

    // Turntable spin — a full 360° yaw of the scene every minute on the minute
    private(set) var courtYaw: CGFloat = 0
    private var spinT: CGFloat = -1       // -1 = idle, else 0..1 progress
    var courtMotion: CourtMotion = .slow {
        didSet { fitCache = nil; spinT = -1; courtYaw = 0 }
    }
    var previewYaw: CGFloat? {
        didSet { if (oldValue == nil) != (previewYaw == nil) { fitCache = nil } }
    }
    var previewDate: Date? {
        didSet {
            // The atmosphere follows the minute, and the harness moves this every frame.
            func minute(_ date: Date?) -> Int? { date.map { Int(($0.timeIntervalSince1970 / 60).rounded(.down)) } }
            if minute(oldValue) != minute(previewDate) { atmosphereDirty = true }
            if selectedPreset == .holidayAuto { resolveAppearance() }
            guard (oldValue == nil) != (previewDate == nil) else { return }
            let calendar: Calendar? = previewDate == nil ? nil : Self.previewCalendar
            timeFmt = Self.overlayFormatter("h:mm a", calendar: calendar)
            dayFmt = Self.overlayFormatter("EEEE, MMMM d", calendar: calendar)
        }
    }
    var ambientEnabled = true
    var rallyEvents: [RallyEvent] { engine.frameEvents }
    var ballPosition: Vec3 { engine.ball }
    private var cameraScale: CGFloat = 1
    private var cameraScaleTarget: CGFloat = 1
    private var lastMinuteMark = -1       // -1 = unseeded (minute 0 is a real value in the harness)

    /// Returns the camera to its launch state: no spin in progress, no lob
    /// zoom, and the next minute boundary seen as launch (no spin). The
    /// benchmark calls this so every appearance measures the same camera path.
    func resetCamera() {
        spinT = -1
        courtYaw = 0
        cameraScale = 1
        cameraScaleTarget = 1
        lastMinuteMark = -1
    }

    // Ambient wallpaper ghosts (paddle spins, ball rolls by at random times)
    private var ghosts: [Ghost] = []
    private var ghostSpawnTimer: CGFloat = .random(in: 3...8)
    private let maxGhosts = 2

    // Tournament card auto-scroll — cycles through pages of fetched entries,
    // fading out/in at each page boundary
    private var tournamentPageIndex = 0
    private var tournamentCycleTimer: CGFloat = 0
    private let tournamentPageInterval: CGFloat = 6.0   // seconds a page is shown
    private let tournamentFadeDuration: CGFloat = 0.6   // seconds faded in/out at each edge

    // Frame timing
    private var lastFrameTime: TimeInterval = 0

    /// Bumped whenever the drawn appearance changes; part of every cache key.
    private var cacheGeneration = 0

    // MARK: - Init

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        animationTimeInterval = 1.0 / 60.0
        wantsLayer = true
        let themeSettings = ThemeSettings.load()
        applyThemeSettings(themeSettings, now: Date().timeIntervalSinceReferenceDate)
        courtMotion = MotionSettings.load().courtMotion
        let matchSettings = MatchSettings.load()
        engine.setFormat(GameFormat(rawValue: matchSettings.format) ?? .doubles)
        matchSettings.matchProfile.apply(to: engine)
        let drillSettings = DrillSettings.load()
        drillEnabled = drillSettings.drillEnabled
        drillLevel = drillSettings.drillLevel
        // Networking stays out of the tiny System Settings preview
        if !isPreview {
            let weatherSettings = WeatherSettings.load()
            if weatherSettings.enabled && weatherSettings.hasLocation {
                weatherProvider = WeatherProvider(settings: weatherSettings)
            }
            let tournamentSettings = TournamentSettings.load()
            if tournamentSettings.enabled && weatherSettings.hasLocation {
                tournamentProvider = TournamentProvider(settings: tournamentSettings, weatherSettings: weatherSettings)
            }
        }

    }

    private func rebuildPictureProvider() {
        guard appearancePreset == .pictureReveal, !isPreview else {
            pictureProvider = nil
            return
        }
        if activePictureSettings != pictureSettings {
            reveal.clearPhotoSource()
            activePictureSettings = pictureSettings
        }
        switch pictureSettings.pictureSource {
        case .online:
            pictureProvider = PictureProvider()
        case .photos:
            // Album photos come from the Pickleball Photos helper. Without it
            // the source isn't offered, and a saved choice falls back to online
            // photos until the helper is installed again.
            // It exports to a folder chosen once in Options; until then, read
            // the pre-2.9 export in the host's container, if there is one.
            if PhotosBridge.isHelperInstalled() {
                pictureProvider = pictureSettings.photosFolderBookmark.flatMap {
                    HelperPictureProvider(bookmark: $0)
                } ?? HelperPictureProvider(directory: PhotosBridge.legacyBridgeDirectory())
            } else {
                pictureProvider = PictureProvider()
            }
        case .folder:
            pictureProvider = pictureSettings.folderBookmark.flatMap {
                FolderPictureProvider(bookmark: $0)
            }
            if pictureProvider == nil { reveal.clearPhotoSource() }
        }
    }

    // MARK: - Projection (look-at pinhole camera behind the near-left corner, AppKit Y-up)

    // Camera position and orthonormal basis (right, up, forward), all in feet
    private lazy var camPos: F3 = {
        let corner = F3(l: -ftPerZ / 2, w: -ftPerX, y: 0)
        let horiz = corner.length + camBehindFt          // horizontal distance to court center
        let dir = corner.normalized                      // center -> corner, on the ground
        return F3(l: dir.l * horiz, w: dir.w * horiz, y: horiz * tan(camPitch))
    }()
    private lazy var camF: F3 = (F3(l: 0, w: 0, y: 0) - camPos).normalized  // at court center
    private lazy var camR: F3 = camF.cross(F3(l: 0, w: 0, y: 1)).normalized
    private lazy var camU: F3 = camR.cross(camF)

    /// The camera as a value, so a background queue can project points
    /// (`prepareAppearance`) without touching the view.
    fileprivate struct Camera {
        let pos: F3, forward: F3, right: F3, up: F3
        let ftPerX: CGFloat, ftPerY: CGFloat, ftPerZ: CGFloat

        func toFeet(_ wx: CGFloat, _ wz: CGFloat, _ wy: CGFloat, cos c: CGFloat, sin s: CGFloat) -> F3 {
            let l = (wz - 0.5) * ftPerZ, w = wx * ftPerX
            guard s != 0 || c != 1 else { return F3(l: l, w: w, y: wy * ftPerY) }
            // Turntable yaw about the court center spins the whole scene coherently
            return F3(l: l * c - w * s, w: l * s + w * c, y: wy * ftPerY)
        }

        // Normalized image-plane coords (x, y) and camera depth for a world point
        func unit(_ wx: CGFloat, _ wz: CGFloat, _ wy: CGFloat,
                  cos c: CGFloat, sin s: CGFloat) -> (x: CGFloat, y: CGFloat, depth: CGFloat) {
            let p = toFeet(wx, wz, wy, cos: c, sin: s) - pos
            let d = p.dot(forward)
            return (p.dot(right) / d, p.dot(up) / d, d)
        }

        /// The view point of a world point under projection `p`.
        func point(_ p: Projection, _ wx: CGFloat, _ wz: CGFloat, _ wy: CGFloat) -> CGPoint {
            let u = unit(wx, wz, wy, cos: p.cosYaw, sin: p.sinYaw)
            return CGPoint(x: p.midX + (p.xOff + p.focal * u.x - p.midX) * p.cameraScale,
                           y: p.midY + (p.yOff + p.focal * u.y - p.midY) * p.cameraScale)
        }
    }
    private lazy var camera = Camera(pos: camPos, forward: camF, right: camR, up: camU,
                                     ftPerX: ftPerX, ftPerY: ftPerY, ftPerZ: ftPerZ)

    // Normalized image-plane coords (x, y) and camera depth for a world point
    private func unitProj(_ wx: CGFloat, _ wz: CGFloat, _ wy: CGFloat,
                          cos c: CGFloat, sin s: CGFloat) -> (x: CGFloat, y: CGFloat, depth: CGFloat) {
        camera.unit(wx, wz, wy, cos: c, sin: s)
    }

    private func unitProj(_ wx: CGFloat, _ wz: CGFloat, _ wy: CGFloat) -> (x: CGFloat, y: CGFloat, depth: CGFloat) {
        let p = projection
        return unitProj(wx, wz, wy, cos: p.cosYaw, sin: p.sinYaw)
    }

    // Focal length and principal point fitted so the court apron fills the frame,
    // leaving the bottom of the screen clear for the clock/calendar overlays.
    private var sceneRectCache: (size: CGSize, rect: CGRect)?
    var sceneRect: CGRect {
        if let c = sceneRectCache, c.size == bounds.size { return c.rect }
        let rail = railMetrics(bounds)
        let unit = overlayUnit(bounds)
        let left = rail.x + rail.width + unit * 0.025
        let rect = CGRect(x: left, y: bounds.height * 0.25,
                          width: max(1, bounds.width - unit * 0.05 - left),
                          height: max(1, bounds.height * 0.75 - unit * 0.05))
        sceneRectCache = (bounds.size, rect)
        return rect
    }

    /// macOS Reduce motion, read once per step: the projection asks for it
    /// hundreds of times a frame.
    private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    /// Overrides macOS Reduce motion (preview harness: a benchmark measures
    /// the spin, zooms and animated skies whatever the machine's setting).
    var reduceMotionOverride: Bool?

    private var rotates: Bool {
        courtMotion != .still && !reduceMotion
    }

    private var fitCache: (size: CGSize, rotates: Bool, reduced: Bool, focal: CGFloat, xOff: CGFloat, yOff: CGFloat)?
    private var fit: (focal: CGFloat, xOff: CGFloat, yOff: CGFloat) {
        let reduced = reduceMotion
        if let c = fitCache, c.size == bounds.size, c.rotates == rotates, c.reduced == reduced {
            return (c.focal, c.xOff, c.yOff)
        }
        var minX = CGFloat.infinity, maxX = -CGFloat.infinity
        var minY = CGFloat.infinity, maxY = -CGFloat.infinity
        var lobTop = -CGFloat.infinity
        // Fit the full turntable envelope once, not the current yaw, to avoid zoom pumping.
        for degree in 0..<(rotates || previewYaw != nil ? 360 : 1) {
            let yaw = CGFloat(degree) * .pi / 180
            let c = degree == 0 ? 1 : cos(yaw), s = degree == 0 ? 0 : sin(yaw)
            for (wx, wz, wy) in [(-1.25, -0.08, 0.0), (1.25, -0.08, 0.0),
                                 (1.25, 1.08, 0.0), (-1.25, 1.08, 0.0),
                                 (-1.15, -0.055, 0.4), (1.15, -0.055, 0.4),
                                 (-1.15, 1.055, 0.4), (1.15, 1.055, 0.4)] {
                let u = unitProj(CGFloat(wx), CGFloat(wz), CGFloat(wy), cos: c, sin: s)
                minX = min(minX, u.x); maxX = max(maxX, u.x)
                minY = min(minY, u.y); maxY = max(maxY, u.y)
            }
            if reduced {
                for (wx, wz) in [(-0.8, 0.35), (0.8, 0.35), (-0.8, 0.65), (0.8, 0.65)] {
                    lobTop = max(lobTop, unitProj(CGFloat(wx), CGFloat(wz), 2.1, cos: c, sin: s).y)
                }
            }
        }
        let area = sceneRect
        var focal = min(area.width / (maxX - minX), area.height / (maxY - minY))
        if reduced {
            focal = min(focal, (bounds.height - overlayUnit(bounds) * 0.02 - area.midY) /
                        (lobTop - (minY + maxY) / 2))
        }
        let xOff = area.midX - focal * (minX + maxX) / 2
        let yOff = area.midY - focal * (minY + maxY) / 2
        fitCache = (bounds.size, rotates, reduced, focal, xOff, yOff)
        return (focal, xOff, yOff)
    }

    /// Everything `proj` needs, computed once per camera change instead of on
    /// each of the hundreds of projections in a frame.
    fileprivate struct Projection: Equatable {
        var size: CGSize
        var yaw: CGFloat
        var cameraScale: CGFloat
        var rotates: Bool
        var reduced: Bool
        var holdsYaw: Bool
        var focal: CGFloat, xOff: CGFloat, yOff: CGFloat
        var midX: CGFloat, midY: CGFloat
        var cosYaw: CGFloat, sinYaw: CGFloat
    }
    private var projectionCache: Projection?
    private var projection: Projection {
        let r = rotates, holds = previewYaw != nil
        if let p = projectionCache, p.size == bounds.size, p.yaw == courtYaw, p.cameraScale == cameraScale,
           p.rotates == r, p.reduced == reduceMotion, p.holdsYaw == holds {
            return p
        }
        let f = fit, area = sceneRect
        let p = Projection(size: bounds.size, yaw: courtYaw, cameraScale: cameraScale, rotates: r,
                           reduced: reduceMotion, holdsYaw: holds,
                           focal: f.focal, xOff: f.xOff, yOff: f.yOff, midX: area.midX, midY: area.midY,
                           cosYaw: courtYaw == 0 ? 1 : cos(courtYaw), sinYaw: courtYaw == 0 ? 0 : sin(courtYaw))
        projectionCache = p
        return p
    }

    // Pixels per foot for sprite sizing at a given court position (at floor level)
    private func ppf(atWx wx: CGFloat, atWz wz: CGFloat) -> CGFloat {
        let p = projection
        return p.focal * p.cameraScale / unitProj(wx, wz, 0, cos: p.cosYaw, sin: p.sinYaw).depth
    }

    private func proj(_ wx: CGFloat, _ wz: CGFloat, _ wy: CGFloat) -> CGPoint {
        camera.point(projection, wx, wz, wy)
    }

    private func proj(_ v: Vec3) -> CGPoint { proj(v.x, v.z, v.y) }

    func projectedPoint(_ v: Vec3) -> CGPoint { proj(v) }

    func isBehindNet(_ v: Vec3) -> Bool {
        let p = projection
        let cameraL = camPos.l * p.cosYaw + camPos.w * p.sinYaw
        return (v.z - 0.5) * cameraL < 0
    }

    // MARK: - Animation loop

    override func animateOneFrame() {
        let now = Date().timeIntervalSinceReferenceDate
        let tick = ProcessInfo.processInfo.systemUptime
        let dt: CGFloat = lastFrameTime == 0 ? 1/60.0 : min(CGFloat(tick - lastFrameTime), 0.05)
        lastFrameTime = tick
        step(now: now, dt: dt)
        if layerMode && governor.tick(now: tick, pixelRows: bounds.height * backingScale) {
            applyRenderScale()
        }
    }

    // One frame of simulation, split from animateOneFrame so the offscreen
    // preview harness (scripts/preview) can drive a synthetic clock
    func step(now: TimeInterval, dt: CGFloat) {
        finishPreparation()
        if let next = appearanceRotation?.advanceIfNeeded(at: now) {
            applyAppearance(next)
        }
        reduceMotion = reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        atmosphereTime += dt
        if ambientEnabled && !reduceMotion { updateGhosts(dt: dt) }
        else { ghosts.removeAll() }

        // Turntable spin: kick off at every wall-clock minute boundary
        let minuteMark = Int(now / 60)
        if lastMinuteMark == -1 { lastMinuteMark = minuteMark }   // no spin at launch
        if minuteMark != lastMinuteMark {
            lastMinuteMark = minuteMark
            if rotates { spinT = 0 }
            if selectedPreset == .holidayAuto { resolveAppearance() }   // month rollover
        }
        if !rotates { spinT = -1; courtYaw = 0 }
        if spinT >= 0 {
            spinT += dt / courtMotion.duration
            if spinT >= 1 { spinT = -1; courtYaw = 0 }
            else { courtYaw = 2 * .pi * smoothstep(spinT) }
        }
        if let previewYaw { courtYaw = previewYaw }

        // Overlay content keeps updating even during the fault pause
        weatherProvider?.updateIfNeeded()
        tournamentProvider?.updateIfNeeded()
        pictureProvider?.updateIfNeeded()
        if pictureProvider?.takeClearRequest() == true {
            reveal.clearPhotoSource()
        }
        if pictureProvider?.sourceUnavailable == true {
            reveal.clearPhotoSource()
            pictureProvider = nil
        }

        tournamentCycleTimer += dt
        if tournamentCycleTimer >= tournamentPageInterval {
            tournamentCycleTimer = 0
            tournamentPageIndex += 1
        }

        engine.step(dt: dt)
        updateArt(dt: dt)
        updateCameraScale(dt: dt)
        refreshAtmosphere()
        if layerMode {
            updateLayers()
        } else {
            setNeedsDisplay(bounds)
        }
    }

    private func updateArt(dt: CGFloat) {
        guard appearancePreset == .livingCourt || appearancePreset == .rallyPainting
              || appearancePreset == .pictureReveal || appearancePreset.holiday != nil else { return }
        artFrameNumber += 1
        let events: [ArtEvent] = engine.frameEvents.map {
            switch $0 {
            case .contact(let contact): return .contact(position: contact.ball, facing: contact.player.facing)
            case .bounce(let point): return .bounce(point)
            }
        }
        let frame = ArtFrame(number: artFrameNumber, events: events, ball: engine.ball,
                             live: engine.phase != .dead && engine.phase != .betweenPoints,
                             games: engine.nearGames + engine.farGames)
        if let h = appearancePreset.holiday {
            holiday.update(holiday: h, frame: frame, dt: dt,
                           animate: !reduceMotion)
            return
        }
        guard appearancePreset == .pictureReveal else {
            art.update(preset: appearancePreset, frame: frame, dt: dt)
            return
        }
        if reveal.photo == nil, let standIn = previewPicture ?? Self.backgroundImage {
            reveal.offer(standIn, isFallback: true)
        }
        if reveal.wantsPhoto, let downloaded = pictureProvider?.takeNext() {
            reveal.offer(downloaded)
        }
        reveal.update(frame: frame, dt: dt)
    }

    private func drawContactHalos(ctx: CGContext, behindNet: Bool) {
        if let h = appearancePreset.holiday {
            // Airborne contact bursts layer with the trail on their own side of the net
            holiday.drawBursts(ctx, holiday: h, theme: theme, project: proj,
                               pixelsPerFoot: { self.ppf(atWx: $0.x, atWz: $0.z) }, floor: false,
                               behindNet: behindNet, isBehindNet: isBehindNet)
            return
        }
        guard appearancePreset == .livingCourt else { return }
        art.drawHalos(ctx, theme: theme, behindNet: behindNet, project: proj,
                      pixelsPerFoot: { self.ppf(atWx: $0.x, atWz: $0.z) }, isBehindNet: isBehindNet)
    }

    private func scaleToKeepVisible(_ point: Vec3) -> CGFloat {
        let u = unitProj(point.x, point.z, point.y)
        let f = fit, center = sceneRect
        let dx = f.xOff + f.focal * u.x - center.midX
        let dy = f.yOff + f.focal * u.y - center.midY
        let margin = overlayUnit(bounds) * 0.02
        var scale: CGFloat = 1
        if dx > 0 { scale = min(scale, (bounds.maxX - margin - center.midX) / dx) }
        if dx < 0 { scale = min(scale, (center.midX - bounds.minX - margin) / -dx) }
        if dy > 0 { scale = min(scale, (bounds.maxY - margin - center.midY) / dy) }
        if dy < 0 { scale = min(scale, (center.midY - bounds.minY - margin) / -dy) }
        return max(0.1, scale)
    }

    private func updateCameraScale(dt: CGFloat) {
        if reduceMotion {
            cameraScale = 1; cameraScaleTarget = 1
            return
        }
        for event in engine.frameEvents {
            guard case .contact(let contact) = event else { continue }
            cameraScaleTarget = 1
            if contact.type == .lob {
                let v = contact.velocity, origin = contact.ball
                let total = (v.y + sqrt(v.y * v.y - 2 * engine.gravity * origin.y)) / -engine.gravity
                for i in 0...24 {
                    let t = total * CGFloat(i) / 24
                    let point = Vec3(x: origin.x + v.x * t,
                                     y: origin.y + v.y * t + engine.gravity * t * t / 2,
                                     z: origin.z + v.z * t)
                    cameraScaleTarget = min(cameraScaleTarget, scaleToKeepVisible(point))
                }
            }
        }
        if engine.phase == .betweenPoints { cameraScaleTarget = 1 }
        cameraScale += (cameraScaleTarget - cameraScale) * (1 - exp(-dt * 5))
        // Settle exactly once the remaining zoom is far below a pixel, so the
        // cached court stops being redrawn for an invisible change.
        if abs(cameraScaleTarget - cameraScale) < 1e-4 { cameraScale = cameraScaleTarget }
        if engine.phase != .betweenPoints && engine.phase != .dead {
            cameraScale = min(cameraScale, scaleToKeepVisible(engine.ball))
        }
    }

    // MARK: - Ambient wallpaper ghosts

    private func updateGhosts(dt: CGFloat) {
        for i in ghosts.indices {
            ghosts[i].t += dt
            ghosts[i].angle += ghosts[i].spin * dt
            ghosts[i].pos.x += ghosts[i].vel.dx * dt
            ghosts[i].pos.y += ghosts[i].vel.dy * dt
        }
        ghosts.removeAll { $0.t >= $0.duration }

        ghostSpawnTimer -= dt
        if ghostSpawnTimer <= 0 {
            ghostSpawnTimer = .random(in: 6...15)
            if ghosts.count < maxGhosts, let g = makeGhost() { ghosts.append(g) }
        }
    }

    // Pick a spot for a new ghost that stays clear of the overlay rail and the
    // court apron for its whole drift; a few misses just skips this cycle.
    private func makeGhost() -> Ghost? {
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let kind: GhostKind = Bool.random() ? .paddle : .ball
        let size = bounds.height * (kind == .paddle ? CGFloat.random(in: 0.05...0.09)
                                                    : CGFloat.random(in: 0.02...0.035))
        let duration = CGFloat.random(in: 5...9)
        var vel = CGVector.zero
        var spin = CGFloat.random(in: 0.3...0.7) * (Bool.random() ? 1 : -1)
        if kind == .ball {
            let dx = bounds.width * CGFloat.random(in: 0.008...0.016) * (Bool.random() ? 1 : -1)
            vel = CGVector(dx: dx, dy: 0)
            spin = -dx / size   // rotation matches translation so the ball reads as rolling
        }

        let railRect = CGRect(x: 0, y: 0, width: bounds.width * 0.30, height: bounds.height)
        // Court apron trapezoid (convex). The wallpaper triangles beside it
        // are fair game, so test the quad itself, not its bounding rect.
        let quad = [(-1.15, -0.05), (1.15, -0.05), (1.15, 1.05), (-1.15, 1.05)]
            .map { proj(CGFloat($0.0), CGFloat($0.1), 0) }
        func insideApron(_ p: CGPoint) -> Bool {
            var sign: CGFloat = 0
            for i in 0..<4 {
                let a = quad[i], b = quad[(i + 1) % 4]
                let cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
                if cross == 0 { continue }
                if sign == 0 { sign = cross } else if sign * cross < 0 { return false }
            }
            return true
        }
        // A candidate is good if the ghost's footprint (start and end of its
        // drift, expanded by its size) misses the rail, the apron, and the edges
        func clear(_ c: CGPoint) -> Bool {
            for pt in [c, CGPoint(x: c.x - size, y: c.y - size), CGPoint(x: c.x - size, y: c.y + size),
                       CGPoint(x: c.x + size, y: c.y - size), CGPoint(x: c.x + size, y: c.y + size)] {
                if insideApron(pt) || railRect.contains(pt) { return false }
            }
            return c.x > size && c.x < bounds.width - size
                && c.y > size && c.y < bounds.height - size
        }
        // Sample the drift path at size-sized steps so the swept band can't
        // clip an apron corner between a clear start and a clear end
        let drift = hypot(vel.dx, vel.dy) * duration
        let steps = max(1, Int(ceil(drift / size)))
        for _ in 0..<16 {
            let p = CGPoint(x: .random(in: 0...bounds.width), y: .random(in: 0...bounds.height))
            let path = (0...steps).map { i -> CGPoint in
                let t = duration * CGFloat(i) / CGFloat(steps)
                return CGPoint(x: p.x + vel.dx * t, y: p.y + vel.dy * t)
            }
            if path.allSatisfy(clear) {
                return Ghost(kind: kind, pos: p, vel: vel, angle: .random(in: 0...(2 * .pi)),
                             spin: spin, size: size, duration: duration)
            }
        }
        return nil
    }

    // MARK: - Draw
    //
    // A frame is a cached static background plus three passes, back to front:
    //   sky     — the animated backdrop (holiday sky, weather, ambient ghosts)
    //   scene   — the court, net, ball, paddles and their effects
    //   overlay — the widget rail, scoreboard, clock and screen effects
    // In the saver each is its own Core Animation layer (see Layers below), so
    // the GPU composites them and only the scene and sky are redrawn per frame.
    // The preview harness and tests have no window; they draw every pass into
    // one context here, through the same caches.

    /// Milliseconds spent in each part of the last `draw(_:)` or
    /// `drawLayerPasses`, for the benchmark: background blit, sky, scene,
    /// overlay keys (building the overlay images' keys, which the window path
    /// also does every frame) and overlay blits. In a window the background and
    /// overlay blits are Core Animation compositing, not drawing.
    private(set) var lastPassMs: [Double] = [0, 0, 0, 0, 0]

    override func draw(_ rect: NSRect) {
        guard !layerMode, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = RenderCache.deviceScale(of: ctx)
        var mark = DispatchTime.now().uptimeNanoseconds
        func lap(_ i: Int) {
            let now = DispatchTime.now().uptimeNanoseconds
            lastPassMs[i] = Double(now &- mark) / 1_000_000
            mark = now
        }
        if let base = baseBackground(scale: scale) {
            RenderCache.draw(base, in: ctx)
        } else {
            drawStaticBackground(ctx, rect: bounds)
        }
        lap(0)
        drawSkyPass(ctx)
        lap(1)
        drawScenePass(ctx)
        lap(2)
        let items = RenderProfiler.measure(.overlayKeys) { overlayItems(scale: scale) }
        lap(3)
        for item in items {
            RenderCache.draw(item.image, in: ctx, alpha: item.alpha)
        }
        lap(4)
    }

    /// True while drawing for a window's layers (or the benchmark's imitation
    /// of them): the court, its lines, the floor art and the composited sky
    /// sprites are layers of their own, so the passes leave them out.
    private var compositing: Bool { layerMode || benchCompositing }
    private var benchCompositing = false

    /// The images and placements of every layer that only moves or fades:
    /// the court and its lines (`courtLayerImages`), the sky sprites, the
    /// court's shadow, and while the camera moves the line glow.
    /// Call once per frame, before the passes draw.
    private func prepareComposite(scale: CGFloat) -> [CompositeSprite] {
        lastCompositeScale = scale
        courtLayerImages = courtImages(scale: scale, shadow: false)
        var sprites = [CompositeSprite]()
        if drawsHolidaySky, let h = appearancePreset.holiday {
            sprites += RenderProfiler.measure(.skySprites) {
                holiday.skySprites(holiday: h, bounds: bounds, scale: scale)
            }
        }
        lineGlowComposited = false
        sprites += courtSprites(scale: scale, moving: courtLayerImages == nil)
        if appearancePreset == .pictureReveal {
            sprites += RenderProfiler.measure(.floorArt) { revealSprites() }
        }
        return sprites
    }

    /// Picture Reveal's photos as court-space sprites the compositor maps onto
    /// the court, so neither a moving camera nor a still one warps them on the
    /// CPU (the one-context path still draws them with Core Image).
    private func revealSprites() -> [CompositeSprite] {
        let size = CGSize(width: PictureReveal.photoSize.width, height: PictureReveal.photoSize.height)
        guard let transform = RenderCache.quadTransform(size: size, to: courtCorners) else { return [] }
        return reveal.layerImages().map { layer in
            CompositeSprite(id: layer.id,
                            image: CachedImage(image: layer.image,
                                               rect: CGRect(x: 0, y: 0, width: layer.image.width,
                                                            height: layer.image.height),
                                               scale: 1),
                            frame: .zero, opacity: layer.alpha, band: .floorArt,
                            zBias: Self.revealOrder[layer.id] ?? 0, transform: transform)
        }
    }

    /// Back to front: the outgoing photo, the scratched-through one, the finale.
    private static let revealOrder: [String: CGFloat] = ["reveal-out": 0, "reveal": 0.01, "reveal-full": 0.02]

    /// The scale the composited sprites were last made at, for preparing the
    /// next appearance's; nil until a window (or the bench) composites.
    private var lastCompositeScale: CGFloat?

    /// True while the camera moves and the court lines' glow is a sprite, so
    /// the scene pass strokes the lines without it.
    private var lineGlowComposited = false

    /// The court's drop shadow is a soft blur over the court's whole box,
    /// made at a fraction of device scale. Stretching it up by the CPU (into
    /// the court image, or every frame while the camera moves) cost 12-36 ms
    /// at 4K, so in a window it is a sprite the compositor stretches. While
    /// the camera moves the glow themes' line glow is one too: the court is
    /// then drawn every frame, its surface and floor art in the floor layer
    /// between the two sprites, so the stacking matches the still court.
    private func courtSprites(scale: CGFloat, moving: Bool) -> [CompositeSprite] {
        let corners = courtCorners
        var sprites = [CompositeSprite]()
        if let shadow = RenderProfiler.measure(.courtShadow, {
            courtShadowImage(key: courtKey(scale: scale), quad: Self.closedPath(corners), draft: moving)
        }) {
            sprites.append(CompositeSprite(id: "court-shadow", image: shadow, frame: shadow.rect,
                                           opacity: 1, band: .underCourt))
        }
        if moving, theme.glowStrength > 0, let glow = RenderProfiler.measure(.courtLines, {
            RenderCache.glow(region(corners, margin: glowBlur * 2.5 + 4), blur: glowBlur,
                             color: theme.courtLine, scale: max(0.05, scale / 4)) {
                self.strokeCourtLines($0, corners: corners)
            }
        }) {
            lineGlowComposited = true
            sprites.append(CompositeSprite(id: "line-glow", image: glow, frame: glow.rect,
                                           opacity: 1, band: .underLines))
        }
        return sprites
    }

    /// True while a window shows the floor layer: for live floor art, and for
    /// the court surface itself while the camera moves.
    private var showsFloorLayer: Bool {
        courtLayerImages == nil || (drawsFloorArt && appearancePreset != .pictureReveal)
    }

    /// The floor layer: the court surface while the camera moves (its shadow
    /// is a sprite), then the live floor art.
    private func drawFloorLayer(_ ctx: CGContext) {
        let corners = courtCorners
        let scale = RenderCache.deviceScale(of: ctx)
        if courtLayerImages == nil {
            RenderProfiler.measure(.court) {
                drawCourtSurface(ctx, corners: corners, key: courtKey(scale: scale), shadow: false)
            }
        }
        drawFloorArt(ctx, corners: corners, scale: scale)
    }

    /// Benchmark only: draws one frame the way the window path does. The sky,
    /// the floor art and the scene each go into their own backing store,
    /// cleared first as Core Animation clears a layer before drawing it, and
    /// the sky and floor are skipped while their layers would be hidden. The
    /// background, court, lines, sky sprites and overlays are only built
    /// (their keys checked), because in a window they are composited.
    func drawLayerPasses(sky: CGContext, scene: CGContext, floor: CGContext) {
        guard !layerMode else { return }
        var mark = DispatchTime.now().uptimeNanoseconds
        func lap(_ i: Int) {
            let now = DispatchTime.now().uptimeNanoseconds
            lastPassMs[i] = Double(now &- mark) / 1_000_000
            mark = now
        }
        func paint(_ ctx: CGContext, clear area: CGRect, _ body: (CGContext) -> Void) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            ctx.clear(area)
            body(ctx)
            NSGraphicsContext.restoreGraphicsState()
        }
        benchCompositing = true
        defer { benchCompositing = false }
        let scale = RenderCache.deviceScale(of: scene)
        _ = baseBackground(scale: scale)
        lap(0)
        let keysStart = DispatchTime.now().uptimeNanoseconds
        _ = prepareComposite(scale: scale)
        let keysNs = DispatchTime.now().uptimeNanoseconds &- keysStart
        mark = DispatchTime.now().uptimeNanoseconds
        if !skyIsEmpty { paint(sky, clear: bounds) { drawSkyPass($0) } }
        lap(1)
        if showsFloorLayer {
            let area = floorRegion
            paint(floor, clear: area) { ctx in
                ctx.saveGState()
                ctx.clip(to: area)
                drawFloorLayer(ctx)
                ctx.restoreGState()
            }
        }
        paint(scene, clear: bounds) { drawScenePass($0) }
        lap(2)
        _ = RenderProfiler.measure(.overlayKeys) { overlayItems(scale: scale) }
        lap(3)
        lastPassMs[3] += Double(keysNs) / 1_000_000
        lap(4)
    }

    private func drawScenePass(_ ctx: CGContext) {
        drawCourt(ctx: ctx)
        if let h = appearancePreset.holiday {
            // Bounce decals lie on the floor, under the net and sprites
            RenderProfiler.measure(.bursts) {
                holiday.drawBursts(ctx, holiday: h, theme: theme, project: proj,
                                   pixelsPerFoot: { self.ppf(atWx: $0.x, atWz: $0.z) }, floor: true)
            }
        }
        RenderProfiler.measure(.ballShadow) { drawBallShadow(ctx: ctx) }
        RenderProfiler.measure(.trail) { drawTrail(ctx: ctx, behindNet: true) }
        RenderProfiler.measure(.halos) { drawContactHalos(ctx: ctx, behindNet: true) }

        let ball = engine.ball
        var sprites: [(position: Vec3, depth: CGFloat, order: Int, draw: () -> Void)] = [
            (ball, unitProj(ball.x, ball.z, ball.y).depth, -1,
             { RenderProfiler.measure(.ball) { self.drawBall(ctx: ctx) } }),
        ]
        for p in engine.players {
            let face = Vec3(x: engine.paddleWx(p), y: p.faceY, z: p.z + p.faceDZ)
            sprites.append((face, unitProj(face.x, face.z, face.y).depth, sprites.count,
                            { RenderProfiler.measure(.paddles) {
                                self.drawPaddle(ctx: ctx, state: p, wz: p.z, side: p.facing)
                            } }))
        }
        let byDepth: ((position: Vec3, depth: CGFloat, order: Int, draw: () -> Void),
                      (position: Vec3, depth: CGFloat, order: Int, draw: () -> Void)) -> Bool = {
            $0.depth != $1.depth ? $0.depth > $1.depth : $0.order < $1.order
        }
        for s in sprites.filter({ isBehindNet($0.position) }).sorted(by: byDepth) { s.draw() }
        RenderProfiler.measure(.net) { drawNet(ctx: ctx) }
        RenderProfiler.measure(.trail) { drawTrail(ctx: ctx, behindNet: false) }
        RenderProfiler.measure(.halos) { drawContactHalos(ctx: ctx, behindNet: false) }
        for s in sprites.filter({ !isBehindNet($0.position) }).sorted(by: byDepth) { s.draw() }
    }

    // MARK: - Overlay pass

    private struct OverlayItem {
        let id: String
        let image: CachedImage
        let alpha: CGFloat
    }

    /// Stacking order of the overlay layers (higher draws on top).
    private static let overlayOrder: [String: CGFloat] = [
        "rail-shadow": 0.5, "rail": 1, "tournament-rows": 2, "score": 3, "banner": 4, "clock": 5, "scanlines": 6, "stats": 7,
    ]

    private let railSlot = ImageSlot<String>()
    /// The rail cards' drop shadows, made with the rail image for the same key.
    private var railShadow: (key: String, image: CachedImage?)?
    /// Collects the rects of the cards drawn while the rail image renders.
    private var collectedCards: [CGRect]?
    private let tournamentRowsSlot = ImageSlot<String>()
    private let scoreSlot = ImageSlot<String>()
    private let bannerSlot = ImageSlot<String>()
    private let clockSlot = ImageSlot<String>()
    /// The scale the overlays were last built at, for `prepareAppearance`.
    private var lastOverlayScale: CGFloat?

    /// The part of every overlay key that a new appearance, size or scale changes.
    private func overlayCommonKey(_ rect: NSRect, scale: CGFloat, generation: Int? = nil) -> String {
        "\(generation ?? cacheGeneration)|\(rect.width)x\(rect.height)@\(scale)"
    }

    private static func clockArea(_ rect: NSRect) -> CGRect {
        CGRect(x: rect.width * 0.40, y: 0, width: rect.width * 0.60, height: overlayUnit(of: rect) * 0.32)
    }
    private let scanlineSlot = ImageSlot<String>()
    private let statsSlot = ImageSlot<String>()

    /// Everything above the scene, as cached images. Each is redrawn only when
    /// what it shows changes: the clock once a minute, the score once a point,
    /// the rail cards when a provider fetches or the tournament page turns.
    /// The rail's key, or nil when it shows no card.
    private func railKey(common: String, drill: Drill?) -> String? {
        guard weatherProvider?.snapshot != nil || tournamentProvider != nil || drill != nil else { return nil }
        return common + "|w\(weatherProvider?.revision ?? -1)|t\(tournamentProvider?.revision ?? -1)"
            + "|d\(drill?.name ?? "-")"
    }

    /// The rail's cards, cropped, and their drop shadows.
    private func makeRail(rect: NSRect, scale: CGFloat, drill: Drill?) -> (image: CachedImage?, shadow: CachedImage?) {
        let rail = railMetrics(rect)
        let railArea = CGRect(x: 0, y: 0, width: min(rect.width, rail.x + rail.width + rail.pad * 3),
                              height: rect.height)
        let tournamentTop = tournamentsTop(rect, rail)
        collectedCards = []
        defer { collectedCards = nil }
        let full = RenderProfiler.measure(.overlayRail) { RenderCache.render(railArea, scale: scale) { ctx in
            _ = self.drawWeather(ctx: ctx, rect: rect, rail: rail, top: rect.height * 0.95)
            _ = self.drawTournaments(ctx: ctx, rect: rect, rail: rail,
                                     top: tournamentTop, part: .chrome)
            if let drill { self.drawDrill(ctx: ctx, rect: rect, rail: rail, bottom: rect.height * 0.05,
                                          drill: drill) }
        } }
        // The cards' soft shadows were 2-3 Mpx of full-resolution blur
        // at 4K; at a quarter of the scale they are a small image the
        // compositor stretches under the cards.
        let cards = collectedCards ?? []
        let shadow = RenderProfiler.measure(.overlayRailShadow) { () -> CachedImage? in
            guard !cards.isEmpty else { return nil }
            let path = CGMutablePath()
            for card in cards {
                path.addRoundedRect(in: card, cornerWidth: rail.corner, cornerHeight: rail.corner)
            }
            // `setShadow` in the card bitmap measured these in device
            // pixels; `shadow(of:)` takes points, so keep the same size.
            guard let small = RenderCache.shadow(of: path,
                                                 offset: CGSize(width: 0, height: -rail.pad * 0.3 / scale),
                                                 blur: rail.pad / scale,
                                                 color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.22),
                                                 scale: max(0.05, scale / 4))
            else { return nil }
            if self.compositing { return small }
            // One context (previews, tests, the bench) has no compositor:
            // stretch it once here, so each frame is an unscaled blit.
            return RenderCache.render(small.rect, scale: scale) { ctx in
                ctx.interpolationQuality = .medium
                ctx.draw(small.image, in: small.rect)
            }
        }
        guard let full else { return (nil, shadow) }
        guard let first = cards.first else { return (full, shadow) }
        return (RenderCache.crop(full, to: cards.dropFirst().reduce(first) { $0.union($1) }
                                             .insetBy(dx: -2, dy: -2)), shadow)
    }

    /// The scoreboard's key, from the score it shows.
    private func scoreKey(common: String) -> String {
        common + "|\(engine.nearScore)-\(engine.farScore)|\(engine.nearServing)"
            + "|\(engine.serverNumber)|\(engine.format)|\(engine.nearGames)-\(engine.farGames)"
    }

    /// The scoreboard, cropped to what it draws.
    private func makeScore(rect: NSRect, scale: CGFloat) -> CachedImage? {
        let scoreSize = overlayUnit(rect) * 0.038
        let scoreY = rect.height * 0.18
        let scoreArea = CGRect(x: 0, y: scoreY - scoreSize * 3, width: rect.width, height: scoreSize * 5.5)
        return RenderProfiler.measure(.overlayScore) { () -> CachedImage? in
            var drawn = CGRect.null
            let full = RenderCache.render(scoreArea, scale: scale) { drawn = self.drawScoreboard(ctx: $0, rect: rect) }
            return full.map { drawn.isNull ? $0 : RenderCache.crop($0, to: drawn.insetBy(dx: -2, dy: -2)) }
        }
    }

    /// A pending appearance's rail and score, drawn with its theme in a frame
    /// while its preparation runs, so the switch frame only installs them.
    /// They read view state (providers, the score), so they are drawn here on
    /// the main thread with the theme swapped in, not on the queue.
    private typealias PreparedOverlays = (preset: AppearancePreset,
                                          rail: (key: String, image: CachedImage?, shadow: CachedImage?)?,
                                          score: (key: String, image: CachedImage?)?)
    private var preparedOverlays: PreparedOverlays?

    /// Draws what `preparedOverlays` lacks for `preset`, or what changed since
    /// (a point scored, new weather): usually once, on the first waiting frame.
    private func prerenderOverlays(for preset: AppearancePreset, rect: NSRect, scale: CGFloat) {
        let common = overlayCommonKey(rect, scale: scale, generation: cacheGeneration + 1)
        let drill = currentDrill()
        let nextRailKey = railKey(common: common, drill: drill)
        let nextScoreKey = scoreKey(common: common)
        var prepared: PreparedOverlays = (preset: preset, rail: nil, score: nil)
        if let existing = preparedOverlays, existing.preset == preset { prepared = existing }
        let railStale = prepared.rail?.key != nextRailKey
        let scoreStale = prepared.score?.key != nextScoreKey
        guard railStale || scoreStale else { return }
        let savedTheme = theme, savedPreset = appearancePreset
        theme = preset.theme
        appearancePreset = preset
        defer {
            theme = savedTheme
            appearancePreset = savedPreset
        }
        if railStale {
            if let nextRailKey {
                let made = makeRail(rect: rect, scale: scale, drill: drill)
                prepared.rail = (nextRailKey, made.image, made.shadow)
            } else {
                prepared.rail = nil
            }
        }
        if scoreStale { prepared.score = (nextScoreKey, makeScore(rect: rect, scale: scale)) }
        preparedOverlays = prepared
    }

    /// Installs `preparedOverlays` for `preset` (after `cacheGeneration` moved).
    /// A key that no longer matches (a new point, new weather) is rebuilt as before.
    private func installPreparedOverlays(for preset: AppearancePreset) {
        defer { preparedOverlays = nil }
        guard let prepared = preparedOverlays, prepared.preset == preset else { return }
        if let rail = prepared.rail, let image = rail.image {
            railSlot.store(image, for: rail.key)
            railShadow = (rail.key, rail.shadow)
        }
        if let score = prepared.score, let image = score.image { scoreSlot.store(image, for: score.key) }
    }

    private func overlayItems(scale: CGFloat) -> [OverlayItem] {
        var items: [OverlayItem] = []
        let rect = bounds
        let unit = overlayUnit(rect)
        let common = overlayCommonKey(rect, scale: scale)
        lastOverlayScale = scale
        if let pending = pendingPreset { prerenderOverlays(for: pending, rect: rect, scale: scale) }

        // Widget-style left rail: weather / tournaments cards flowing down from
        // the top margin, with drill-of-the-day pinned to the bottom margin.
        let rail = railMetrics(rect)
        let railArea = CGRect(x: 0, y: 0, width: min(rect.width, rail.x + rail.width + rail.pad * 3),
                              height: rect.height)
        let drill = currentDrill()
        // The tournament card sits below the weather card, so its rows move
        // when weather arrives; both images use the same top.
        let tournamentTop = tournamentsTop(rect, rail)
        if let key = railKey(common: common, drill: drill) {
            if let image = railSlot.image(for: key, make: {
                let made = makeRail(rect: rect, scale: scale, drill: drill)
                railShadow = (key, made.shadow)
                return made.image
            }) {
                if let shadow = railShadow, shadow.key == key, let shadowImage = shadow.image {
                    items.append(OverlayItem(id: "rail-shadow", image: shadowImage, alpha: 1))
                }
                items.append(OverlayItem(id: "rail", image: image, alpha: 1))
            }
        }
        // The current tournament page fades in and out on its own image, so
        // the card around it never redraws.
        if let provider = tournamentProvider, provider.unsupportedRegion == nil,
           let snap = provider.snapshot, !snap.entries.isEmpty {
            let numPages = Int(ceil(Double(snap.entries.count) / Double(Self.tournamentsPerPage)))
            let key = common + "|t\(provider.revision)|p\(tournamentPageIndex % numPages)|y\(tournamentTop)"
            if let image = tournamentRowsSlot.image(for: key, make: {
                RenderProfiler.measure(.overlayRows) { RenderCache.render(railArea, scale: scale) { ctx in
                    _ = self.drawTournaments(ctx: ctx, rect: rect, rail: rail,
                                             top: tournamentTop, part: .rows)
                } }
            }) {
                items.append(OverlayItem(id: "tournament-rows", image: image,
                                         alpha: numPages <= 1 ? 1 : tournamentFadeAlpha()))
            }
        }

        // Scoreboard pill, games tally and serve marker
        let scoreSize = unit * 0.038
        let scoreY = rect.height * 0.18
        if let image = scoreSlot.image(for: scoreKey(common: common), make: {
            makeScore(rect: rect, scale: scale)
        }) {
            items.append(OverlayItem(id: "score", image: image, alpha: 1))
        }
        // Brief GAME banner when a game is won; its pulse is the layer's opacity
        if engine.gameBannerTimer > 0 {
            let bannerArea = CGRect(x: 0, y: scoreY + scoreSize * 1.2, width: rect.width, height: scoreSize * 5)
            if let image = bannerSlot.image(for: common, make: {
                RenderCache.render(bannerArea, scale: scale) { self.drawGameBanner(ctx: $0, rect: rect) }
            }) {
                items.append(OverlayItem(id: "banner", image: image,
                                         alpha: 0.35 + 0.45 * abs(sin(engine.gameBannerTimer * .pi * 1.5))))
            }
        }

        // Clock (bottom-right corner)
        let now = previewDate ?? Date()
        let clockKey = common + "|" + clockText(at: now)
        let clockArea = Self.clockArea(rect)
        if let image = clockSlot.image(for: clockKey, make: {
            RenderProfiler.measure(.overlayClock) {
                RenderCache.render(clockArea, scale: scale) { self.drawCourtClock(ctx: $0, rect: rect, now: now) }
            }
        }) {
            items.append(OverlayItem(id: "clock", image: image, alpha: 1))
        }

        if appearancePreset == .saturdayBroadcast,
           let image = scanlineSlot.image(for: common, make: {
               RenderProfiler.measure(.overlayScanlines) {
                   RenderCache.render(rect, scale: scale) { ArtTextures.drawScanlines($0, in: rect) }
               }
           }) {
            items.append(OverlayItem(id: "scanlines", image: image, alpha: 1))
        }

        if layerMode && renderSettings.showFrameStats, !frameStatsText.isEmpty {
            let size = max(11, unit * 0.014)
            let attrs = textAttrs(size, .medium, alpha: 0.85, monoDigits: true)
            let text = frameStatsText
            let area = CGRect(x: rect.width - size * 30, y: rect.height - size * 2.4,
                              width: size * 30, height: size * 2.4)
            if let image = statsSlot.image(for: common + "|" + text, make: {
                RenderCache.render(area, scale: scale) { ctx in
                    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
                    ctx.fill(area)
                    let string = NSAttributedString(string: text, attributes: attrs)
                    string.draw(at: NSPoint(x: area.maxX - string.size().width - size * 0.6,
                                            y: area.minY + size * 0.6))
                }
            }) {
                items.append(OverlayItem(id: "stats", image: image, alpha: 1))
            }
        }
        return items
    }

    // MARK: - Background

    // Patterned wallpaper, loaded like the paddle sprite so the offscreen
    // preview harness finds it too
    private static let backgroundImage: CGImage? = {
        let candidates: [URL?] = [
            Bundle(for: PickleballScreensaverView.self).url(forResource: "background", withExtension: "png"),
            Bundle.main.url(forResource: "background", withExtension: "png"),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent("background.png"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("PickleballScreensaver/Resources/background.png"),
        ]
        for c in candidates {
            if let c, let img = NSImage(contentsOf: c),
               let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) { return cg }
        }
        return nil
    }()

    /// The appearance draws an animated holiday sky over the background.
    private var drawsHolidaySky: Bool { Self.showsHolidaySky(preset: appearancePreset, theme: theme) }

    private static func showsHolidaySky(preset: AppearancePreset, theme: Theme) -> Bool {
        preset.holiday != nil && preset != .inkPaper && !(theme.usesBackgroundImage && backgroundImage != nil)
    }

    private var drawsGhosts: Bool {
        appearancePreset == .classic || appearancePreset == .blacklight || appearancePreset == .livingCourt
    }

    /// True when the sky pass would draw nothing, so its layer can rest.
    private var skyIsEmpty: Bool {
        !drawsHolidaySky && !(atmosphere ?? currentAtmosphere()).hasCondition
            && (ghosts.isEmpty || !drawsGhosts)
    }

    // Base fill, wallpaper / paper / radial wash and the time-of-day wash.
    // Drawn once per appearance, size and period instead of every frame. The
    // wash sits under the holiday sky decor: a translucent full-screen
    // gradient costs tens of milliseconds a frame at 4K when drawn live.
    private struct BaseKey: Equatable {
        var generation: Int
        var size: CGSize
        var scale: CGFloat
        var period: AtmospherePeriod?
        var condition: AtmosphereCondition?
    }
    private let baseSlot = ImageSlot<BaseKey>()

    private func baseBackground(scale: CGFloat) -> CachedImage? {
        let state = atmosphere ?? currentAtmosphere()
        let key = BaseKey(generation: cacheGeneration, size: bounds.size, scale: scale,
                          period: state.period, condition: state.condition)
        lastBaseScale = scale
        return RenderProfiler.measure(.background) {
            baseSlot.image(for: key) {
                RenderCache.render(bounds, scale: scale) { self.drawStaticBackground($0, rect: self.bounds) }
            }
        }
    }

    private func drawStaticBackground(_ ctx: CGContext, rect: NSRect) {
        Self.drawBase(ctx, rect: rect, theme: theme, preset: appearancePreset,
                      state: atmosphere ?? currentAtmosphere())
    }

    /// The background for an appearance. Pure (it reads only its arguments and
    /// immutable statics), so a coming appearance's background can be drawn
    /// off the main thread.
    private static func drawBase(_ ctx: CGContext, rect: CGRect, theme: Theme, preset: AppearancePreset,
                                 state: AtmosphereState) {
        ctx.setFillColor(theme.backgroundBase)
        ctx.fill(rect)
        if preset == .inkPaper {
            ArtTextures.drawPaper(ctx, in: rect)
        } else if theme.usesBackgroundImage, let src = backgroundImage {
            // Aspect-fill: cover the view, cropping the overflowing dimension
            let iw = CGFloat(src.width), ih = CGFloat(src.height)
            let fill = max(rect.width / iw, rect.height / ih)
            let w = iw * fill, h = ih * fill
            ctx.saveGState()
            ctx.setAlpha(0.48)
            ctx.interpolationQuality = .high
            ctx.draw(src, in: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
            ctx.restoreGState()
        } else {
            // Radial wash: the fallback when the wallpaper asset is missing, and
            // the intended look for themes that skip the wallpaper entirely
            let colors = [theme.backgroundGlowInner, theme.backgroundGlowOuter] as CFArray
            let locs: [CGFloat] = [0, 1]
            if let gr = CGGradient(colorsSpace: RenderCache.sRGB, colors: colors, locations: locs) {
                ctx.drawRadialGradient(gr,
                    startCenter: CGPoint(x: rect.midX, y: rect.height * 0.60), startRadius: 0,
                    endCenter:   CGPoint(x: rect.midX, y: rect.height * 0.60),
                    endRadius: max(rect.width, rect.height) * 0.7, options: [])
            }
        }
        state.drawPeriod(in: ctx, rect: rect)
        state.drawTint(in: ctx, rect: rect)
        // Sky decor that never moves (the Halloween moon) is part of the base.
        if showsHolidaySky(preset: preset, theme: theme), let h = preset.holiday {
            HolidayEffects.drawStaticSky(ctx, holiday: h, bounds: rect)
        }
    }

    /// The animated backdrop: holiday sky, weather, and the ambient ghosts.
    private func drawSkyPass(_ ctx: CGContext) {
        let state = atmosphere ?? currentAtmosphere()
        if drawsHolidaySky, let h = appearancePreset.holiday {
            RenderProfiler.measure(.holidaySky) {
                holiday.drawSky(ctx, holiday: h, bounds: bounds, composited: compositing)
            }
        }
        if state.hasCondition {
            RenderProfiler.measure(.weather) {
                state.drawCondition(in: ctx, rect: bounds, time: reduceMotion ? 0 : atmosphereTime)
            }
        }
        RenderProfiler.measure(.ghosts) { drawGhosts(ctx: ctx) }
    }

    // The atmosphere follows the weather snapshot and the clock, which change
    // slowly: re-derive it once a second, or as soon as a preview override moves.
    private var atmosphere: AtmosphereState?
    private var atmosphereCheckedAt: CGFloat = 0
    private var atmosphereDirty = true

    private func refreshAtmosphere() {
        guard atmosphereDirty || atmosphere == nil || atmosphereTime - atmosphereCheckedAt >= 1 else { return }
        atmosphere = currentAtmosphere()
        atmosphereCheckedAt = atmosphereTime
        atmosphereDirty = false
    }

    private func currentAtmosphere() -> AtmosphereState {
        let calendar = previewDate == nil ? Calendar.current : Self.previewCalendar
        let date = previewDate ?? Date()
        let snapshot = weatherProvider?.snapshot
        var localMinute = previewWeatherMinute ?? snapshot?.localMinute
        if previewWeatherMinute == nil,
           let timeZoneIdentifier = snapshot?.timeZoneIdentifier,
           let timeZone = TimeZone(identifier: timeZoneIdentifier) {
            var locationCalendar = Calendar(identifier: .gregorian)
            locationCalendar.timeZone = timeZone
            let components = locationCalendar.dateComponents([.hour, .minute], from: Date())
            localMinute = (components.hour ?? 12) * 60 + (components.minute ?? 0)
        }
        return AtmosphereState(
            weatherCode: previewWeatherCode ?? snapshot?.weatherCode,
            isDay: previewWeatherIsDay ?? snapshot?.isDay,
            localMinute: localMinute,
            sunriseMinute: snapshot?.sunriseMinute,
            sunsetMinute: snapshot?.sunsetMinute,
            calendar: calendar,
            date: date
        )
    }

    // MARK: - Ghost drawing (over the wallpaper, under everything else)

    private var ghostFill: CGColor { theme.ghostFill }

    private func drawGhosts(ctx: CGContext) {
        guard appearancePreset == .classic || appearancePreset == .blacklight || appearancePreset == .livingCourt else { return }
        for g in ghosts where g.alpha > 0 {
            ctx.saveGState()
            ctx.setAlpha(g.alpha * 0.5)
            // The transparency layer isolates the .clear hole punches so they
            // erase within the ghost only, not through the wallpaper below.
            // The clip bounds the layer to the ghost instead of the screen.
            let reach = g.size * 1.6 + 4
            ctx.clip(to: CGRect(x: g.pos.x - reach, y: g.pos.y - reach, width: reach * 2, height: reach * 2))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.translateBy(x: g.pos.x, y: g.pos.y)
            ctx.rotate(by: g.angle)
            switch g.kind {
            case .paddle: drawGhostPaddle(ctx: ctx, halfH: g.size)
            case .ball:   drawGhostBall(ctx: ctx, r: g.size)
            }
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
    }

    // Silhouette matching the real paddle's proportions, centered on the origin
    private func drawGhostPaddle(ctx: CGContext, halfH: CGFloat) {
        let hPx = halfH * 2
        let wPx = hPx * Self.paddleAspect
        let handleW = 0.27 * wPx
        ctx.setFillColor(ghostFill)
        ctx.addPath(CGPath(roundedRect: CGRect(x: -handleW / 2, y: -halfH,
                                               width: handleW, height: Self.paddlePivotFrac * hPx),
                           cornerWidth: handleW * 0.3, cornerHeight: handleW * 0.3, transform: nil))
        ctx.addPath(CGPath(roundedRect: CGRect(x: -wPx / 2, y: -halfH + Self.paddlePivotFrac * hPx,
                                               width: wPx, height: (1 - Self.paddlePivotFrac) * hPx),
                           cornerWidth: wPx * 0.15, cornerHeight: wPx * 0.15, transform: nil))
        ctx.fillPath()
    }

    // Muted disc with the pickleball hole pattern punched through to the wallpaper
    private func drawGhostBall(ctx: CGContext, r: CGFloat) {
        ctx.setFillColor(ghostFill)
        ctx.fillEllipse(in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
        ctx.setBlendMode(.clear)
        let hr = max(0.6, r * 0.15)
        for i in 0..<5 {
            let a = CGFloat(i) / 5 * .pi * 2
            ctx.fillEllipse(in: CGRect(x: cos(a) * r * 0.40 - hr, y: sin(a) * r * 0.40 - hr,
                                       width: hr * 2, height: hr * 2))
        }
        for i in 0..<6 {
            let a = CGFloat(i) / 6 * .pi * 2 + .pi / 6
            ctx.fillEllipse(in: CGRect(x: cos(a) * r * 0.72 - hr, y: sin(a) * r * 0.72 - hr,
                                       width: hr * 2, height: hr * 2))
        }
        ctx.setBlendMode(.normal)
    }

    // MARK: - Court
    //
    // The court surface, its lines and the net only change when the camera
    // moves (the minute turntable spin and lob zooms), so each is cached as an
    // image keyed by the projection. While the key changes every frame they are
    // drawn directly instead. Live floor art draws between the surface and the
    // lines, so those are separate images.

    private struct CourtKey: Equatable {
        var generation: Int
        var scale: CGFloat
        var projection: Projection
    }
    /// The court surface's key: `shadow` when its drop shadow is drawn into it
    /// (no window), not when the shadow is a sprite of its own.
    private struct CourtSurfaceKey: Equatable {
        var court: CourtKey
        var shadow: Bool
    }
    private let courtSlot = ImageSlot<CourtSurfaceKey>()
    /// The court's drop shadow. `draft` marks the coarser one drawn while the
    /// court is drawn directly (spins, lob zooms), so it is never kept once still.
    private struct CourtShadowKey: Equatable {
        var court: CourtKey
        var draft: Bool
    }
    private let courtShadowSlot = ImageSlot<CourtShadowKey>()
    private let courtLinesSlot = ImageSlot<CourtKey>()
    private let netSlot = ImageSlot<CourtKey>()

    private func courtKey(scale: CGFloat) -> CourtKey {
        CourtKey(generation: cacheGeneration, scale: scale, projection: projection)
    }

    private var courtCorners: [CGPoint] {
        [proj(-1, 0, 0), proj(1, 0, 0), proj(1, 1, 0), proj(-1, 1, 0)]
    }

    private static func closedPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }

    /// Bounding box of `points` grown by `margin`, limited to the view.
    private func region(_ points: [CGPoint], margin: CGFloat) -> CGRect {
        var minX = CGFloat.infinity, minY = CGFloat.infinity
        var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let r = CGRect(x: minX - margin, y: minY - margin,
                       width: maxX - minX + margin * 2, height: maxY - minY + margin * 2)
        return r.intersection(bounds.insetBy(dx: -2, dy: -2))
    }

    /// The scale and shadow of the last court images asked for, for `prepareAppearance`.
    private var lastCourtRequest: (scale: CGFloat, shadow: Bool)?

    private var courtShadowMargin: CGFloat { bounds.height * 0.11 + 4 }
    private var glowBlur: CGFloat { bounds.height * 0.012 * theme.glowStrength }

    /// The cached court surface and lines for `scale`, or nil while the camera
    /// moves (their key changes every frame) and they are drawn directly.
    /// Call once per frame: the slots tell a moving camera from a single change
    /// by how often the key changes between requests.
    private func courtImages(scale: CGFloat, shadow: Bool) -> (court: CachedImage, lines: CachedImage)? {
        RenderProfiler.measure(.courtImages) { makeCourtImages(scale: scale, shadow: shadow) }
    }

    private func makeCourtImages(scale: CGFloat, shadow: Bool) -> (court: CachedImage, lines: CachedImage)? {
        lastCourtRequest = (scale, shadow)
        let key = courtKey(scale: scale)
        let corners = courtCorners
        let court = courtSlot.image(for: CourtSurfaceKey(court: key, shadow: shadow), settle: true) {
            RenderCache.render(region(corners, margin: shadow ? courtShadowMargin : 2), scale: scale) {
                self.drawCourtSurface($0, corners: corners, key: key, shadow: shadow)
            }
        }
        let lines = courtLinesSlot.image(for: key, settle: true) {
            RenderCache.render(region(corners, margin: glowBlur * 2.5 + 4), scale: scale) {
                self.drawCourtLines($0, corners: corners)
            }
        }
        guard let court, let lines else { return nil }
        return (court, lines)
    }

    /// Set once per frame while compositing: the court and lines images the
    /// window shows as layers, or nil while the scene pass draws them.
    private var courtLayerImages: (court: CachedImage, lines: CachedImage)?

    /// True when this appearance draws live art on the court floor.
    private var drawsFloorArt: Bool {
        switch appearancePreset {
        case .pictureReveal, .livingCourt, .rallyPainting: return true
        default: return appearancePreset.holiday.map(HolidayEffects.courtDecorAnimates) ?? false
        }
    }

    private func drawCourt(ctx: CGContext) {
        let scale = RenderCache.deviceScale(of: ctx)
        let corners = courtCorners

        if compositing {
            // A window shows the court, the floor art and the lines as layers
            // while the camera holds still. While it moves, the surface and
            // floor art are drawn in the floor layer, the shadow and line glow
            // are sprites, and only the lines are drawn here.
            if courtLayerImages == nil {
                RenderProfiler.measure(.courtLines) {
                    drawCourtLines(ctx, corners: corners, glow: !lineGlowComposited)
                }
            }
        } else {
            let images = courtImages(scale: scale, shadow: true)
            RenderProfiler.measure(.court) {
                if let images {
                    RenderCache.draw(images.court, in: ctx)
                } else {
                    drawCourtSurface(ctx, corners: corners, key: courtKey(scale: scale))
                }
            }
            drawFloorArt(ctx, corners: corners, scale: scale)
            RenderProfiler.measure(.courtLines) {
                if let images {
                    RenderCache.draw(images.lines, in: ctx)
                } else {
                    drawCourtLines(ctx, corners: corners)
                }
            }
        }

        if appearancePreset == .christmas {
            let kitchenNearZ = Court.kitchenNearZ, kitchenFarZ = Court.kitchenFarZ
            let c = corners
            let segments: [(CGPoint, CGPoint)] = [
                (c[0], c[1]), (c[1], c[2]), (c[2], c[3]), (c[3], c[0]),
                (proj(-1, kitchenNearZ, 0), proj(1, kitchenNearZ, 0)),
                (proj(-1, kitchenFarZ, 0), proj(1, kitchenFarZ, 0)),
                (proj(0, 0, 0), proj(0, kitchenNearZ, 0)),
                (proj(0, kitchenFarZ, 0), proj(0, 1, 0)),
            ]
            RenderProfiler.measure(.candyCane) {
                holiday.drawCandyCaneLines(ctx, segments: segments, width: 2.5,
                                           dash: max(3, bounds.height * 0.009))
            }
        }
    }

    /// Live floor art, clipped to the court like the grain beneath it.
    private func drawFloorArt(_ ctx: CGContext, corners: [CGPoint], scale: CGFloat) {
        guard drawsFloorArt else { return }
        RenderProfiler.measure(.floorArt) {
            ctx.saveGState()
            ctx.addPath(Self.closedPath(corners))
            ctx.clip()
            if appearancePreset == .pictureReveal {
                // A window composites the photos as sprites (`revealSprites`).
                if !compositing { reveal.draw(ctx, corners: corners, scale: scale) }
            } else {
                art.drawFloor(ctx, preset: appearancePreset, theme: theme, project: proj,
                              courtCorners: corners)
                if let h = appearancePreset.holiday, HolidayEffects.courtDecorAnimates(h) {
                    holiday.drawCourtDecor(ctx, holiday: h, project: proj, live: true)
                }
            }
            ctx.restoreGState()
        }
    }

    /// The region the floor layer covers: the court's bounding box.
    private var floorRegion: CGRect { region(courtCorners, margin: 1).integral }

    /// The court's soft drop shadow. It is a quarter-resolution sprite: a
    /// full-resolution blur this wide was the costliest operation in the frame.
    /// While the camera moves it is made every frame, and at an eighth of
    /// device scale (`draft`) it costs a fraction of the quarter-scale one; the
    /// wide blur hides the difference in motion.
    private func courtShadowImage(key: CourtKey, quad: CGPath, draft: Bool) -> CachedImage? {
        courtShadowSlot.image(for: CourtShadowKey(court: key, draft: draft)) {
            Self.makeCourtShadow(quad, viewHeight: bounds.height, preset: appearancePreset,
                                 scale: key.scale, draft: draft)
        }
    }

    /// The court quad's drop shadow, for a view `viewHeight` tall. Pure, so an
    /// appearance switch can build it off the main thread.
    private static func makeCourtShadow(_ quad: CGPath, viewHeight h: CGFloat, preset: AppearancePreset,
                                        scale: CGFloat, draft: Bool) -> CachedImage? {
        let alpha: CGFloat = preset == .inkPaper ? 0.18 : preset == .sunFadedRecLeague ? 0.30 : 0.85
        return RenderCache.shadow(of: quad, offset: CGSize(width: h * 0.008, height: -h * 0.022),
                                  blur: h * 0.05, color: CGColor(red: 0, green: 0, blue: 0, alpha: alpha),
                                  scale: max(0.05, scale / (draft ? 8 : 4)))
    }

    /// Drop shadow (unless `shadow` is false), surface, service boxes, grain
    /// and static floor texture.
    private func drawCourtSurface(_ ctx: CGContext, corners: [CGPoint], key: CourtKey, shadow: Bool = true) {
        // Court surface floats on the wallpaper; a soft drop shadow lifts it.
        let quad = Self.closedPath(corners)
        if shadow {
            RenderProfiler.measure(.courtShadow) {
                if let image = courtShadowImage(key: key, quad: quad, draft: courtSlot.bypassed) {
                    ctx.saveGState()
                    ctx.interpolationQuality = .medium
                    RenderCache.draw(image, in: ctx)
                    ctx.restoreGState()
                }
            }
        }
        Self.drawCourtBody(ctx, corners: corners, theme: theme, preset: appearancePreset,
                           decor: holiday, project: proj)
    }

    /// The court surface without its shadow: fills, service boxes, grain, and
    /// the decals that never move. Pure, so `prepareAppearance` can run it off
    /// the main thread (with its own `decor`, since a holiday's static decals
    /// read no state).
    private static func drawCourtBody(_ ctx: CGContext, corners: [CGPoint], theme: Theme,
                                      preset: AppearancePreset, decor: HolidayEffects,
                                      project proj: (CGFloat, CGFloat, CGFloat) -> CGPoint) {
        let quad = closedPath(corners)
        fillQuad(ctx, corners[0], corners[1], corners[2], corners[3], color: theme.courtSurface)

        // Service boxes (kitchen between kitchenNearZ..kitchenFarZ keeps the surface color)
        let kitchenNearZ = Court.kitchenNearZ, kitchenFarZ = Court.kitchenFarZ
        let box = theme.serviceBox
        // Near half: baseline (0) → near kitchen line
        fillQuad(ctx, proj(-1, 0, 0), proj(0, 0, 0), proj(0, kitchenNearZ, 0), proj(-1, kitchenNearZ, 0), color: box)
        fillQuad(ctx, proj(0, 0, 0),  proj(1, 0, 0), proj(1, kitchenNearZ, 0), proj(0, kitchenNearZ, 0),  color: box)
        // Far half: far kitchen line → far baseline (1)
        fillQuad(ctx, proj(-1, kitchenFarZ, 0), proj(0, kitchenFarZ, 0), proj(0, 1, 0), proj(-1, 1, 0), color: box)
        fillQuad(ctx, proj(0, kitchenFarZ, 0),  proj(1, kitchenFarZ, 0), proj(1, 1, 0), proj(0, 1, 0),  color: box)

        // Court surface texture — perspective-correct horizontal + vertical grain lines
        ctx.saveGState()
        ctx.addPath(quad)
        ctx.clip()

        // Horizontal rows (follow court depth perspective), one stroke for all
        ctx.setStrokeColor(theme.grainRow)
        ctx.setLineWidth(0.7)
        ctx.beginPath()
        var tz: CGFloat = -0.02
        while tz <= 1.1 {
            ctx.move(to: proj(-1.3, tz, 0)); ctx.addLine(to: proj(1.3, tz, 0))
            tz += 0.028
        }
        ctx.strokePath()

        // Vertical columns (fixed-width in world-x, narrow toward the far end)
        ctx.setStrokeColor(theme.grainCol)
        ctx.setLineWidth(0.5)
        ctx.beginPath()
        var tx: CGFloat = -1.15
        while tx <= 1.15 {
            ctx.move(to: proj(tx, -0.05, 0)); ctx.addLine(to: proj(tx, 1.05, 0))
            tx += 0.07
        }
        ctx.strokePath()

        if preset == .inkPaper {
            ArtTextures.drawCourt(ctx, theme: theme, project: { proj($0.x, $0.z, $0.y) })
        }
        // Holiday decals that never move are part of the cached surface
        if let h = preset.holiday {
            decor.drawCourtDecor(ctx, holiday: h, project: { proj($0.x, $0.z, $0.y) }, live: false)
        }
        ctx.restoreGState()
    }

    /// Court lines — under black light they glow, one blur pass for the whole
    /// group so the cost stays flat.
    private func drawCourtLines(_ ctx: CGContext, corners: [CGPoint], glow: Bool = true) {
        Self.drawCourtLines(ctx, corners: corners, theme: theme, glow: glow, glowBlur: glowBlur,
                            glowClip: region(corners, margin: glowBlur * 2.5 + 4), project: proj)
    }

    /// Pure, like `drawCourtBody`. `glowClip` bounds the glow's transparency layer.
    private static func drawCourtLines(_ ctx: CGContext, corners: [CGPoint], theme: Theme, glow: Bool,
                                       glowBlur: CGFloat, glowClip: CGRect,
                                       project: (CGFloat, CGFloat, CGFloat) -> CGPoint) {
        let glows = glow && theme.glowStrength > 0
        if glows {
            ctx.saveGState()
            // A transparency layer covers the whole clip, and its shadow blurs
            // all of it: bound it to the lines and their glow. (Drawn directly
            // while the camera moves, the clip would otherwise be the screen.)
            ctx.clip(to: glowClip)
            ctx.setShadow(offset: .zero, blur: glowBlur, color: theme.courtLine)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        strokeCourtLines(ctx, corners: corners, theme: theme, project: project)
        if glows {
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
    }

    /// The court lines' strokes, without their glow.
    private func strokeCourtLines(_ ctx: CGContext, corners: [CGPoint]) {
        Self.strokeCourtLines(ctx, corners: corners, theme: theme, project: proj)
    }

    private static func strokeCourtLines(_ ctx: CGContext, corners: [CGPoint], theme: Theme,
                                         project proj: (CGFloat, CGFloat, CGFloat) -> CGPoint) {
        let kitchenNearZ = Court.kitchenNearZ, kitchenFarZ = Court.kitchenFarZ
        ctx.setStrokeColor(theme.courtLine)
        ctx.setLineWidth(2.5)
        strokeQuad(ctx, corners[0], corners[1], corners[2], corners[3])   // outer boundary

        // Kitchen lines (across width)
        line(ctx, from: proj(-1, kitchenNearZ, 0), to: proj(1, kitchenNearZ, 0))
        line(ctx, from: proj(-1, kitchenFarZ, 0),  to: proj(1, kitchenFarZ, 0))

        // Center service lines (service zones only)
        ctx.setLineWidth(2.0)
        line(ctx, from: proj(0, 0, 0),            to: proj(0, kitchenNearZ, 0))
        line(ctx, from: proj(0, kitchenFarZ, 0),  to: proj(0, 1, 0))
    }

    // MARK: - Net (vertical band at z = 0.5, seen at an angle from the corner camera)

    private func netTopY(_ wx: CGFloat) -> CGFloat { Court.netTopY(wx) }

    private func drawNet(ctx: CGContext) {
        let scale = RenderCache.deviceScale(of: ctx)
        let sagSteps = 16
        let topPts: [CGPoint] = (0...sagSteps).map { i in
            let wx = -1 + 2 * CGFloat(i) / CGFloat(sagSteps)
            return proj(wx, 0.5, netTopY(wx))
        }
        let bl = proj(-1, 0.5, 0), br = proj(1, 0.5, 0)
        if let cached = netSlot.image(for: courtKey(scale: scale), settle: true, make: {
            RenderCache.render(region(topPts + [bl, br], margin: glowBlur * 2.5 + 6), scale: scale) {
                self.drawNetBody($0, topPts: topPts, bl: bl, br: br)
            }
        }) {
            RenderCache.draw(cached, in: ctx)
        } else {
            drawNetBody(ctx, topPts: topPts, bl: bl, br: br)
        }
        if let h = appearancePreset.holiday {
            RenderProfiler.measure(.netDecor) {
                holiday.drawNetDecor(ctx, holiday: h, project: proj, scale: bounds.height)
            }
        }

        // Posts: center + sides
        drawPost(ctx, atX: 0)
        drawPost(ctx, atX: -1)
        drawPost(ctx, atX: 1)
    }

    /// Mesh, strands and the top tape.
    private func drawNetBody(_ ctx: CGContext, topPts: [CGPoint], bl: CGPoint, br: CGPoint) {
        let sagSteps = topPts.count - 1
        // Mesh body (top edge follows the sag)
        ctx.setFillColor(theme.netMesh)
        ctx.beginPath()
        ctx.move(to: bl)
        ctx.addLine(to: br)
        for p in topPts.reversed() { ctx.addLine(to: p) }
        ctx.closePath()
        ctx.fillPath()

        // Vertical strands, one stroke for all
        ctx.setStrokeColor(theme.netStrand)
        ctx.setLineWidth(0.8)
        let vSteps = 55
        ctx.beginPath()
        for i in 0...vSteps {
            let wx = -1 + 2 * CGFloat(i) / CGFloat(vSteps)
            ctx.move(to: proj(wx, 0.5, 0)); ctx.addLine(to: proj(wx, 0.5, netTopY(wx)))
        }
        ctx.strokePath()
        // Horizontal strands (each follows the sag at its height fraction)
        let hSteps = 10
        for i in 1..<hSteps {
            let f = CGFloat(i) / CGFloat(hSteps)
            ctx.beginPath()
            for j in 0...sagSteps {
                let wx = -1 + 2 * CGFloat(j) / CGFloat(sagSteps)
                let p = proj(wx, 0.5, f * netTopY(wx))
                j == 0 ? ctx.move(to: p) : ctx.addLine(to: p)
            }
            ctx.strokePath()
        }

        // Top tape (glows under black light)
        if theme.glowStrength > 0 {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: glowBlur, color: theme.netTape)
        }
        ctx.setStrokeColor(theme.netTape)
        ctx.setLineWidth(5.0)
        ctx.beginPath()
        for (i, p) in topPts.enumerated() {
            i == 0 ? ctx.move(to: p) : ctx.addLine(to: p)
        }
        ctx.strokePath()
        if theme.glowStrength > 0 { ctx.restoreGState() }
        if let h = appearancePreset.holiday {
            holiday.drawNetStatic(ctx, holiday: h, project: proj, scale: bounds.height)
        }
    }

    private func drawPost(_ ctx: CGContext, atX wx: CGFloat) {
        let base = proj(wx, 0.5, 0)
        let top  = proj(wx, 0.5, netTopY(wx))
        let w: CGFloat = 0.25 * ppf(atWx: wx, atWz: 0.5)
        ctx.setStrokeColor(theme.netPost)
        ctx.setLineWidth(w)
        ctx.setLineCap(.round)
        Self.line(ctx, from: base, to: top)
        ctx.setLineCap(.butt)
    }

    // MARK: - Ball shadow

    private func drawBallShadow(ctx: CGContext) {
        let ball = engine.ball
        let sp = proj(ball.x, ball.z, 0)
        let fade = max(0, 1 - ball.y / 0.6)
        let s = ppf(atWx: ball.x, atWz: ball.z)
        let rw: CGFloat = max(minBallPx, ballRFt * s) * 1.1 * fade
        let rh: CGFloat = rw * 0.30
        // Soft penumbra
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.12 * fade))
        ctx.fillEllipse(in: CGRect(x: sp.x - rw * 1.5, y: sp.y - rh * 1.5, width: rw * 3, height: rh * 3))
        // Hard core shadow
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.45 * fade))
        ctx.fillEllipse(in: CGRect(x: sp.x - rw, y: sp.y - rh, width: rw * 2, height: rh * 2))
    }

    // MARK: - Trail

    private func drawTrail(ctx: CGContext, behindNet: Bool) {
        let trailPoints = engine.trailPoints
        if appearancePreset == .inkPaper {
            ArtTextures.drawInkTrail(ctx, points: trailPoints, color: theme.ballTrail, behindNet: behindNet,
                                     project: proj, radius: {
                max(self.minBallPx, self.ballRFt * self.ppf(atWx: $0.x, atWz: $0.z))
            }, isBehindNet: isBehindNet)
            return
        }
        let count = trailPoints.count
        if let h = appearancePreset.holiday {
            var points: [HolidayTrailPoint] = []
            for (i, t) in trailPoints.enumerated() where isBehindNet(t) == behindNet {
                points.append(HolidayTrailPoint(point: proj(t),
                                                radius: max(minBallPx, ballRFt * ppf(atWx: t.x, atWz: t.z)),
                                                frac: CGFloat(i) / CGFloat(count), index: i))
            }
            holiday.drawTrail(ctx, holiday: h, points: points)
            return
        }
        let trailColor = theme.ballTrail.cgColor
        for (i, t) in trailPoints.enumerated() {
            guard isBehindNet(t) == behindNet else { continue }
            let frac = CGFloat(i) / CGFloat(count)
            let r = max(minBallPx, ballRFt * ppf(atWx: t.x, atWz: t.z)) * frac
            let p = proj(t)
            ctx.setFillColor(trailColor.copy(alpha: frac * 0.28) ?? trailColor)
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
    }

    // MARK: - Ball (yellow holed pickleball)

    /// The ball's on-screen direction of travel, for the holiday arrow and
    /// rocket. The newest trail point is the ball itself, so look a few points
    /// back; a ball barely moving on screen keeps the last heading.
    private var lastBallHeading: CGFloat = 0

    private func ballHeading(to p: CGPoint) -> CGFloat {
        let trail = engine.trailPoints
        guard trail.count >= 2 else { return lastBallHeading }
        let back = proj(trail[max(0, trail.count - 4)])
        let dx = p.x - back.x, dy = p.y - back.y
        if hypot(dx, dy) > 0.5 { lastBallHeading = atan2(dy, dx) }
        return lastBallHeading
    }

    private func drawBall(ctx: CGContext) {
        let ball = engine.ball
        let p = proj(ball)
        let s = ppf(atWx: ball.x, atWz: ball.z)
        let r: CGFloat = max(minBallPx, ballRFt * s)
        let rim: CGFloat = max(0.6, r * 0.09)
        if let h = appearancePreset.holiday {
            holiday.drawBall(ctx, holiday: h, theme: theme, center: p, radius: r, spin: engine.ballSpin,
                             heading: ballHeading(to: p))
            return
        }

        // Under black light the ball itself glows
        if theme.glowStrength > 0 {
            ctx.saveGState()
            // A transparency layer covers the whole clip, and its shadow blurs
            // all of it: bound both to the ball and its glow, not the screen.
            let blur = r * 1.4 * theme.glowStrength
            let reach = r + rim + blur * 2 + 2
            ctx.clip(to: CGRect(x: p.x - reach, y: p.y - reach, width: reach * 2, height: reach * 2))
            ctx.setShadow(offset: .zero, blur: blur, color: theme.ballBody)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }

        // Dark outline ring
        ctx.setFillColor(theme.ballOutline)
        ctx.fillEllipse(in: CGRect(x: p.x - r - rim, y: p.y - r - rim,
                                   width: (r + rim) * 2, height: (r + rim) * 2))

        // Ball body
        ctx.setFillColor(theme.ballBody)
        ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))

        // Transparent holes — punch through with .clear so the court shows through
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y)
        ctx.rotate(by: engine.ballSpin)
        ctx.setBlendMode(.clear)
        let hr: CGFloat = max(0.6, r * 0.15)
        // Inner ring: 5 holes evenly spaced
        for i in 0..<5 {
            let a = CGFloat(i) / 5 * .pi * 2
            let hx = cos(a) * r * 0.40
            let hy = sin(a) * r * 0.40
            ctx.fillEllipse(in: CGRect(x: hx - hr, y: hy - hr, width: hr * 2, height: hr * 2))
        }
        // Outer ring: 6 holes offset by π/6 for asymmetry (makes spin obvious)
        for i in 0..<6 {
            let a = CGFloat(i) / 6 * .pi * 2 + .pi / 6
            let hx = cos(a) * r * 0.72
            let hy = sin(a) * r * 0.72
            ctx.fillEllipse(in: CGRect(x: hx - hr, y: hy - hr, width: hr * 2, height: hr * 2))
        }
        ctx.restoreGState()

        // Fixed highlight (light direction doesn't rotate with ball)
        ctx.setFillColor(theme.ballHighlight)
        ctx.fillEllipse(in: CGRect(x: p.x - r * 0.38, y: p.y + r * 0.15,
                                   width: r * 0.76, height: r * 0.50))

        if theme.glowStrength > 0 {
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
    }

    // MARK: - Paddle (PNG sprite at regulation size)

    // Sprite geometry measured from the asset's alpha profile: fractions of the
    // image height, from the bottom, for the grip junction (rotation pivot) and
    // the face center (ball contact point).
    private static let paddleAspect:         CGFloat = 0.514   // width / height
    private static let paddlePivotFrac:      CGFloat = 0.38
    private static let paddleFaceCenterFrac: CGFloat = 0.695

    // Loaded once; the extra paths let the offscreen preview harness (which
    // compiles this view outside the saver bundle) find the asset too.
    private static let paddleImage: CGImage? = {
        let candidates: [URL?] = [
            Bundle(for: PickleballScreensaverView.self).url(forResource: "paddle", withExtension: "png"),
            Bundle.main.url(forResource: "paddle", withExtension: "png"),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent("paddle.png"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("PickleballScreensaver/Resources/paddle.png"),
        ]
        for c in candidates {
            if let c, let img = NSImage(contentsOf: c),
               let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) { return cg }
        }
        return nil
    }()

    // Theme-tinted paddle sprite, recolored once per theme change (never per
    // frame — four paddles draw at 60 fps)
    private var tintedPaddleCache: [Int: CGImage] = [:]

    private func paddleSprite(facing: CGFloat) -> CGImage? {
        guard let base = Self.paddleImage else { return nil }
        let key = facing > 0 ? 0 : 1
        if let cached = tintedPaddleCache[key] { return cached }
        let img = Self.makePaddleSprite(base: base, theme: theme, preset: appearancePreset, facing: facing)
        tintedPaddleCache[key] = img
        return img
    }

    /// A team's paddle sprite for an appearance: the tinted sprite, or on a
    /// holiday its costume. Pure, so it can be prepared off the main thread.
    private static func makePaddleSprite(base: CGImage, theme: Theme, preset: AppearancePreset,
                                         facing: CGFloat) -> CGImage {
        // Holidays swap the head for a costume; the cache is cleared whenever
        // the appearance changes.
        if let h = preset.holiday,
           let costume = HolidayCostumes.paddleSprite(holiday: h, base: base, team: theme.teamColor(facing: facing)) {
            return costume
        }
        let tint = theme.teamColor(facing: facing).withAlphaComponent(0.65)
        guard let bctx = CGContext(data: nil, width: base.width, height: base.height,
                                   bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return base }
        let rect = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        bctx.draw(base, in: rect)
        bctx.setBlendMode(.sourceAtop)   // keep the sprite's texture, wash with neon
        bctx.setFillColor(tint.cgColor)
        bctx.fill(rect)
        return bctx.makeImage() ?? base
    }

    // Smaller copies of the tinted sprites. A paddle is drawn only 60–200
    // device pixels tall, and resampling the 1024-pixel sprite that far, four
    // times a frame, cost more than the rest of the paddle. Each level is made
    // once per theme from the full sprite, at the smallest power-of-two height
    // at least twice the drawn height, so the final draw still minifies.
    private var paddleMipCache: [Int: CGImage] = [:]

    private func paddleSprite(facing: CGFloat, deviceHeight: CGFloat) -> CGImage? {
        guard let full = paddleSprite(facing: facing) else { return nil }
        var height = 64
        while CGFloat(height) < deviceHeight * 2 && height < full.height / 2 { height *= 2 }
        guard height < full.height / 2 else { return full }
        let key = (facing > 0 ? 0 : 1) | height << 1
        if let cached = paddleMipCache[key] { return cached }
        guard let image = Self.makePaddleMip(full, height: height) else { return full }
        paddleMipCache[key] = image
        return image
    }

    /// `full` resampled to `height` pixels tall. Pure, for `prepareAppearance`.
    private static func makePaddleMip(_ full: CGImage, height: Int) -> CGImage? {
        let width = max(1, Int((CGFloat(height * full.width) / CGFloat(full.height)).rounded()))
        guard let bctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: RenderCache.sRGB,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        bctx.interpolationQuality = .high
        bctx.draw(full, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bctx.makeImage()
    }

    // Pre-blurred drop-shadow silhouettes of the tinted sprites, made once per
    // theme. `pad` is the blur margin around the sprite, as a fraction of its height.
    private var paddleShadowCache: [Int: (image: CGImage, pad: CGFloat)] = [:]

    private func paddleShadow(facing: CGFloat) -> (image: CGImage, pad: CGFloat)? {
        let key = facing > 0 ? 0 : 1
        if let cached = paddleShadowCache[key] { return cached }
        guard let sprite = paddleSprite(facing: facing),
              let result = Self.makePaddleShadow(sprite) else { return nil }
        paddleShadowCache[key] = result
        return result
    }

    private static func makePaddleShadow(_ sprite: CGImage) -> (image: CGImage, pad: CGFloat)? {
        // Blur and offset match the old live shadow: 0.10 and (0.05, -0.06) of
        // the paddle height. The silhouette is soft, so 256 px tall is plenty.
        let h: CGFloat = 256
        let w = (h * Self.paddleAspect).rounded()
        let blur = 0.10 * h
        let pad = (blur * 1.5).rounded()
        let width = Int(w + pad * 2), height = Int(h + pad * 2)
        guard let bctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: RenderCache.sRGB,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Draw the sprite outside the bitmap; only its shadow lands inside.
        let shift = CGFloat(width) + 8
        bctx.setShadow(offset: CGSize(width: -shift, height: 0), blur: blur,
                       color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
        bctx.interpolationQuality = .high
        bctx.draw(sprite, in: CGRect(x: pad + shift, y: pad, width: w, height: h))
        guard let image = bctx.makeImage() else { return nil }
        return (image: image, pad: pad / h)
    }

    private func drawPaddle(ctx: CGContext, state: PlayerState, wz: CGFloat, side: CGFloat) {
        let wx = engine.paddleWx(state)
        let hPx = paddleLenFt * ppf(atWx: wx, atWz: wz)
        let wPx = hPx * Self.paddleAspect

        // The face center rides the stroke path (back-and-down, low-to-high,
        // finish, recover); the grip pivot hangs off it along the paddle axis.
        // At contact the face is horizontal and the face center lands exactly
        // on the ball; at every other pose the same offset keeps the paddle
        // rotating rigidly about the grip.
        let face = proj(wx, wz + state.faceDZ, state.faceY)
        let faceCenterPx = (Self.paddleFaceCenterFrac - Self.paddlePivotFrac) * hPx
        // The on-screen rotation comes from a screen-space basis at the face
        // center's true court position: N = this player's projected toward-net
        // axis, U = projected world-up; the paddle axis is N tilted toward U by
        // the swing angle (0 = face at the net, readyAngle = held upright).
        // The corner camera projects the far player's N down-screen, which
        // would put the head under the ball at contact (a slice/dig pose), so
        // N is lifted to the local screen horizontal by removing its downward
        // component: the head then always RISES into the ball — hanging low in
        // the windup, blade just above horizontal at the strike, high finish.
        // Subtracting the component once is a projection; the earlier 2x
        // (reflect-N-upright) was orientation-reversing and made the far
        // handle appear to strike, and 0x (raw basis) made the head scoop
        // under the ball. min(0, ·) is the identity for the near player and
        // at the crossover, so the pose stays continuous while yaw-spinning.
        let kFt: CGFloat = 0.5   // probe length in feet
        let wzF = wz + state.faceDZ
        let upTip  = proj(wx, wzF, state.faceY + kFt / ftPerY)
        let netTip = proj(wx, wzF + side * kFt / ftPerZ, state.faceY)
        let uLen = max(1e-9, hypot(upTip.x - face.x, upTip.y - face.y))
        let ux = (upTip.x - face.x) / uLen, uy = (upTip.y - face.y) / uLen
        var nx = netTip.x - face.x, ny = netTip.y - face.y
        let nLen = hypot(nx, ny)
        let downAmt = min(0, nx * ux + ny * uy)
        nx -= downAmt * ux
        ny -= downAmt * uy
        let ax = cos(state.swingAngle) * nx + sin(state.swingAngle) * (upTip.x - face.x)
        let ay = cos(state.swingAngle) * ny + sin(state.swingAngle) * (upTip.y - face.y)
        let phi = atan2(ay, ax) - .pi / 2
        // Face-pinned pivot: the face center rides the stroke path and the grip
        // hangs off it. Reads correctly up close, where the path's toward-net
        // sweep carries the whole paddle up-screen through contact.
        let facePivot = CGPoint(x: face.x + faceCenterPx * sin(phi),
                                y: face.y - faceCenterPx * cos(phi))
        // Grip-pinned pivot: the hand is anchored near the strike point (riding
        // the height sweep plus a fraction of the depth lunge) and the HEAD
        // whips around it — hanging low in the windup, through the ball, up to
        // the finish. Needed on the far side, where the toward-net sweep runs
        // down-screen: face-pinning there leaves the head static and the handle
        // doing the visible swinging.
        let nClLen = max(1e-9, hypot(nx, ny))
        let anchor = proj(wx, wz + state.contactDZ, state.faceY)
        let gripFollow: CGFloat = 0.35   // how much of the depth lunge the hand follows
        let gripPivot = CGPoint(
            x: anchor.x + gripFollow * (face.x - anchor.x) - faceCenterPx * nx / nClLen,
            y: anchor.y + gripFollow * (face.y - anchor.y) - faceCenterPx * ny / nClLen)
        // Blend by how far the raw N dips below the local horizontal: 0 for the
        // near player (bit-identical face-pinning), ~0.9 for the far player.
        // Both pivots coincide exactly at the contact pose (faceDZ = contactDZ, axis =
        // clamped N), so the ball always lands on the face center, and the
        // blend stays continuous through the turntable spin.
        let w = nLen > 1e-9 ? min(1, -downAmt / nLen) : 0
        let pivot = CGPoint(x: facePivot.x + w * (gripPivot.x - facePivot.x),
                            y: facePivot.y + w * (gripPivot.y - facePivot.y))

        // The far paddle is seen from its other side, and a backhand shows the
        // paddle's other face; either flips the sprite artwork about its long
        // axis. A backhand is contact away from the forehand side, which for a
        // lefty is the mirror of a righty's.
        let backhand = state.swingPhase && state.stance != side * state.hand
        let flipped = (side < 0) != backhand
        // Sprite is authored upright: handle hangs DOWN from the grip pivot,
        // face extends UP; the image rect places the pivot at the grip junction
        let spriteRect = CGRect(x: -wPx / 2, y: -Self.paddlePivotFrac * hPx,
                                width: wPx, height: hPx)

        // The drop shadow is a pre-blurred silhouette drawn under the sprite:
        // the same look as a live shadow without a blur pass per paddle per
        // frame. A shadow's offset ignores the rotation, so the silhouette is
        // offset in screen space and then posed like the paddle.
        let sprite = paddleSprite(facing: side,
                                  deviceHeight: hPx * RenderCache.deviceScale(of: ctx))
        if sprite != nil, let shadow = paddleShadow(facing: side) {
            RenderProfiler.measure(.paddleShadow) {
                ctx.saveGState()
                ctx.translateBy(x: pivot.x + 0.05 * hPx, y: pivot.y - 0.06 * hPx)
                ctx.rotate(by: phi)
                if flipped { ctx.scaleBy(x: -1, y: 1) }
                let pad = shadow.pad * hPx
                ctx.interpolationQuality = .medium
                ctx.draw(shadow.image, in: spriteRect.insetBy(dx: -pad, dy: -pad))
                ctx.restoreGState()
            }
        }

        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: phi)
        if flipped {
            ctx.scaleBy(x: -1, y: 1)
        }
        if let img = sprite {
            RenderProfiler.measure(.paddleSprite) {
                ctx.interpolationQuality = .high
                ctx.draw(img, in: spriteRect)
            }
        } else {
            ctx.setShadow(offset: CGSize(width: 0.05 * hPx, height: -0.06 * hPx),
                          blur: 0.10 * hPx,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
            // Fallback silhouette so a packaging mistake never hides the paddles
            let handleW = 0.27 * wPx
            ctx.setFillColor(theme.teamColor(facing: side).cgColor)
            ctx.addPath(CGPath(roundedRect: CGRect(x: -handleW / 2, y: spriteRect.minY,
                                                   width: handleW, height: Self.paddlePivotFrac * hPx),
                               cornerWidth: handleW * 0.3, cornerHeight: handleW * 0.3, transform: nil))
            ctx.addPath(CGPath(roundedRect: CGRect(x: -wPx / 2, y: 0,
                                                   width: wPx, height: (1 - Self.paddlePivotFrac) * hPx),
                               cornerWidth: wPx * 0.15, cornerHeight: wPx * 0.15, transform: nil))
            ctx.fillPath()
        }

        ctx.restoreGState()
    }

    // MARK: - Overlay style (widget-style left rail)

    private struct Rail { var x, width, pad, corner, gap: CGFloat }

    private func overlayUnit(_ rect: NSRect) -> CGFloat { Self.overlayUnit(of: rect) }
    private static func overlayUnit(of rect: NSRect) -> CGFloat { min(rect.height, rect.width / 1.6) }

    private func railMetrics(_ rect: NSRect) -> Rail {
        let unit = overlayUnit(rect)
        return Rail(x: unit * 0.05,
                    width: min(rect.width * 0.35, unit * 0.82),
                    pad: unit * 0.018,
                    corner: unit * 0.022,
                    gap: unit * 0.02)
    }

    // SF Rounded variant of the system font; falls back to plain SF
    private func roundedFont(_ size: CGFloat, _ weight: NSFont.Weight, monoDigits: Bool = false) -> NSFont {
        Self.makeRoundedFont(size, weight, monoDigits: monoDigits)
    }

    private static func makeRoundedFont(_ size: CGFloat, _ weight: NSFont.Weight,
                                        monoDigits: Bool = false) -> NSFont {
        let base = monoDigits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                              : NSFont.systemFont(ofSize: size, weight: weight)
        guard let desc = base.fontDescriptor.withDesign(.rounded),
              let f = NSFont(descriptor: desc, size: size) else { return base }
        return f
    }

    // Alpha tiers: 0.95 primary, 0.60 secondary, 0.40 tertiary
    private func textAttrs(_ size: CGFloat, _ weight: NSFont.Weight, alpha: CGFloat,
                           color: NSColor? = nil, monoDigits: Bool = false,
                           kern: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [
            .font: roundedFont(size, weight, monoDigits: monoDigits),
            .foregroundColor: (color ?? theme.textPrimary).withAlphaComponent(alpha),
        ]
        if kern != 0 { attrs[.kern] = kern }
        return attrs
    }

    // Small ALL-CAPS section header with wide tracking
    private func kickerAttrs(_ size: CGFloat, color: NSColor? = nil,
                             alpha: CGFloat = 0.40) -> [NSAttributedString.Key: Any] {
        textAttrs(size, .semibold, alpha: alpha, color: color, kern: size * 0.14)
    }

    // Translucent rounded "glass" panel background, shared by the rail cards,
    // the scoreboard pill, and the floating court clock
    /// `shadowBlur` nil leaves the shadow out (drawn apart, under the panel).
    private func drawGlassPanel(_ ctx: CGContext, rect: CGRect, corner: CGFloat, shadowBlur: CGFloat?,
                                fillColor: CGColor? = nil) {
        let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
        ctx.saveGState()
        if let shadowBlur {
            ctx.setShadow(offset: CGSize(width: 0, height: -shadowBlur * 0.3), blur: shadowBlur,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.22))
        }
        ctx.setFillColor(fillColor ?? theme.glassFill)
        ctx.addPath(path); ctx.fillPath()
        ctx.restoreGState()
        ctx.setStrokeColor(theme.glassStroke)
        ctx.setLineWidth(1)
        ctx.addPath(path); ctx.strokePath()
    }

    // Translucent rounded "glass" panel; returns the padded content rect
    @discardableResult
    private func drawCard(_ ctx: CGContext, _ rail: Rail, top: CGFloat, height: CGFloat,
                          draw: Bool = true) -> CGRect {
        let rect = CGRect(x: rail.x, y: top - height, width: rail.width, height: height)
        if draw {
            if collectedCards != nil {
                collectedCards?.append(rect)   // its shadow is drawn apart (overlayItems)
                drawGlassPanel(ctx, rect: rect, corner: rail.corner, shadowBlur: nil, fillColor: theme.cardFill)
            } else {
                drawGlassPanel(ctx, rect: rect, corner: rail.corner, shadowBlur: rail.pad, fillColor: theme.cardFill)
            }
        }
        return rect.insetBy(dx: rail.pad, dy: rail.pad)
    }

    // Tinted SF Symbol anchored at its bottom-left corner; returns the drawn rect
    @discardableResult
    private func drawSymbol(_ name: String, at origin: CGPoint, size: CGFloat,
                            alpha: CGFloat, color: NSColor? = nil) -> CGRect {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return CGRect(origin: origin, size: .zero)
        }
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
            .applying(.init(paletteColors: [(color ?? theme.textPrimary).withAlphaComponent(alpha)]))
        let img = base.withSymbolConfiguration(config) ?? base
        let scale = img.size.height > 0 ? size / img.size.height : 1
        let rect = CGRect(x: origin.x, y: origin.y, width: img.size.width * scale, height: size)
        img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        return rect
    }

    // MARK: - Clock (bottom-right corner, no card)

    private func drawCourtClock(ctx: CGContext, rect: NSRect, now: Date) {
        let text = clockStrings(at: now)
        Self.drawClock(ctx, rect: rect, time: text.time, date: text.date, theme: theme,
                       preset: appearancePreset, mask: gradientTextMask)
    }

    /// Pure, like `drawGradientText`, so `prepareAppearance` can draw the clock
    /// off the main thread.
    private static func drawClock(_ ctx: CGContext, rect: NSRect, time: String, date: String, theme: Theme,
                                  preset: AppearancePreset,
                                  mask: (NSAttributedString, CGSize, CGFloat) -> CGImage?) {
        let unit = overlayUnit(of: rect)
        // Monoton (the download page's brand face) is far wider than SF, so the
        // time is set a little smaller and the date a little larger than before
        // to keep its thin inline strokes legible.
        let usesBrand = BrandFont.font(12) != nil
        let tSize = unit * (usesBrand ? 0.050 : 0.060)
        let dSize = unit * (usesBrand ? 0.026 : 0.023)
        let margin = unit * 0.05

        let timeAS = NSAttributedString(string: time,
                                        attributes: brandAttrs(tSize, .bold, monoDigits: true, theme: theme))
        let dateAS = NSAttributedString(string: date,
                                        attributes: brandAttrs(dSize, .semibold, theme: theme))
        let timeSz = timeAS.size(), dateSz = dateAS.size()

        let dateY = margin
        let timeY = dateY + dSize * (usesBrand ? 1.7 : 1.5)
        drawGradientText(ctx, dateAS, at: CGPoint(x: rect.width - margin - dateSz.width, y: dateY),
                         alpha: 0.80, glowBlur: dSize * 0.24, theme: theme, preset: preset, mask: mask)
        drawGradientText(ctx, timeAS, at: CGPoint(x: rect.width - margin - timeSz.width, y: timeY),
                         alpha: 1, glowBlur: tSize * 0.24, theme: theme, preset: preset, mask: mask)
    }

    /// Monoton with the site's 0.04em tracking; SF Rounded when it isn't available.
    private func brandAttrs(_ size: CGFloat, _ fallbackWeight: NSFont.Weight,
                            monoDigits: Bool = false) -> [NSAttributedString.Key: Any] {
        Self.brandAttrs(size, fallbackWeight, monoDigits: monoDigits, theme: theme)
    }

    private static func brandAttrs(_ size: CGFloat, _ fallbackWeight: NSFont.Weight, monoDigits: Bool = false,
                                   theme: Theme) -> [NSAttributedString.Key: Any] {
        guard let font = BrandFont.font(size) else {
            return [.font: makeRoundedFont(size, fallbackWeight, monoDigits: monoDigits),
                    .foregroundColor: theme.textPrimary]
        }
        return [.font: font, .kern: size * 0.04, .foregroundColor: theme.textPrimary]
    }

    // White-on-black coverage masks for gradient text, keyed by string, font
    // size and device scale. The clock text changes once a minute.
    private var gradientMaskCache: [String: CGImage] = [:]

    private func gradientTextMask(_ string: NSAttributedString, size: CGSize, scale: CGFloat) -> CGImage? {
        let fontSize = (string.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
        let key = "\(string.string)|\(fontSize)|\(scale)"
        if let cached = gradientMaskCache[key] { return cached }
        guard let image = Self.makeTextMask(string, size: size, scale: scale) else { return nil }
        if gradientMaskCache.count > 8 { gradientMaskCache.removeAll() }
        gradientMaskCache[key] = image
        return image
    }

    /// `gradientTextMask` without the cache, for any thread.
    private static func makeTextMask(_ string: NSAttributedString, size: CGSize, scale: CGFloat) -> CGImage? {
        let w = Int(ceil(size.width * scale)), h = Int(ceil(size.height * scale))
        guard w > 0, h > 0,
              let bmp = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        bmp.setFillColor(gray: 0, alpha: 1)
        bmp.fill(CGRect(x: 0, y: 0, width: w, height: h))
        bmp.scaleBy(x: scale, y: scale)
        let white = NSMutableAttributedString(attributedString: string)
        white.addAttribute(.foregroundColor, value: NSColor.white,
                           range: NSRange(location: 0, length: white.length))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bmp, flipped: false)
        white.draw(at: .zero)
        NSGraphicsContext.restoreGraphicsState()
        return bmp.makeImage()
    }

    /// Draws `string` filled with the theme's left-to-right clock gradient and
    /// haloed by its neon glow (or a soft dark shadow when the theme has none),
    /// like the download page's brand title.
    private func drawGradientText(_ ctx: CGContext, _ string: NSAttributedString, at origin: CGPoint,
                                  alpha: CGFloat, glowBlur: CGFloat) {
        Self.drawGradientText(ctx, string, at: origin, alpha: alpha, glowBlur: glowBlur,
                              theme: theme, preset: appearancePreset, mask: gradientTextMask)
    }

    /// Pure: `mask` makes the text's coverage mask (cached on the main thread).
    private static func drawGradientText(_ ctx: CGContext, _ string: NSAttributedString, at origin: CGPoint,
                                         alpha: CGFloat, glowBlur: CGFloat, theme: Theme,
                                         preset: AppearancePreset,
                                         mask makeMask: (NSAttributedString, CGSize, CGFloat) -> CGImage?) {
        guard string.length > 0 else { return }
        let size = string.size()
        let scale = max(1, abs(ctx.userSpaceToDeviceSpaceTransform.a))
        let stops = theme.clockGradient
        // Three stops sit at 0 / 45 / 100 %, as in the site's CSS gradient.
        let locations: [CGFloat] = stops.count == 3 ? [0, 0.45, 1]
            : stops.indices.map { CGFloat($0) / CGFloat(max(1, stops.count - 1)) }
        guard stops.count >= 2, let mask = makeMask(string, size, scale),
              let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                        colors: stops as CFArray, locations: locations) else {
            string.draw(at: origin)
            return
        }
        let rect = CGRect(x: origin.x, y: origin.y,
                          width: CGFloat(mask.width) / scale, height: CGFloat(mask.height) / scale)
        ctx.saveGState()
        ctx.setAlpha(alpha)
        if let glow = theme.clockGlow {
            ctx.setShadow(offset: .zero, blur: glowBlur, color: glow)
        } else if preset != .inkPaper {
            ctx.setShadow(offset: CGSize(width: 0, height: -glowBlur * 0.12), blur: glowBlur * 0.5,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.60))
        }
        // The shadow applies to the composited layer, so the glow follows the
        // letterforms rather than the gradient's bounding box. A transparency
        // layer covers the whole clip, and its shadow blurs all of it: bound it
        // to the text and its glow, not the clock's wide bitmap (35 ms at 4K).
        let reach = glowBlur * 2 + 2
        ctx.clip(to: rect.insetBy(dx: -reach, dy: -reach))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.clip(to: rect, mask: mask)
        ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.midY),
                               end: CGPoint(x: rect.maxX, y: rect.midY), options: [])
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    // MARK: - Weather card

    /// Outer height of the weather card, so the tournaments card can be placed
    /// below it without drawing it.
    private func weatherCardHeight(_ rect: NSRect, _ rail: Rail, _ snap: WeatherSnapshot) -> CGFloat {
        let kSize = overlayUnit(rect) * 0.016
        let kickerH = kSize * 1.6
        let bigSize = overlayUnit(rect) * 0.052
        let rowH = overlayUnit(rect) * 0.020 * 1.6
        let badgeH = overlayUnit(rect) * 0.032
        let rowCount: CGFloat = snap.tomorrowMax != nil ? 4 : 3
        return kickerH + bigSize * 1.35 + rowH * rowCount + rail.pad * 0.8 + badgeH + rail.pad * 2
    }

    /// Top of the tournaments card: below the weather card when it draws.
    private func tournamentsTop(_ rect: NSRect, _ rail: Rail) -> CGFloat {
        let top = rect.height * 0.95
        guard let snap = weatherProvider?.snapshot else { return top }
        return top - weatherCardHeight(rect, rail, snap) - rail.gap
    }

    private func drawWeather(ctx: CGContext, rect: NSRect, rail: Rail, top: CGFloat) -> CGFloat {
        guard let snap = weatherProvider?.snapshot else { return top }
        let kSize = overlayUnit(rect) * 0.016
        let kickerH = kSize * 1.6
        let bigSize = overlayUnit(rect) * 0.052
        let rowSize = overlayUnit(rect) * 0.020
        let rowH = rowSize * 1.6
        let badgeH = overlayUnit(rect) * 0.032

        let content = drawCard(ctx, rail, top: top, height: weatherCardHeight(rect, rail, snap))
        let secondary = textAttrs(rowSize, .regular, alpha: 0.60)

        var y = content.maxY - kickerH
        let place = weatherProvider?.settings.locationName.uppercased() ?? ""
        NSAttributedString(string: place.isEmpty ? "WEATHER" : "WEATHER · \(place)",
                           attributes: kickerAttrs(kSize))
            .draw(at: NSPoint(x: content.minX, y: y))

        // Current temperature + condition
        y -= bigSize * 1.35
        let sym = drawSymbol(WMOCode.symbol(snap.weatherCode),
                             at: CGPoint(x: content.minX, y: y + bigSize * 0.12),
                             size: bigSize * 0.9, alpha: 0.90)
        let tempAS = NSAttributedString(string: snap.tempText(snap.temperature),
                                        attributes: textAttrs(bigSize, .semibold, alpha: 0.95,
                                                              monoDigits: true))
        let tempX = sym.maxX + bigSize * 0.25
        tempAS.draw(at: NSPoint(x: tempX, y: y))
        NSAttributedString(string: WMOCode.label(snap.weatherCode), attributes: secondary)
            .draw(at: NSPoint(x: tempX + tempAS.size().width + bigSize * 0.3, y: y + bigSize * 0.12))

        // Feels-like + wind
        y -= rowH
        NSAttributedString(string: "Feels \(snap.tempText(snap.apparentTemperature))  ·  Wind \(snap.windText)",
                           attributes: secondary)
            .draw(at: NSPoint(x: content.minX, y: y))

        // Today's range + rain chance
        y -= rowH
        NSAttributedString(string: "H \(snap.tempText(snap.todayMax))  L \(snap.tempText(snap.todayMin))"
                                 + "  ·  Rain \(snap.todayPrecipProb)%",
                           attributes: secondary)
            .draw(at: NSPoint(x: content.minX, y: y))

        // Sunrise / sunset
        y -= rowH
        var sx = content.minX
        sx = drawSymbol("sunrise.fill", at: CGPoint(x: sx, y: y + rowSize * 0.05),
                        size: rowSize * 1.05, alpha: 0.60).maxX + rowSize * 0.35
        let riseAS = NSAttributedString(string: snap.sunrise,
                                        attributes: textAttrs(rowSize, .regular, alpha: 0.60,
                                                              monoDigits: true))
        riseAS.draw(at: NSPoint(x: sx, y: y))
        sx += riseAS.size().width + rowSize * 1.1
        sx = drawSymbol("sunset.fill", at: CGPoint(x: sx, y: y + rowSize * 0.05),
                        size: rowSize * 1.05, alpha: 0.60).maxX + rowSize * 0.35
        NSAttributedString(string: snap.sunset,
                           attributes: textAttrs(rowSize, .regular, alpha: 0.60, monoDigits: true))
            .draw(at: NSPoint(x: sx, y: y))

        // Compact tomorrow line
        if let tMax = snap.tomorrowMax, let tMin = snap.tomorrowMin {
            y -= rowH
            var s = "Tomorrow \(snap.tempText(tMax)) / \(snap.tempText(tMin))"
            if let p = snap.tomorrowPrecipProb { s += "  ·  Rain \(p)%" }
            NSAttributedString(string: s, attributes: textAttrs(rowSize, .regular, alpha: 0.40))
                .draw(at: NSPoint(x: content.minX, y: y))
        }

        // Play badge pill
        y -= rail.pad * 0.8 + badgeH
        drawPlayBadge(ctx, verdict: snap.playVerdict, at: CGPoint(x: content.minX, y: y),
                      height: badgeH, textSize: kSize)

        return content.minY - rail.pad   // card bottom
    }

    private func drawPlayBadge(_ ctx: CGContext, verdict: WeatherSnapshot.PlayVerdict,
                               at origin: CGPoint, height: CGFloat, textSize: CGFloat) {
        let good = verdict != .indoor
        let color = good ? accentYellow : theme.textPrimary
        let label = NSAttributedString(string: verdict.label,
                                       attributes: textAttrs(textSize, .bold, alpha: 0.95,
                                                             color: color, kern: textSize * 0.10))
        let sz = label.size()
        let padX = height * 0.55
        let pill = CGRect(x: origin.x, y: origin.y, width: sz.width + padX * 2, height: height)
        let path = CGPath(roundedRect: pill, cornerWidth: height / 2, cornerHeight: height / 2,
                          transform: nil)
        ctx.setFillColor(color.withAlphaComponent(good ? 0.16 : 0.08).cgColor)
        ctx.addPath(path); ctx.fillPath()
        ctx.setStrokeColor(color.withAlphaComponent(0.40).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(path); ctx.strokePath()
        label.draw(at: NSPoint(x: pill.minX + padX, y: pill.minY + (height - sz.height) / 2))
    }

    // MARK: - Tournaments card

    // Tournament dates are calendar days with no time-of-day; format in UTC to
    // match how TournamentProvider parses them, so the day never shifts under
    // a non-UTC system time zone.
    private static let tournamentDateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    private static let tournamentsPerPage = 3

    /// The card is drawn in two parts: the chrome (panel, header, fixed
    /// messages) and the current page's rows, which fade between pages.
    private enum TournamentPart { case chrome, rows }

    private func drawTournaments(ctx: CGContext, rect: NSRect, rail: Rail, top: CGFloat,
                                 part: TournamentPart) -> CGFloat {
        guard let provider = tournamentProvider else { return top }
        guard rail.width > overlayUnit(rect) * 0.12 else { return top }
        let kSize = overlayUnit(rect) * 0.016
        let kickerH = kSize * 1.6
        let rowSize = overlayUnit(rect) * 0.020
        let lineH = rowSize * 1.6
        let maxW = rail.width - rail.pad * 2

        if let unsupported = provider.unsupportedRegion {
            guard part == .chrome else { return top }
            let msg = "No tracked pickleball metro near your weather city — nearest is "
                + "\(unsupported.metroName), \(unsupported.metroState) "
                + "(~\(Int(unsupported.distanceMiles.rounded())) mi away)."
            let bodyAttrs = textAttrs(rowSize, .regular, alpha: 0.60)
            let bodyAS = NSAttributedString(string: msg, attributes: bodyAttrs)
            let bodyH = ceil(bodyAS.boundingRect(with: NSSize(width: maxW, height: 1000),
                                                 options: .usesLineFragmentOrigin).height)
            let contentH = kickerH + kSize * 0.5 + bodyH
            let content = drawCard(ctx, rail, top: top, height: contentH + rail.pad * 2)
            var y = content.maxY - kickerH
            let glyph = drawSymbol("trophy.fill", at: CGPoint(x: content.minX, y: y + kSize * 0.05),
                                   size: kSize * 1.15, alpha: 0.40)
            NSAttributedString(string: "TOURNAMENTS", attributes: kickerAttrs(kSize))
                .draw(at: NSPoint(x: glyph.maxX + kSize * 0.6, y: y))
            y -= kSize * 0.5 + bodyH
            bodyAS.draw(with: CGRect(x: content.minX, y: y, width: maxW, height: bodyH),
                        options: .usesLineFragmentOrigin)
            return content.minY - rail.pad
        }

        guard let snap = provider.snapshot else { return top }

        let windowLabel = snap.windowMonths == 1 ? "1 MONTH" : "3 MONTHS"
        let fetched = snap.entries
        let rowGap = rail.pad * 0.5
        let perPage = Self.tournamentsPerPage

        if fetched.isEmpty {
            guard part == .chrome else { return top }
            let contentH = kickerH + lineH
            let content = drawCard(ctx, rail, top: top, height: contentH + rail.pad * 2)
            var y = content.maxY - kickerH
            let glyph = drawSymbol("trophy.fill", at: CGPoint(x: content.minX, y: y + kSize * 0.05),
                                   size: kSize * 1.15, alpha: 0.40)
            NSAttributedString(string: "TOURNAMENTS · \(snap.metroName.uppercased()) · \(windowLabel)",
                               attributes: kickerAttrs(kSize))
                .draw(at: NSPoint(x: glyph.maxX + kSize * 0.6, y: y))
            y -= lineH
            NSAttributedString(string: "No tournaments scheduled nearby",
                               attributes: textAttrs(rowSize, .regular, alpha: 0.40))
                .draw(at: NSPoint(x: content.minX, y: y))
            return content.minY - rail.pad
        }

        // Auto-scroll: cycle a fixed-height page of `perPage` entries at a time so
        // the card never has to resize as it rotates through everything fetched.
        let numPages = Int(ceil(Double(fetched.count) / Double(perPage)))
        let pageIdx = tournamentPageIndex % numPages
        let pageStart = pageIdx * perPage
        let shown = Array(fetched[pageStart..<min(fetched.count, pageStart + perPage)])
        let moreCount = snap.totalCount - fetched.count   // beyond what we ever fetched
        let showTrailer = moreCount > 0 && pageIdx == numPages - 1

        let maxRowH = tournamentMaxRowHeight(rowSize: rowSize, width: maxW)
        var contentH = kickerH + maxRowH * CGFloat(perPage) + rowGap * CGFloat(perPage - 1)
        if moreCount > 0 { contentH += lineH * 0.7 }
        let content = drawCard(ctx, rail, top: top, height: contentH + rail.pad * 2, draw: part == .chrome)

        var y = content.maxY - kickerH
        if part == .chrome {
            let glyph = drawSymbol("trophy.fill", at: CGPoint(x: content.minX, y: y + kSize * 0.05),
                                   size: kSize * 1.15, alpha: 0.40)
            NSAttributedString(string: "TOURNAMENTS · \(snap.metroName.uppercased()) · \(windowLabel)",
                               attributes: kickerAttrs(kSize))
                .draw(at: NSPoint(x: glyph.maxX + kSize * 0.6, y: y))
            return content.minY - rail.pad   // card bottom
        }

        // Rows fade out/in at each page boundary; the header stays put so only
        // the rotating content dims. The fade is applied where the rows image
        // is composited (see overlayItems).
        for (i, entry) in shown.enumerated() {
            if i > 0 { y -= rowGap }
            y -= maxRowH
            drawTournamentRow(entry, top: y + maxRowH, in: content, rowSize: rowSize)
        }
        if showTrailer {
            y -= lineH * 0.7
            NSAttributedString(string: "+\(moreCount) more",
                               attributes: textAttrs(rowSize * 0.85, .regular, alpha: 0.40))
                .draw(at: NSPoint(x: content.minX, y: y))
        }
        return content.minY - rail.pad   // card bottom
    }

    // Ramps 0→1 over the first `tournamentFadeDuration` seconds of a page, holds,
    // then ramps back to 0 over the last `tournamentFadeDuration` before the swap.
    private func tournamentFadeAlpha() -> CGFloat {
        let t = tournamentCycleTimer
        if t < tournamentFadeDuration { return t / tournamentFadeDuration }
        let remaining = tournamentPageInterval - t
        if remaining < tournamentFadeDuration { return max(0, remaining / tournamentFadeDuration) }
        return 1
    }

    private func tournamentNameHeight(_ entry: TournamentSnapshot.Entry, rowSize: CGFloat, width: CGFloat) -> CGFloat {
        let name = entry.isCanceled ? "\(entry.name) (canceled)" : entry.name
        let nameAttrs = textAttrs(rowSize, .regular, alpha: 0.85)
        let lineH = ceil(NSAttributedString(string: "Ag", attributes: nameAttrs)
            .boundingRect(with: NSSize(width: width, height: 1000), options: .usesLineFragmentOrigin).height)
        let naturalH = ceil(NSAttributedString(string: name, attributes: nameAttrs)
            .boundingRect(with: NSSize(width: width, height: 1000), options: .usesLineFragmentOrigin).height)
        return min(naturalH, lineH * 2)   // cap at 2 lines; the rest truncates
    }

    // Worst-case row height (a full 2-line name) so a page's card height never
    // changes as auto-scroll rotates through entries of differing name length.
    private func tournamentMaxRowHeight(rowSize: CGFloat, width: CGFloat) -> CGFloat {
        let nameAttrs = textAttrs(rowSize, .regular, alpha: 0.85)
        let lineH = ceil(NSAttributedString(string: "Ag", attributes: nameAttrs)
            .boundingRect(with: NSSize(width: width, height: 1000), options: .usesLineFragmentOrigin).height)
        return rowSize * 0.78 * 1.3 + lineH * 2
    }

    private func drawTournamentRow(_ entry: TournamentSnapshot.Entry, top y: CGFloat, in content: CGRect,
                                   rowSize: CGFloat) {
        var dateStr = Self.tournamentDateFmt.string(from: entry.startDate)
        if let end = entry.endDate, end > entry.startDate {
            dateStr += "–\(Self.tournamentDateFmt.string(from: end))"
        }
        let dateSize = rowSize * 0.78
        NSAttributedString(string: dateStr,
                           attributes: textAttrs(dateSize, .medium, alpha: entry.isCanceled ? 0.30 : 0.55,
                                                 monoDigits: true))
            .draw(at: NSPoint(x: content.minX, y: y - dateSize * 1.05))

        let name = entry.isCanceled ? "\(entry.name) (canceled)" : entry.name
        let nameH = tournamentNameHeight(entry, rowSize: rowSize, width: content.width)
        let nameY = y - dateSize * 1.3 - nameH
        NSAttributedString(string: name,
                           attributes: textAttrs(rowSize, .regular, alpha: entry.isCanceled ? 0.35 : 0.85))
            .draw(with: CGRect(x: content.minX, y: nameY, width: content.width, height: nameH),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // MARK: - Drill of the day card (pinned to the bottom margin)

    // The drill only changes with the day; look it up at most once a minute.
    private var drillCache: (minute: Int, enabled: Bool, level: String, drill: Drill?)?

    private func currentDrill() -> Drill? {
        let minute = Int(floor((previewDate ?? Date()).timeIntervalSinceReferenceDate / 60))
        if let c = drillCache, c.minute == minute, c.enabled == drillEnabled, c.level == drillLevel {
            return c.drill
        }
        let drill = drillEnabled ? PickleballDrills.drillOfTheDay(
            level: drillLevel, date: previewDate ?? Date(),
            calendar: previewDate == nil ? .current : Self.previewCalendar) : nil
        drillCache = (minute, drillEnabled, drillLevel, drill)
        return drill
    }

    private func drawDrill(ctx: CGContext, rect: NSRect, rail: Rail, bottom: CGFloat, drill: Drill) {

        let kSize = overlayUnit(rect) * 0.016
        let kickerH = kSize * 1.6
        let titleSize = overlayUnit(rect) * 0.022
        let metaSize = overlayUnit(rect) * 0.016
        let bodySize = overlayUnit(rect) * 0.019
        let maxW = rail.width - rail.pad * 2

        let titleAS = NSAttributedString(string: drill.name,
                                         attributes: textAttrs(titleSize, .semibold, alpha: 0.95))
        let titleH = ceil(titleAS.boundingRect(with: NSSize(width: maxW, height: 1000),
                                               options: .usesLineFragmentOrigin).height)
        let metaAS = NSAttributedString(string: "DUPR \(drill.level) · \(drill.category.uppercased()) · \(drill.minutes) MIN",
                                        attributes: textAttrs(metaSize, .semibold, alpha: 0.40,
                                                              kern: metaSize * 0.06))
        let metaH = ceil(metaAS.size().height)

        // Body capped at 5 lines so a wordy drill can't crowd the weather card;
        // wrapping stays on and .truncatesLastVisibleLine ellipsizes the cutoff.
        let bodyAttrs = textAttrs(bodySize, .regular, alpha: 0.85)
        let bodyAS = NSAttributedString(string: drill.description, attributes: bodyAttrs)
        let lineH = ceil(NSAttributedString(string: "Ag", attributes: bodyAttrs)
            .boundingRect(with: NSSize(width: maxW, height: 1000),
                          options: .usesLineFragmentOrigin).height)
        let naturalH = ceil(bodyAS.boundingRect(with: NSSize(width: maxW, height: 1000),
                                                options: .usesLineFragmentOrigin).height)
        let bodyH = min(naturalH, lineH * 5)

        let contentH = kickerH + kSize * 0.5 + titleH + metaH + kSize * 0.5 + bodyH
        let content = drawCard(ctx, rail, top: bottom + contentH + rail.pad * 2,
                               height: contentH + rail.pad * 2)

        var y = content.maxY - kickerH
        let symbol = NSImage(systemSymbolName: "figure.pickleball", accessibilityDescription: nil) != nil
            ? "figure.pickleball" : "figure.tennis"
        let glyph = drawSymbol(symbol, at: CGPoint(x: content.minX, y: y + kSize * 0.05),
                               size: kSize * 1.15, alpha: 0.85, color: accentYellow)
        NSAttributedString(string: "DRILL OF THE DAY", attributes: kickerAttrs(kSize))
            .draw(at: NSPoint(x: glyph.maxX + kSize * 0.6, y: y))

        y -= kSize * 0.5 + titleH
        titleAS.draw(with: CGRect(x: content.minX, y: y, width: maxW, height: titleH),
                     options: .usesLineFragmentOrigin)
        y -= metaH
        metaAS.draw(at: NSPoint(x: content.minX, y: y))
        y -= kSize * 0.5 + bodyH
        bodyAS.draw(with: CGRect(x: content.minX, y: y, width: maxW, height: bodyH),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // MARK: - Scoreboard (stable team identities, independent of camera yaw)

    /// Monoton's space is very narrow, so spaces get extra tracking to keep
    /// "TEAM A" from reading as "TEAMA" and the names off the score digits.
    private func teamLabel(_ text: String, _ size: CGFloat, _ color: NSColor) -> NSAttributedString {
        let label = NSMutableAttributedString(string: text, attributes: teamLabelAttrs(size, color))
        guard BrandFont.font(size) != nil else { return label }
        for (i, ch) in text.utf16.enumerated() where ch == 0x20 {
            label.addAttribute(.kern, value: size * 0.30, range: NSRange(location: i, length: 1))
        }
        return label
    }

    /// Team names in Monoton, solid in the team's color (it identifies the
    /// side) with a matching neon glow when the theme glows.
    private func teamLabelAttrs(_ size: CGFloat, _ color: NSColor) -> [NSAttributedString.Key: Any] {
        guard let font = BrandFont.font(size * 0.55) else {
            return textAttrs(size * 0.50, .semibold, alpha: 0.90, color: color)
        }
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: size * 0.55 * 0.04,
            .foregroundColor: color.withAlphaComponent(0.95),
        ]
        if theme.clockGlow != nil {
            let glow = NSShadow()
            glow.shadowOffset = .zero
            glow.shadowBlurRadius = size * 0.18
            glow.shadowColor = color.withAlphaComponent(0.55)
            attrs[.shadow] = glow
        }
        return attrs
    }

    /// Returns the bounds of what it drew.
    @discardableResult
    private func drawScoreboard(ctx: CGContext, rect: NSRect) -> CGRect {
        let size = overlayUnit(rect) * 0.038
        let y = rect.height * 0.18

        let scoreAttrs = textAttrs(size, .semibold, alpha: 0.90, monoDigits: true)

        let score = NSMutableAttributedString()
        let names = appearancePreset.holiday?.teamNames ?? (a: "TEAM A", b: "TEAM B")
        score.append(teamLabel("\(names.a)  ", size, theme.teamA))
        // Love Match calls a zero what tennis does
        let call: (Int) -> String = { self.appearancePreset == .valentines && $0 == 0 ? "LOVE" : "\($0)" }
        score.append(NSAttributedString(string: "\(call(engine.nearScore))  –  \(call(engine.farScore))",
                                        attributes: scoreAttrs))
        score.append(teamLabel("  \(names.b)", size, theme.teamB))
        let sz = score.size()
        let x0 = sceneRect.midX - sz.width / 2

        // Glass pill behind the score line, matching the rail cards
        let padX = size * 1.5, padY = size * 0.42
        let pill = CGRect(x: x0 - padX, y: y - padY, width: sz.width + padX * 2, height: sz.height + padY * 2)
        drawGlassPanel(ctx, rect: pill, corner: pill.height / 2, shadowBlur: 0)
        var drawn = pill

        score.draw(at: NSPoint(x: x0, y: y))
        drawn = drawn.union(CGRect(origin: NSPoint(x: x0, y: y), size: sz))

        // Serve dot (ball-yellow) beside the serving side; doubles adds the
        // server number (the third number of the real 0-0-2 call)
        let r = size * 0.16
        let nearServing = engine.nearServing
        let dotX = nearServing ? x0 - r * 3 : x0 + sz.width + r
        ctx.setFillColor(accentYellow.withAlphaComponent(0.85).cgColor)
        let dot = CGRect(x: dotX, y: y + sz.height * 0.38 - r, width: r * 2, height: r * 2)
        ctx.fillEllipse(in: dot)
        drawn = drawn.union(dot)
        if engine.format == .doubles {
            let sn = NSAttributedString(string: "\(engine.serverNumber)",
                                        attributes: textAttrs(size * 0.52, .bold, alpha: 0.70,
                                                              color: accentYellow, monoDigits: true))
            let snSz = sn.size()
            let snX = nearServing ? dotX - snSz.width - r : dotX + r * 2 + r
            let snOrigin = NSPoint(x: snX, y: y + sz.height * 0.38 - snSz.height / 2)
            sn.draw(at: snOrigin)
            drawn = drawn.union(CGRect(origin: snOrigin, size: snSz))
        }

        // Games tally above the pill once a game has been won
        if engine.nearGames + engine.farGames > 0 {
            let games = NSAttributedString(string: "GAMES \(engine.nearGames) – \(engine.farGames)",
                                           attributes: textAttrs(size * 0.45, .semibold, alpha: 0.40,
                                                                 kern: size * 0.04))
            let gsz = games.size()
            let gOrigin = NSPoint(x: sceneRect.midX - gsz.width / 2, y: pill.minY - gsz.height * 1.3)
            games.draw(at: gOrigin)
            drawn = drawn.union(CGRect(origin: gOrigin, size: gsz))
        }
        return drawn
    }

    /// The GAME banner above the scoreboard pill, at full opacity: its pulse is
    /// applied where the image is composited.
    private func drawGameBanner(ctx: CGContext, rect: NSRect) {
        let size = overlayUnit(rect) * 0.038
        let y = rect.height * 0.18
        let probe = NSAttributedString(string: "0", attributes: textAttrs(size, .semibold, alpha: 0.90,
                                                                         monoDigits: true))
        let scoreH = max(probe.size().height, teamLabel("TEAM A", size, theme.teamA).size().height)
        let pillTop = y + scoreH + size * 0.42
        let banner = NSAttributedString(string: "GAME",
                                        attributes: textAttrs(size * 1.8, .bold, alpha: 1, color: accentYellow))
        let bsz = banner.size()
        banner.draw(at: NSPoint(x: sceneRect.midX - bsz.width / 2, y: pillTop + scoreH * 0.25))
    }

    // MARK: - Helpers

    private static func line(_ ctx: CGContext, from a: CGPoint, to b: CGPoint) {
        ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
    }

    private static func fillQuad(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, color: CGColor) {
        let p = CGMutablePath()
        p.move(to: a); p.addLine(to: b); p.addLine(to: c); p.addLine(to: d); p.closeSubpath()
        ctx.setFillColor(color)
        ctx.addPath(p)
        ctx.fillPath()
    }

    private static func strokeQuad(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) {
        let p = CGMutablePath()
        p.move(to: a); p.addLine(to: b); p.addLine(to: c); p.addLine(to: d); p.closeSubpath()
        ctx.addPath(p)
        ctx.strokePath()
    }

    // MARK: - Layers
    //
    // In the saver (any view in a window) the frame is split across Core
    // Animation layers so the GPU does the compositing. Back to front:
    //   base     — cached static background, Halloween moon included
    //   sprites  — Valentine's bokeh (opacity twinkles)
    //   sky      — drawn per frame, hidden when there's nothing to animate
    //   sprites  — Halloween's fog (slides with the fog line)
    //   court    — cached court surface and drop shadow
    //   floor    — live floor art, drawn per frame over the court's box only
    //   lines    — cached court lines
    //   scene    — drawn per frame at the adaptive render scale
    //   overlays — one layer per cached card/score/clock image, updated only
    //              when its image changes; fades are layer opacity
    // Image layers change contents only when their image does. While the
    // camera moves the court, floor and lines layers hide and the scene pass
    // draws them. Text, cards, court and sprites render at the backing scale.

    private(set) var layerMode = false
    private var renderRoot: CALayer?
    private let baseLayer = CALayer()
    private let skyLayer = CALayer()
    private let sceneLayer = CALayer()
    private let floorLayer = CALayer()
    /// Image layers by id: overlays, sky sprites, court and lines.
    private var imageLayers: [String: CALayer] = [:]
    private var layerImages: [String: CGImage] = [:]
    private let skyPainter = LayerPainter()
    private let scenePainter = LayerPainter()
    private let floorPainter = LayerPainter()
    /// Stacking of the court's image layers around the floor layer.
    private static let courtZ: CGFloat = -6, floorZ: CGFloat = -5, linesZ: CGFloat = -4
    private var governor = FrameGovernor()
    private var renderSettings = RenderSettings.load()
    private var pendingDrawNs: UInt64 = 0
    private var frameStatsText = ""
    private var frameStatsUpdatedAt: TimeInterval = 0

    private var backingScale: CGFloat { window?.backingScaleFactor ?? 2 }
    /// Pixels per point of the sky and scene layers.
    private var sceneScale: CGFloat { backingScale * governor.fraction }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && !layerMode { setUpLayers() }
        if layerMode { layoutLayers() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if layerMode { layoutLayers() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if layerMode { layoutLayers() }
    }

    private func setUpLayers() {
        wantsLayer = true
        guard let host = layer else { return }
        let root = CALayer()
        root.disableImplicitAnimations()
        host.addSublayer(root)
        // Draw y-up whatever orientation AppKit chose for the backing layer.
        let probe = CALayer()
        root.addSublayer(probe)
        if probe.contentsAreFlipped() { root.isGeometryFlipped.toggle() }
        probe.removeFromSuperlayer()

        baseLayer.disableImplicitAnimations()
        baseLayer.contentsGravity = .resize
        baseLayer.isOpaque = true   // every theme's background covers it: no blending under it
        baseLayer.zPosition = -10
        skyLayer.zPosition = -8
        floorLayer.zPosition = Self.floorZ
        sceneLayer.zPosition = -1
        skyPainter.paint = { [weak self] ctx in self?.paintLayer(ctx, pass: .sky) }
        scenePainter.paint = { [weak self] ctx in self?.paintLayer(ctx, pass: .scene) }
        floorPainter.paint = { [weak self] ctx in self?.paintLayer(ctx, pass: .floor) }
        skyLayer.delegate = skyPainter
        sceneLayer.delegate = scenePainter
        floorLayer.delegate = floorPainter
        floorLayer.disableImplicitAnimations()
        floorLayer.isHidden = true
        for l in [skyLayer, sceneLayer, floorLayer] {
            l.isOpaque = false
            l.magnificationFilter = .linear
        }
        for l in [baseLayer, skyLayer, floorLayer, sceneLayer] { root.addSublayer(l) }
        renderRoot = root
        layerMode = true
        governor.pinnedFull = renderSettings.fullResolution
        layoutLayers()
    }

    private func layoutLayers() {
        guard let root = renderRoot else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = layer?.bounds ?? bounds
        for l in [baseLayer, skyLayer, sceneLayer] { l.frame = root.bounds }
        baseLayer.contentsScale = backingScale
        CATransaction.commit()
        applyRenderScale()
        updateLayers()
    }

    /// Sets the sky and scene layers to the governor's current resolution.
    private func applyRenderScale() {
        let scale = sceneScale
        for l in [skyLayer, sceneLayer, floorLayer] where l.contentsScale != scale {
            l.contentsScale = scale
            l.setNeedsDisplay()
        }
    }

    private enum LayerPass { case sky, floor, scene }

    private func paintLayer(_ ctx: CGContext, pass: LayerPass) {
        let start = DispatchTime.now().uptimeNanoseconds
        switch pass {
        case .sky: drawSkyPass(ctx)
        case .scene: drawScenePass(ctx)
        case .floor:
            // The floor layer's bounds are the court's box in view coordinates.
            drawFloorLayer(ctx)
        }
        pendingDrawNs &+= DispatchTime.now().uptimeNanoseconds &- start
    }

    /// Per-step layer update: new base or overlay images when their content
    /// changed, and a redraw of the moving layers.
    private func updateLayers() {
        guard layerMode, let root = renderRoot else { return }
        if pendingDrawNs > 0 {
            governor.record(drawMs: Double(pendingDrawNs) / 1_000_000)
            pendingDrawNs = 0
        }
        updateFrameStats()
        hasShownFrame = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = backingScale
        if let base = baseBackground(scale: scale), layerImages["base"] !== base.image {
            baseLayer.contents = base.image
            layerImages["base"] = base.image
        }
        if skyIsEmpty {
            if !skyLayer.isHidden { skyLayer.isHidden = true }
        } else {
            if skyLayer.isHidden { skyLayer.isHidden = false }
            skyLayer.setNeedsDisplay()
        }
        sceneLayer.setNeedsDisplay()

        var shown = Set<String>()
        func show(_ id: String, _ image: CachedImage, frame: CGRect? = nil, opacity: CGFloat = 1, z: CGFloat,
                  transform: CATransform3D? = nil) {
            shown.insert(id)
            let l: CALayer
            if let existing = imageLayers[id] {
                l = existing
            } else {
                l = CALayer()
                l.disableImplicitAnimations()
                l.contentsGravity = .resize
                l.zPosition = z
                if transform != nil {
                    // Its edges are the court's: smooth them as Core Image did.
                    l.allowsEdgeAntialiasing = true
                    l.anchorPoint = .zero
                    l.position = .zero
                }
                root.addSublayer(l)
                imageLayers[id] = l
            }
            if layerImages[id] !== image.image {
                l.contents = image.image
                l.contentsScale = image.scale
                layerImages[id] = image.image
            }
            if let transform {
                // The image's own size at the origin, mapped onto the court.
                let size = CGRect(origin: .zero, size: image.rect.size)
                if l.bounds != size { l.bounds = size }
                if !CATransform3DEqualToTransform(l.transform, transform) { l.transform = transform }
            } else {
                let rect = frame ?? image.rect
                if l.frame != rect { l.frame = rect }
            }
            let alpha = Float(opacity)
            if l.opacity != alpha { l.opacity = alpha }
            if l.isHidden { l.isHidden = false }
        }

        // The court, its lines and the sky sprites, at the backing scale
        for sprite in prepareComposite(scale: scale) {
            show(sprite.id, sprite.image, frame: sprite.frame, opacity: sprite.opacity,
                 z: sprite.band.zPosition + sprite.zBias, transform: sprite.transform)
        }
        if let court = courtLayerImages {
            show("court", court.court, z: Self.courtZ)
            show("lines", court.lines, z: Self.linesZ)
        }
        if showsFloorLayer {
            let area = floorRegion
            if floorLayer.bounds != area {
                floorLayer.bounds = area   // drawn in view coordinates
                floorLayer.position = CGPoint(x: area.midX, y: area.midY)
            }
            if floorLayer.isHidden { floorLayer.isHidden = false }
            floorLayer.setNeedsDisplay()
        } else if !floorLayer.isHidden {
            floorLayer.isHidden = true
        }

        for item in overlayItems(scale: scale) {
            show(item.id, item.image, opacity: item.alpha, z: Self.overlayOrder[item.id] ?? 10)
        }
        for (id, l) in imageLayers where !shown.contains(id) && !l.isHidden {
            l.isHidden = true
        }
        CATransaction.commit()
    }

    private func updateFrameStats() {
        guard renderSettings.showFrameStats else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - frameStatsUpdatedAt >= 0.5 else { return }
        frameStatsUpdatedAt = now
        frameStatsText = String(format: "%.0f fps · draw %.1f ms · scene %.0f%%",
                                1000 / max(1, governor.intervalMs), governor.renderMs,
                                governor.fraction * 100)
    }

    // MARK: - ScreenSaverView

    private lazy var configureController = ConfigureSheetController(onAppearanceChanged: { [weak self] preset in
        guard let self else { return }
        self.applyThemeSettings(ThemeSettings.load(),
                                now: Date().timeIntervalSinceReferenceDate)
        if !ThemeSettings.load().rotationEnabled {
            self.applyAppearance(preset)
        }
        self.courtMotion = MotionSettings.load().courtMotion
        let matchSettings = MatchSettings.load()
        let format = GameFormat(rawValue: matchSettings.format) ?? .doubles
        if format != self.engine.format { self.setFormat(format) }
        matchSettings.matchProfile.apply(to: self.engine)
        let newPictureSettings = PictureSettings.load()
        if newPictureSettings != self.pictureSettings {
            self.reveal.clearPhotoSource()
            self.activePictureSettings = nil
        }
        self.pictureSettings = newPictureSettings
        self.rebuildPictureProvider()
        self.renderSettings = RenderSettings.load()
        self.governor.pinnedFull = self.renderSettings.fullResolution
        if self.layerMode { self.applyRenderScale() }
    })

    override var hasConfigureSheet: Bool { true }
    override var configureSheet: NSWindow? {
        configureController.refresh()
        return configureController.window
    }
}
