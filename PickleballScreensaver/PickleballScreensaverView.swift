import ScreenSaver
import AppKit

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
        guard appearancePreset != preset else { return }
        appearancePreset = preset
        theme = preset.theme
        art.reset()
        reveal.reset()
        holiday.reset()
        // Photos are downloaded only by the full-screen saver, never previews.
        rebuildPictureProvider()
        ghosts.removeAll()
        bgScaledCache = nil       // wallpaper participation differs per theme
        tintedPaddleCache.removeAll()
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
            pictureProvider = PhotosBridge.isHelperInstalled()
                ? HelperPictureProvider()
                : PictureProvider()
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

    private func toFeet(_ wx: CGFloat, _ wz: CGFloat, _ wy: CGFloat) -> F3 {
        let l = (wz - 0.5) * ftPerZ, w = wx * ftPerX
        guard courtYaw != 0 else { return F3(l: l, w: w, y: wy * ftPerY) }
        // Turntable yaw about the court center spins the whole scene coherently
        let c = cos(courtYaw), s = sin(courtYaw)
        return F3(l: l * c - w * s, w: l * s + w * c, y: wy * ftPerY)
    }

    // Normalized image-plane coords (x, y) and camera depth for a world point
    private func unitProj(_ wx: CGFloat, _ wz: CGFloat, _ wy: CGFloat) -> (x: CGFloat, y: CGFloat, depth: CGFloat) {
        let p = toFeet(wx, wz, wy) - camPos
        let d = p.dot(camF)
        return (p.dot(camR) / d, p.dot(camU) / d, d)
    }

    // Focal length and principal point fitted so the court apron fills the frame,
    // leaving the bottom of the screen clear for the clock/calendar overlays.
    var sceneRect: CGRect {
        let rail = railMetrics(bounds)
        let unit = overlayUnit(bounds)
        let left = rail.x + rail.width + unit * 0.025
        return CGRect(x: left, y: bounds.height * 0.25,
                      width: max(1, bounds.width - unit * 0.05 - left),
                      height: max(1, bounds.height * 0.75 - unit * 0.05))
    }

    private var rotates: Bool {
        courtMotion != .still && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var fitCache: (size: CGSize, rotates: Bool, reduced: Bool, focal: CGFloat, xOff: CGFloat, yOff: CGFloat)?
    private var fit: (focal: CGFloat, xOff: CGFloat, yOff: CGFloat) {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let c = fitCache, c.size == bounds.size, c.rotates == rotates, c.reduced == reduced {
            return (c.focal, c.xOff, c.yOff)
        }
        var minX = CGFloat.infinity, maxX = -CGFloat.infinity
        var minY = CGFloat.infinity, maxY = -CGFloat.infinity
        var lobTop = -CGFloat.infinity
        // Fit the full turntable envelope once, not the current yaw, to avoid zoom pumping.
        let yaw = courtYaw
        defer { courtYaw = yaw }
        for degree in 0..<(rotates || previewYaw != nil ? 360 : 1) {
            courtYaw = CGFloat(degree) * .pi / 180
            for (wx, wz, wy) in [(-1.25, -0.08, 0.0), (1.25, -0.08, 0.0),
                                 (1.25, 1.08, 0.0), (-1.25, 1.08, 0.0),
                                 (-1.15, -0.055, 0.4), (1.15, -0.055, 0.4),
                                 (-1.15, 1.055, 0.4), (1.15, 1.055, 0.4)] {
                let u = unitProj(CGFloat(wx), CGFloat(wz), CGFloat(wy))
                minX = min(minX, u.x); maxX = max(maxX, u.x)
                minY = min(minY, u.y); maxY = max(maxY, u.y)
            }
            if reduced {
                for (wx, wz) in [(-0.8, 0.35), (0.8, 0.35), (-0.8, 0.65), (0.8, 0.65)] {
                    lobTop = max(lobTop, unitProj(CGFloat(wx), CGFloat(wz), 2.1).y)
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

    // Pixels per foot for sprite sizing at a given court position (at floor level)
    private func ppf(atWx wx: CGFloat, atWz wz: CGFloat) -> CGFloat {
        fit.focal * cameraScale / unitProj(wx, wz, 0).depth
    }

    private func proj(_ wx: CGFloat, _ wz: CGFloat, _ wy: CGFloat) -> CGPoint {
        let u = unitProj(wx, wz, wy)
        let f = fit
        let center = sceneRect
        return CGPoint(x: center.midX + (f.xOff + f.focal * u.x - center.midX) * cameraScale,
                       y: center.midY + (f.yOff + f.focal * u.y - center.midY) * cameraScale)
    }

    private func proj(_ v: Vec3) -> CGPoint { proj(v.x, v.z, v.y) }

    func projectedPoint(_ v: Vec3) -> CGPoint { proj(v) }

    func isBehindNet(_ v: Vec3) -> Bool {
        let cameraL = camPos.l * cos(courtYaw) + camPos.w * sin(courtYaw)
        return (v.z - 0.5) * cameraL < 0
    }

    // MARK: - Animation loop

    override func animateOneFrame() {
        let now = Date().timeIntervalSinceReferenceDate
        let tick = ProcessInfo.processInfo.systemUptime
        let dt: CGFloat = lastFrameTime == 0 ? 1/60.0 : min(CGFloat(tick - lastFrameTime), 0.05)
        lastFrameTime = tick
        step(now: now, dt: dt)
    }

    // One frame of simulation, split from animateOneFrame so the offscreen
    // preview harness (scripts/preview) can drive a synthetic clock
    func step(now: TimeInterval, dt: CGFloat) {
        if let next = appearanceRotation?.advanceIfNeeded(at: now) {
            applyAppearance(next)
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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
        setNeedsDisplay(bounds)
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
                           animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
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
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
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

    override func draw(_ rect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        drawBackground(ctx: ctx, rect: rect)
        drawGhosts(ctx: ctx)
        drawCourt(ctx: ctx)
        if let h = appearancePreset.holiday {
            // Bounce decals lie on the floor, under the net and sprites
            holiday.drawBursts(ctx, holiday: h, theme: theme, project: proj,
                               pixelsPerFoot: { self.ppf(atWx: $0.x, atWz: $0.z) }, floor: true)
        }
        drawBallShadow(ctx: ctx)
        drawTrail(ctx: ctx, behindNet: true)
        drawContactHalos(ctx: ctx, behindNet: true)

        let ball = engine.ball
        var sprites: [(position: Vec3, depth: CGFloat, order: Int, draw: () -> Void)] = [
            (ball, unitProj(ball.x, ball.z, ball.y).depth, -1,
             { self.drawBall(ctx: ctx) }),
        ]
        for p in engine.players {
            let face = Vec3(x: engine.paddleWx(p), y: p.faceY, z: p.z + p.faceDZ)
            sprites.append((face, unitProj(face.x, face.z, face.y).depth, sprites.count,
                            { self.drawPaddle(ctx: ctx, state: p, wz: p.z, side: p.facing) }))
        }
        let byDepth: ((position: Vec3, depth: CGFloat, order: Int, draw: () -> Void),
                      (position: Vec3, depth: CGFloat, order: Int, draw: () -> Void)) -> Bool = {
            $0.depth != $1.depth ? $0.depth > $1.depth : $0.order < $1.order
        }
        for s in sprites.filter({ isBehindNet($0.position) }).sorted(by: byDepth) { s.draw() }
        drawNet(ctx: ctx)
        drawTrail(ctx: ctx, behindNet: false)
        drawContactHalos(ctx: ctx, behindNet: false)
        for s in sprites.filter({ !isBehindNet($0.position) }).sorted(by: byDepth) { s.draw() }

        // Widget-style left rail: weather / tournaments cards flowing down from
        // the top margin, with drill-of-the-day pinned to the bottom margin.
        let rail = railMetrics(rect)
        var railY = rect.height * 0.95
        let afterWeather = drawWeather(ctx: ctx, rect: rect, rail: rail, top: railY)
        // Weather can no-op (disabled, or no snapshot yet) — only spend a gap if it actually drew a card
        if afterWeather != railY { railY = afterWeather - rail.gap }
        _ = drawTournaments(ctx: ctx, rect: rect, rail: rail, top: railY)
        drawDrill(ctx: ctx, rect: rect, rail: rail, bottom: rect.height * 0.05)
        drawScoreboard(ctx: ctx, rect: rect)
        drawCourtClock(ctx: ctx, rect: rect)
        if appearancePreset == .saturdayBroadcast {
            ArtTextures.drawScanlines(ctx, in: rect)
        }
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

    // The wallpaper is aspect-fill rescaled once per view size, then blitted
    // every frame (rescaling the full-resolution source at 60 fps would be slow)
    private var bgScaledCache: (size: CGSize, image: CGImage)?

    private func drawBackground(ctx: CGContext, rect: NSRect) {
        ctx.setFillColor(theme.backgroundBase)
        ctx.fill(rect)
        if appearancePreset == .inkPaper {
            ArtTextures.drawPaper(ctx, in: bounds)
        } else if theme.usesBackgroundImage, let img = scaledBackground() {
            ctx.saveGState()
            ctx.setAlpha(0.48)
            ctx.draw(img, in: bounds)
            ctx.restoreGState()
        } else {
            // Radial wash: the fallback when the wallpaper asset is missing, and
            // the intended look for themes that skip the wallpaper entirely
            let colors = [theme.backgroundGlowInner, theme.backgroundGlowOuter] as CFArray
            let locs: [CGFloat] = [0, 1]
            if let sp = CGColorSpace(name: CGColorSpace.sRGB),
               let gr = CGGradient(colorsSpace: sp, colors: colors, locations: locs) {
                ctx.drawRadialGradient(gr,
                    startCenter: CGPoint(x: rect.midX, y: rect.height * 0.60), startRadius: 0,
                    endCenter:   CGPoint(x: rect.midX, y: rect.height * 0.60),
                    endRadius: max(rect.width, rect.height) * 0.7, options: [])
            }
            if let h = appearancePreset.holiday {
                holiday.drawSky(ctx, holiday: h, bounds: rect)
            }
        }
        currentAtmosphere().draw(
            in: ctx,
            rect: rect,
            time: atmosphereTime,
            animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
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

    private func scaledBackground() -> CGImage? {
        if let c = bgScaledCache, c.size == bounds.size { return c.image }
        guard let src = Self.backgroundImage, bounds.width > 0, bounds.height > 0 else { return nil }
        let pxScale = window?.backingScaleFactor ?? 2
        let pxW = Int(bounds.width * pxScale), pxH = Int(bounds.height * pxScale)
        guard let bctx = CGContext(data: nil, width: pxW, height: pxH,
                                   bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // Aspect-fill: cover the view, cropping the overflowing dimension
        let iw = CGFloat(src.width), ih = CGFloat(src.height)
        let scale = max(CGFloat(pxW) / iw, CGFloat(pxH) / ih)
        let w = iw * scale, h = ih * scale
        bctx.interpolationQuality = .high
        bctx.draw(src, in: CGRect(x: (CGFloat(pxW) - w) / 2, y: (CGFloat(pxH) - h) / 2,
                                  width: w, height: h))
        guard let img = bctx.makeImage() else { return nil }
        bgScaledCache = (bounds.size, img)
        return img
    }

    // MARK: - Ghost drawing (over the wallpaper, under everything else)

    private var ghostFill: CGColor { theme.ghostFill }

    private func drawGhosts(ctx: CGContext) {
        guard appearancePreset == .classic || appearancePreset == .blacklight || appearancePreset == .livingCourt else { return }
        for g in ghosts where g.alpha > 0 {
            ctx.saveGState()
            ctx.setAlpha(g.alpha * 0.5)
            // The transparency layer isolates the .clear hole punches so they
            // erase within the ghost only, not through the wallpaper below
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

    private func drawCourt(ctx: CGContext) {
        // Court surface floats on the wallpaper; a soft drop shadow lifts it
        ctx.saveGState()
        let shadowAlpha: CGFloat = appearancePreset == .inkPaper ? 0.18
            : appearancePreset == .sunFadedRecLeague ? 0.30 : 0.85
        ctx.setShadow(offset: CGSize(width: bounds.height * 0.008, height: -bounds.height * 0.022),
                      blur: bounds.height * 0.05,
                      color: CGColor(red: 0, green: 0, blue: 0, alpha: shadowAlpha))
        fillQuad(ctx,
                 proj(-1, 0, 0), proj(1, 0, 0),
                 proj(1, 1, 0),  proj(-1, 1, 0),
                 color: theme.courtSurface)
        ctx.restoreGState()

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
        let courtPath = CGMutablePath()
        courtPath.move(to: proj(-1, 0, 0)); courtPath.addLine(to: proj(1, 0, 0))
        courtPath.addLine(to: proj(1, 1, 0)); courtPath.addLine(to: proj(-1, 1, 0))
        courtPath.closeSubpath()
        ctx.addPath(courtPath); ctx.clip()

        // Horizontal rows (follow court depth perspective)
        ctx.setStrokeColor(theme.grainRow)
        ctx.setLineWidth(0.7)
        var tz: CGFloat = -0.02
        while tz <= 1.1 {
            line(ctx, from: proj(-1.3, tz, 0), to: proj(1.3, tz, 0))
            tz += 0.028
        }

        // Vertical columns (fixed-width in world-x, narrow toward the far end)
        ctx.setStrokeColor(theme.grainCol)
        ctx.setLineWidth(0.5)
        var tx: CGFloat = -1.15
        while tx <= 1.15 {
            line(ctx, from: proj(tx, -0.05, 0), to: proj(tx, 1.05, 0))
            tx += 0.07
        }

        if appearancePreset == .inkPaper {
            ArtTextures.drawCourt(ctx, theme: theme, project: proj)
        } else if appearancePreset == .pictureReveal {
            reveal.draw(ctx, corners: [proj(-1, 0, 0), proj(1, 0, 0), proj(1, 1, 0), proj(-1, 1, 0)],
                        scale: window?.backingScaleFactor ?? 2)
        } else {
            art.drawFloor(ctx, preset: appearancePreset, theme: theme, project: proj,
                          courtCorners: [proj(-1, 0, 0), proj(1, 0, 0), proj(1, 1, 0), proj(-1, 1, 0)])
            if let h = appearancePreset.holiday {
                holiday.drawCourtDecor(ctx, holiday: h, project: proj)
            }
        }
        ctx.restoreGState()

        // Court lines — under black light they glow, one blur pass for the
        // whole group so the cost stays flat
        if theme.glowStrength > 0 {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: bounds.height * 0.012 * theme.glowStrength,
                          color: theme.courtLine)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        ctx.setStrokeColor(theme.courtLine)
        ctx.setLineWidth(2.5)
        strokeQuad(ctx, proj(-1, 0, 0), proj(1, 0, 0), proj(1, 1, 0), proj(-1, 1, 0))   // outer boundary

        // Kitchen lines (across width)
        line(ctx, from: proj(-1, kitchenNearZ, 0), to: proj(1, kitchenNearZ, 0))
        line(ctx, from: proj(-1, kitchenFarZ, 0),  to: proj(1, kitchenFarZ, 0))

        // Center service lines (service zones only)
        ctx.setLineWidth(2.0)
        line(ctx, from: proj(0, 0, 0),            to: proj(0, kitchenNearZ, 0))
        line(ctx, from: proj(0, kitchenFarZ, 0),  to: proj(0, 1, 0))
        if theme.glowStrength > 0 {
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
        if appearancePreset == .christmas {
            let c = [proj(-1, 0, 0), proj(1, 0, 0), proj(1, 1, 0), proj(-1, 1, 0)]
            holiday.drawCandyCaneLines(ctx, segments: [
                (c[0], c[1]), (c[1], c[2]), (c[2], c[3]), (c[3], c[0]),
                (proj(-1, kitchenNearZ, 0), proj(1, kitchenNearZ, 0)),
                (proj(-1, kitchenFarZ, 0), proj(1, kitchenFarZ, 0)),
                (proj(0, 0, 0), proj(0, kitchenNearZ, 0)),
                (proj(0, kitchenFarZ, 0), proj(0, 1, 0)),
            ], width: 2.5, dash: max(3, bounds.height * 0.009))
        }
    }

    // MARK: - Net (vertical band at z = 0.5, seen at an angle from the corner camera)

    private func netTopY(_ wx: CGFloat) -> CGFloat { Court.netTopY(wx) }

    private func drawNet(ctx: CGContext) {
        let sagSteps = 16
        let topPts: [CGPoint] = (0...sagSteps).map { i in
            let wx = -1 + 2 * CGFloat(i) / CGFloat(sagSteps)
            return proj(wx, 0.5, netTopY(wx))
        }
        let bl = proj(-1, 0.5, 0); let br = proj(1, 0.5, 0)

        // Mesh body (top edge follows the sag)
        ctx.setFillColor(theme.netMesh)
        ctx.beginPath()
        ctx.move(to: bl)
        ctx.addLine(to: br)
        for p in topPts.reversed() { ctx.addLine(to: p) }
        ctx.closePath()
        ctx.fillPath()

        // Vertical strands
        ctx.setStrokeColor(theme.netStrand)
        ctx.setLineWidth(0.8)
        let vSteps = 55
        for i in 0...vSteps {
            let wx = -1 + 2 * CGFloat(i) / CGFloat(vSteps)
            line(ctx, from: proj(wx, 0.5, 0), to: proj(wx, 0.5, netTopY(wx)))
        }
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
            ctx.setShadow(offset: .zero, blur: bounds.height * 0.012 * theme.glowStrength,
                          color: theme.netTape)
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
            holiday.drawNetDecor(ctx, holiday: h, project: proj, scale: bounds.height)
        }

        // Posts: center + sides
        drawPost(ctx, atX: 0)
        drawPost(ctx, atX: -1)
        drawPost(ctx, atX: 1)
    }

    private func drawPost(_ ctx: CGContext, atX wx: CGFloat) {
        let base = proj(wx, 0.5, 0)
        let top  = proj(wx, 0.5, netTopY(wx))
        let w: CGFloat = 0.25 * ppf(atWx: wx, atWz: 0.5)
        ctx.setStrokeColor(theme.netPost)
        ctx.setLineWidth(w)
        ctx.setLineCap(.round)
        line(ctx, from: base, to: top)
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
        for (i, t) in trailPoints.enumerated() {
            guard isBehindNet(t) == behindNet else { continue }
            let frac = CGFloat(i) / CGFloat(count)
            let r = max(minBallPx, ballRFt * ppf(atWx: t.x, atWz: t.z)) * frac
            let p = proj(t)
            ctx.setFillColor(theme.ballTrail.withAlphaComponent(frac * 0.28).cgColor)
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
    }

    // MARK: - Ball (yellow holed pickleball)

    private func drawBall(ctx: CGContext) {
        let ball = engine.ball
        let p = proj(ball)
        let s = ppf(atWx: ball.x, atWz: ball.z)
        let r: CGFloat = max(minBallPx, ballRFt * s)
        let rim: CGFloat = max(0.6, r * 0.09)
        if let h = appearancePreset.holiday {
            holiday.drawBall(ctx, holiday: h, theme: theme, center: p, radius: r, spin: engine.ballSpin)
            return
        }

        // Under black light the ball itself glows
        if theme.glowStrength > 0 {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: r * 1.4 * theme.glowStrength,
                          color: theme.ballBody)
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
        let tint = theme.teamColor(facing: facing).withAlphaComponent(0.65)
        if let cached = tintedPaddleCache[key] { return cached }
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
        guard let img = bctx.makeImage() else { return base }
        tintedPaddleCache[key] = img
        return img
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

        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: phi)
        // The far paddle is seen from its other side, and a backhand shows the
        // paddle's other face; either flips the sprite artwork about its long
        // axis. A backhand is contact away from the forehand side, which for a
        // lefty is the mirror of a righty's.
        let backhand = state.swingPhase && state.stance != side * state.hand
        if (side < 0) != backhand {
            ctx.scaleBy(x: -1, y: 1)
        }

        // Sprite is authored upright: handle hangs DOWN from the grip pivot,
        // face extends UP; the image rect places the pivot at the grip junction
        let spriteRect = CGRect(x: -wPx / 2, y: -Self.paddlePivotFrac * hPx,
                                width: wPx, height: hPx)
        ctx.setShadow(offset: CGSize(width: 0.05 * hPx, height: -0.06 * hPx),
                      blur: 0.10 * hPx,
                      color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
        if let img = paddleSprite(facing: side) {
            ctx.interpolationQuality = .high
            ctx.draw(img, in: spriteRect)
        } else {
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

    private func overlayUnit(_ rect: NSRect) -> CGFloat { min(rect.height, rect.width / 1.6) }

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
    private func drawGlassPanel(_ ctx: CGContext, rect: CGRect, corner: CGFloat, shadowBlur: CGFloat,
                                fillColor: CGColor? = nil) {
        let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -shadowBlur * 0.3), blur: shadowBlur,
                      color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.22))
        ctx.setFillColor(fillColor ?? theme.glassFill)
        ctx.addPath(path); ctx.fillPath()
        ctx.restoreGState()
        ctx.setStrokeColor(theme.glassStroke)
        ctx.setLineWidth(1)
        ctx.addPath(path); ctx.strokePath()
    }

    // Translucent rounded "glass" panel; returns the padded content rect
    @discardableResult
    private func drawCard(_ ctx: CGContext, _ rail: Rail, top: CGFloat, height: CGFloat) -> CGRect {
        let rect = CGRect(x: rail.x, y: top - height, width: rail.width, height: height)
        drawGlassPanel(ctx, rect: rect, corner: rail.corner, shadowBlur: rail.pad, fillColor: theme.cardFill)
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

    private func drawCourtClock(ctx: CGContext, rect: NSRect) {
        let now = previewDate ?? Date()
        let unit = overlayUnit(rect)
        // Monoton (the download page's brand face) is far wider than SF, so the
        // time is set a little smaller and the date a little larger than before
        // to keep its thin inline strokes legible.
        let usesBrand = BrandFont.font(12) != nil
        let tSize = unit * (usesBrand ? 0.050 : 0.060)
        let dSize = unit * (usesBrand ? 0.026 : 0.023)
        let margin = unit * 0.05

        let timeAS = NSAttributedString(string: timeFmt.string(from: now),
                                        attributes: brandAttrs(tSize, .bold, monoDigits: true))
        let dateAS = NSAttributedString(string: dayFmt.string(from: now),
                                        attributes: brandAttrs(dSize, .semibold))
        let timeSz = timeAS.size(), dateSz = dateAS.size()

        let dateY = margin
        let timeY = dateY + dSize * (usesBrand ? 1.7 : 1.5)
        drawGradientText(ctx, dateAS, at: CGPoint(x: rect.width - margin - dateSz.width, y: dateY),
                         alpha: 0.80, glowBlur: dSize * 0.24)
        drawGradientText(ctx, timeAS, at: CGPoint(x: rect.width - margin - timeSz.width, y: timeY),
                         alpha: 1, glowBlur: tSize * 0.24)
    }

    /// Monoton with the site's 0.04em tracking; SF Rounded when it isn't available.
    private func brandAttrs(_ size: CGFloat, _ fallbackWeight: NSFont.Weight,
                            monoDigits: Bool = false) -> [NSAttributedString.Key: Any] {
        guard let font = BrandFont.font(size) else {
            return [.font: roundedFont(size, fallbackWeight, monoDigits: monoDigits),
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
        guard let image = bmp.makeImage() else { return nil }
        if gradientMaskCache.count > 8 { gradientMaskCache.removeAll() }
        gradientMaskCache[key] = image
        return image
    }

    /// Draws `string` filled with the theme's left-to-right clock gradient and
    /// haloed by its neon glow (or a soft dark shadow when the theme has none),
    /// like the download page's brand title.
    private func drawGradientText(_ ctx: CGContext, _ string: NSAttributedString, at origin: CGPoint,
                                  alpha: CGFloat, glowBlur: CGFloat) {
        guard string.length > 0 else { return }
        let size = string.size()
        let scale = max(1, abs(ctx.userSpaceToDeviceSpaceTransform.a))
        let stops = theme.clockGradient
        // Three stops sit at 0 / 45 / 100 %, as in the site's CSS gradient.
        let locations: [CGFloat] = stops.count == 3 ? [0, 0.45, 1]
            : stops.indices.map { CGFloat($0) / CGFloat(max(1, stops.count - 1)) }
        guard stops.count >= 2, let mask = gradientTextMask(string, size: size, scale: scale),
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
        } else if appearancePreset != .inkPaper {
            ctx.setShadow(offset: CGSize(width: 0, height: -glowBlur * 0.12), blur: glowBlur * 0.5,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.60))
        }
        // The shadow applies to the composited layer, so the glow follows the
        // letterforms rather than the gradient's bounding box.
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.clip(to: rect, mask: mask)
        ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.midY),
                               end: CGPoint(x: rect.maxX, y: rect.midY), options: [])
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    // MARK: - Weather card

    private func drawWeather(ctx: CGContext, rect: NSRect, rail: Rail, top: CGFloat) -> CGFloat {
        guard let snap = weatherProvider?.snapshot else { return top }
        let kSize = overlayUnit(rect) * 0.016
        let kickerH = kSize * 1.6
        let bigSize = overlayUnit(rect) * 0.052
        let rowSize = overlayUnit(rect) * 0.020
        let rowH = rowSize * 1.6
        let badgeH = overlayUnit(rect) * 0.032

        let rowCount: CGFloat = snap.tomorrowMax != nil ? 4 : 3
        let contentH = kickerH + bigSize * 1.35 + rowH * rowCount + rail.pad * 0.8 + badgeH
        let content = drawCard(ctx, rail, top: top, height: contentH + rail.pad * 2)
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

    private func drawTournaments(ctx: CGContext, rect: NSRect, rail: Rail, top: CGFloat) -> CGFloat {
        guard let provider = tournamentProvider else { return top }
        guard rail.width > overlayUnit(rect) * 0.12 else { return top }
        let kSize = overlayUnit(rect) * 0.016
        let kickerH = kSize * 1.6
        let rowSize = overlayUnit(rect) * 0.020
        let lineH = rowSize * 1.6
        let maxW = rail.width - rail.pad * 2

        if let unsupported = provider.unsupportedRegion {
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
        let perPage = 3

        if fetched.isEmpty {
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
        let content = drawCard(ctx, rail, top: top, height: contentH + rail.pad * 2)

        var y = content.maxY - kickerH
        let glyph = drawSymbol("trophy.fill", at: CGPoint(x: content.minX, y: y + kSize * 0.05),
                               size: kSize * 1.15, alpha: 0.40)
        NSAttributedString(string: "TOURNAMENTS · \(snap.metroName.uppercased()) · \(windowLabel)",
                           attributes: kickerAttrs(kSize))
            .draw(at: NSPoint(x: glyph.maxX + kSize * 0.6, y: y))

        // Rows fade out/in at each page boundary; the header stays put so only
        // the rotating content dims — the same alpha-scrub technique used for
        // the ambient wallpaper ghosts.
        let fadeAlpha: CGFloat = numPages <= 1 ? 1 : tournamentFadeAlpha()
        ctx.saveGState()
        ctx.setAlpha(fadeAlpha)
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
        ctx.restoreGState()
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

    private func drawDrill(ctx: CGContext, rect: NSRect, rail: Rail, bottom: CGFloat) {
        guard drillEnabled, let drill = PickleballDrills.drillOfTheDay(
            level: drillLevel, date: previewDate ?? Date(),
            calendar: previewDate == nil ? .current : Self.previewCalendar) else { return }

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

    private func drawScoreboard(ctx: CGContext, rect: NSRect) {
        let size = overlayUnit(rect) * 0.038
        let y = rect.height * 0.18

        let scoreAttrs = textAttrs(size, .semibold, alpha: 0.90, monoDigits: true)

        let score = NSMutableAttributedString()
        score.append(teamLabel("TEAM A  ", size, theme.teamA))
        // Love Match calls a zero what tennis does
        let call: (Int) -> String = { self.appearancePreset == .valentines && $0 == 0 ? "LOVE" : "\($0)" }
        score.append(NSAttributedString(string: "\(call(engine.nearScore))  –  \(call(engine.farScore))",
                                        attributes: scoreAttrs))
        score.append(teamLabel("  TEAM B", size, theme.teamB))
        let sz = score.size()
        let x0 = sceneRect.midX - sz.width / 2

        // Glass pill behind the score line, matching the rail cards
        let padX = size * 1.5, padY = size * 0.42
        let pill = CGRect(x: x0 - padX, y: y - padY, width: sz.width + padX * 2, height: sz.height + padY * 2)
        drawGlassPanel(ctx, rect: pill, corner: pill.height / 2, shadowBlur: 0)

        score.draw(at: NSPoint(x: x0, y: y))

        // Serve dot (ball-yellow) beside the serving side; doubles adds the
        // server number (the third number of the real 0-0-2 call)
        let r = size * 0.16
        let nearServing = engine.nearServing
        let dotX = nearServing ? x0 - r * 3 : x0 + sz.width + r
        ctx.setFillColor(accentYellow.withAlphaComponent(0.85).cgColor)
        ctx.fillEllipse(in: CGRect(x: dotX, y: y + sz.height * 0.38 - r, width: r * 2, height: r * 2))
        if engine.format == .doubles {
            let sn = NSAttributedString(string: "\(engine.serverNumber)",
                                        attributes: textAttrs(size * 0.52, .bold, alpha: 0.70,
                                                              color: accentYellow, monoDigits: true))
            let snSz = sn.size()
            let snX = nearServing ? dotX - snSz.width - r : dotX + r * 2 + r
            sn.draw(at: NSPoint(x: snX, y: y + sz.height * 0.38 - snSz.height / 2))
        }

        // Games tally above the pill once a game has been won
        if engine.nearGames + engine.farGames > 0 {
            let games = NSAttributedString(string: "GAMES \(engine.nearGames) – \(engine.farGames)",
                                           attributes: textAttrs(size * 0.45, .semibold, alpha: 0.40,
                                                                 kern: size * 0.04))
            let gsz = games.size()
            games.draw(at: NSPoint(x: sceneRect.midX - gsz.width / 2, y: pill.minY - gsz.height * 1.3))
        }

        // Brief GAME banner when a game is won
        if engine.gameBannerTimer > 0 {
            let pulse = 0.35 + 0.45 * abs(sin(engine.gameBannerTimer * .pi * 1.5))
            let banner = NSAttributedString(string: "GAME",
                                            attributes: textAttrs(size * 1.8, .bold, alpha: pulse,
                                                                  color: accentYellow))
            let bsz = banner.size()
            banner.draw(at: NSPoint(x: sceneRect.midX - bsz.width / 2, y: pill.maxY + sz.height * 0.25))
        }
    }

    // MARK: - Helpers

    private func line(_ ctx: CGContext, from a: CGPoint, to b: CGPoint) {
        ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
    }

    private func fillQuad(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, color: CGColor) {
        let p = CGMutablePath()
        p.move(to: a); p.addLine(to: b); p.addLine(to: c); p.addLine(to: d); p.closeSubpath()
        ctx.setFillColor(color)
        ctx.addPath(p)
        ctx.fillPath()
    }

    private func strokeQuad(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) {
        let p = CGMutablePath()
        p.move(to: a); p.addLine(to: b); p.addLine(to: c); p.addLine(to: d); p.closeSubpath()
        ctx.addPath(p)
        ctx.strokePath()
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
    })

    override var hasConfigureSheet: Bool { true }
    override var configureSheet: NSWindow? {
        configureController.refresh()
        return configureController.window
    }
}
