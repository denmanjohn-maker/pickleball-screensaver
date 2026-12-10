import AppKit
import QuartzCore

var failures: [String] = []
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition(), failures.count < 30 { failures.append(message) }
}
let origin = Vec3(x: -0.4, y: 0.2, z: 0.1)
let bounce = Vec3(x: 0.3, y: 0, z: 0.75)
func frame(_ number: Int, events: [ArtEvent] = [], ball: Vec3 = origin,
           live: Bool = true, games: Int = 0) -> ArtFrame {
    ArtFrame(number: number, events: events, ball: ball, live: live, games: games)
}
func bitmap(width: Int = 320, height: Int = 180, draw: (CGContext) -> Void) -> Data {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    draw(ctx)
    return Data(bytes: ctx.data!, count: width * height * 4)
}

let suite = "com.pickleball.art-tests.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
check(ThemeSettings.load(from: defaults).appearance == .classic, "Fresh settings are not Classic")
check(ThemeSettings(theme: "classic").appearance == .classic, "Classic saved identifier changed")
check(ThemeSettings(theme: "blacklight").appearance == .blacklight, "Black Light saved identifier changed")
check(ThemeSettings(theme: "future-preset").appearance == .classic, "Unknown saved choice not compatible")
for preset in AppearancePreset.allCases {
    var settings = ThemeSettings()
    settings.appearance = preset
    settings.save(to: defaults)
    check(ThemeSettings.load(from: defaults).appearance == preset, "Appearance did not persist: \(preset)")
    check(Theme.named(preset.rawValue).backgroundBase == preset.theme.backgroundBase, "Theme resolution differs")
}
var rotatingSettings = ThemeSettings(theme: "blacklight")
rotatingSettings.rotationEnabled = true
rotatingSettings.rotationMinutes = 5
rotatingSettings.rotationPresets = [.blacklight, .inkPaper, .holidayAuto, .blacklight]
rotatingSettings.save(to: defaults)
let loadedRotation = ThemeSettings.load(from: defaults)
check(loadedRotation.appearance == .blacklight, "Rotation changed the legacy appearance key")
check(loadedRotation.rotationEnabled, "Appearance rotation preference did not persist")
check(loadedRotation.safeRotationMinutes == 5, "Appearance rotation interval did not persist")
check(loadedRotation.rotationPresets == [.blacklight, .inkPaper, .holidayAuto],
      "Rotation presets were not deduplicated")
var schedule = AppearanceRotationSchedule(
    presets: [.classic, .blacklight, .holidayAuto], interval: 60, startingAt: 100, initial: .classic
)!
check(schedule.advanceIfNeeded(at: 159) == nil, "Appearance changed before the interval")
check(schedule.advanceIfNeeded(at: 160) == .blacklight, "Appearance did not change at the boundary")
check(schedule.advanceIfNeeded(at: 281) == .classic, "Rotation did not skip elapsed intervals and wrap")
defaults.removePersistentDomain(forName: suite)
check(AppearancePreset.allCases.map(\.title) ==
      ["Classic", "Black Light", "Living Court", "Ink-and-paper", "Rally Painting",
       "Sun-Faded Rec League", "Saturday Broadcast", "Picture Reveal",
       "Love Match", "Haunted Court", "Candy Cane Classic", "Star-Spangled Smash", "Holiday Auto"],
      "Preset catalog differs")
check(ThemeSettings(theme: "fourth-of-july").appearance == .fourthOfJuly, "4th of July saved identifier changed")
check(ThemeSettings(theme: "holiday-auto").appearance == .holidayAuto, "Holiday Auto saved identifier changed")

// Holiday Auto wears each holiday for its whole month, Classic otherwise
var utc = Calendar(identifier: .gregorian)
utc.timeZone = TimeZone(secondsFromGMT: 0)!
func day(_ y: Int, _ m: Int, _ d: Int, _ hour: Int = 12) -> Date {
    utc.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
}
let byMonth: [AppearancePreset] = [.classic, .valentines, .classic, .classic, .classic, .classic,
                                   .fourthOfJuly, .classic, .classic, .halloween, .classic, .christmas]
for (i, expected) in byMonth.enumerated() {
    for d in [1, 15, 28] {
        check(AppearancePreset.holidayAuto.resolved(on: day(2026, i + 1, d), calendar: utc) == expected,
              "Holiday Auto month \(i + 1) day \(d) is not \(expected)")
    }
}
check(AppearancePreset.holidayAuto.resolved(on: day(2028, 2, 29), calendar: utc) == .valentines, "Leap day lost Valentine's")
check(AppearancePreset.holidayAuto.resolved(on: day(2026, 12, 31, 23), calendar: utc) == .christmas, "New Year's Eve lost Christmas")
check(AppearancePreset.holidayAuto.resolved(on: day(2027, 1, 1, 0), calendar: utc) == .classic, "New Year kept Christmas")
check(AppearancePreset.holidayAuto.resolved(on: day(2026, 10, 31, 23), calendar: utc) == .halloween, "Halloween night lost")
for preset in AppearancePreset.allCases where preset != .holidayAuto {
    check(preset.resolved(on: day(2026, 10, 3), calendar: utc) == preset, "\(preset) resolved to another look")
}
check(AppearancePreset.allCases.compactMap(\.holiday).count == Holiday.allCases.count, "Holiday mapping incomplete")
// The month table is Gregorian even when the user's preferred calendar is not
for identifier in [Calendar.Identifier.hebrew, .islamicUmmAlQura, .chinese] {
    var other = Calendar(identifier: identifier)
    other.timeZone = utc.timeZone
    check(AppearancePreset.holidayAuto.resolved(on: day(2026, 12, 15), calendar: other) == .christmas,
          "\(identifier) calendar lost Christmas")
    check(AppearancePreset.holidayAuto.resolved(on: day(2026, 3, 15), calendar: other) == .classic,
          "\(identifier) calendar picked a holiday in March")
}
// The month boundary follows the calendar's time zone
var tokyo = utc
tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
check(AppearancePreset.holidayAuto.resolved(on: day(2026, 11, 30, 20), calendar: tokyo) == .christmas,
      "Holiday Auto ignored the local time zone")

let atmosphereNoon = AtmosphereState(
    weatherCode: 0, isDay: true, localMinute: 720, sunriseMinute: 390, sunsetMinute: 1170,
    calendar: utc, date: day(2026, 3, 1)
)
check(atmosphereNoon.period == .day && atmosphereNoon.condition == .clear, "Clear daytime ambience mapped incorrectly")
let atmosphereDawn = AtmosphereState(
    weatherCode: 63, isDay: true, localMinute: 420, sunriseMinute: 420, sunsetMinute: 1140,
    calendar: utc, date: day(2026, 3, 1)
)
check(atmosphereDawn.period == .dawn && atmosphereDawn.condition == .rain, "Dawn rain ambience mapped incorrectly")
let atmosphereDusk = AtmosphereState(
    weatherCode: 75, isDay: true, localMinute: 1150, sunriseMinute: 420, sunsetMinute: 1140,
    calendar: utc, date: day(2026, 3, 1)
)
check(atmosphereDusk.period == .dusk && atmosphereDusk.condition == .snow, "Dusk snow ambience mapped incorrectly")

// Holiday effects: bounded, deduplicated, resettable, and draw without mutating
let festive = HolidayEffects()
// Built here: top-level globals declared later in this file are not yet initialized
let festiveImpacts = frame(1, events: [.contact(position: origin, facing: 1), .bounce(bounce),
                                       .contact(position: bounce, facing: -1)])
for h in Holiday.allCases {
    festive.reset()
    festive.update(holiday: h, frame: festiveImpacts, dt: 1 / 60, animate: true)
    check(festive.bursts.count == 3, "\(h) dropped impacts")
    festive.update(holiday: h, frame: festiveImpacts, dt: 1, animate: true)
    check(festive.bursts.count == 3 && festive.bursts[0].age == 0,
          "\(h) replayed a duplicate frame")
    for n in 2...600 {
        let events: [ArtEvent] = n.isMultiple(of: 3) ? [.contact(position: origin, facing: 1), .bounce(bounce)] : []
        festive.update(holiday: h, frame: frame(n, events: events, live: n % 120 < 100), dt: 1 / 30, animate: true)
        check(festive.bursts.count <= HolidayEffects.maxBursts, "\(h) burst limit exceeded")
        check(festive.sky.count <= HolidayEffects.maxSky, "\(h) sky limit exceeded")
        check(festive.fireworks.count <= HolidayEffects.maxFireworks, "\(h) firework limit exceeded")
    }
    check(h != .fourthOfJuly || !festive.fireworks.isEmpty, "No fireworks on the 4th")
    check(h == .fourthOfJuly || !festive.sky.isEmpty, "\(h) sky is empty")
    let still = festive.time
    festive.update(holiday: h, frame: frame(601), dt: 1 / 30, animate: false)
    check(festive.time == still, "Reduce motion advanced \(h) decor")
    // Finished rallies under Reduce motion must not add frozen finale shells
    let frozen = festive.fireworks.map(\.age)
    for n in 602...640 {
        festive.update(holiday: h, frame: frame(n, live: n.isMultiple(of: 2)), dt: 1 / 30, animate: false)
    }
    check(festive.fireworks.map(\.age) == frozen, "Reduce motion changed \(h) fireworks")
    let draw: (CGContext) -> Void = { ctx in
        festive.drawSky(ctx, holiday: h, bounds: CGRect(x: 0, y: 0, width: 320, height: 180))
        festive.drawCourtDecor(ctx, holiday: h, project: { CGPoint(x: 80 + $0.x * 100, y: 20 + $0.z * 130 + $0.y * 60) })
        festive.drawBursts(ctx, holiday: h, theme: AppearancePreset.classic.theme,
                           project: { CGPoint(x: 80 + $0.x * 100, y: 20 + $0.z * 130 + $0.y * 60) },
                           pixelsPerFoot: { _ in 8 })
        festive.drawBall(ctx, holiday: h, theme: AppearancePreset.classic.theme,
                         center: CGPoint(x: 160, y: 90), radius: 12, spin: 0.7, heading: 0.4)
    }
    let sky = festive.sky.count, bursts = festive.bursts.count
    check(bitmap(draw: draw) == bitmap(draw: draw) && festive.sky.count == sky && festive.bursts.count == bursts,
          "\(h) redraw mutated decor")
    // Paddle costumes keep the sprite's size, so the grip pivot and face
    // center the view measures from paddle.png still line up
    if let spriteCtx = CGContext(data: nil, width: 52, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: RenderCache.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        spriteCtx.setFillColor(CGColor(gray: 0.5, alpha: 1))
        spriteCtx.fill(CGRect(x: 0, y: 0, width: 52, height: 100))
        let costume = spriteCtx.makeImage().flatMap {
            HolidayCostumes.paddleSprite(holiday: h, base: $0, team: AppearancePreset.classic.theme.teamA)
        }
        check(costume?.width == 52 && costume?.height == 100, "\(h) paddle costume changed the sprite size")
    } else {
        check(false, "Could not make a test paddle sprite")
    }
    festive.reset()
    check(festive.sky.isEmpty && festive.bursts.isEmpty && festive.fireworks.isEmpty && festive.time == 0,
          "\(h) reset left decor")
}

let living = ArtEffects()
let impactFrame = frame(1, events: [.contact(position: origin, facing: 1), .bounce(bounce),
                                    .contact(position: bounce, facing: -1)])
living.update(preset: .livingCourt, frame: impactFrame, dt: 1 / 60)
check(living.ripples.count == 1 && living.halos.count == 2, "Ordered frame batch dropped impacts")
check(living.ripples[0].position.y == 0 && living.halos[0].position.y == origin.y, "Impact positions altered")
living.update(preset: .livingCourt, frame: impactFrame, dt: 1)
check(living.ripples.count == 1 && living.halos[0].age == 0, "Duplicate frame replayed or aged effects")
for n in 2...40 {
    living.update(preset: .livingCourt,
                  frame: frame(n, events: [.contact(position: origin, facing: 1), .bounce(bounce)]), dt: 0)
}
check(living.ripples.count == ArtEffects.maxRipples, "Ripple hard limit not enforced")
check(living.halos.count == ArtEffects.maxHalos, "Halo hard limit not enforced")
for n in 41...120 { living.update(preset: .livingCourt, frame: frame(n, live: false), dt: 1 / 60) }
check(living.ripples.isEmpty && living.halos.isEmpty, "Expired impacts retained")

let paint = ArtEffects()
paint.update(preset: .rallyPainting,
             frame: frame(1, events: [.contact(position: origin, facing: 1), .bounce(bounce),
                                      .contact(position: bounce, facing: -1)]), dt: 0)
check(paint.strokes.count == 2 && paint.strokes[0].samples.count == 2, "Contact did not separate strokes")
check(paint.strokes[0].facing == 1 && paint.strokes[1].facing == -1, "Team identity lost")
paint.update(preset: .rallyPainting, frame: frame(2, live: false), dt: 1 / 60)
let completedCount = paint.strokes.last!.samples.count
paint.update(preset: .rallyPainting, frame: frame(3, ball: Vec3(x: 8, y: 0, z: 8), live: false), dt: 1 / 60)
check(paint.strokes.last!.samples.count == completedCount, "Dead-ball settling painted")
paint.update(preset: .rallyPainting, frame: frame(4, events: [.contact(position: origin, facing: 1)]), dt: 0)
check(paint.strokes.count == 3 && paint.strokes.last!.samples.count == 1, "Rally restart joined old artwork")
paint.update(preset: .rallyPainting, frame: frame(5, live: false, games: 1), dt: 0)
check(paint.strokes.allSatisfy { $0.fadeRemaining == 2 }, "Game end did not begin dissolve")
paint.update(preset: .rallyPainting,
             frame: frame(6, events: [.contact(position: origin, facing: -1)], games: 1), dt: 0.25)
check(paint.strokes.last!.fadeRemaining == nil, "New-game stroke dissolved with old game")
for n in 7...15 { paint.update(preset: .rallyPainting, frame: frame(n, games: 1), dt: 0.25) }
check(paint.strokes.count == 1, "Old-game painting not removed after dissolve")

paint.reset()
paint.update(preset: .rallyPainting, frame: frame(1, events: [.contact(position: origin, facing: 1)]), dt: 0)
for n in 2...1200 {
    let p = Vec3(x: -0.4 + CGFloat(n) / 1000, y: 0.2, z: 0.1 + CGFloat(n) / 2000)
    let events: [ArtEvent] = n == 100 ? [.bounce(bounce)] : []
    paint.update(preset: .rallyPainting, frame: frame(n, events: events, ball: p), dt: 1 / 30)
    check(paint.strokes[0].samples.count <= ArtEffects.maxSamples, "Stroke sample budget exceeded")
}
check(paint.strokes[0].samples[0].position.x == origin.x, "Decimation lost launch anchor")
check(paint.strokes[0].samples.contains { $0.anchor && $0.position.x == bounce.x && $0.position.z == bounce.z },
      "Decimation lost bounce anchor")
let project: (Vec3) -> CGPoint = { CGPoint(x: 80 + $0.x * 100, y: 20 + $0.z * 130) }
let corners = [Vec3(x: -1, y: 0, z: 0), Vec3(x: 1, y: 0, z: 0),
               Vec3(x: 1, y: 0, z: 1), Vec3(x: -1, y: 0, z: 1)].map(project)
let sampleCount = paint.strokes[0].samples.count
let image1 = bitmap { paint.drawFloor($0, preset: .rallyPainting, theme: AppearancePreset.rallyPainting.theme,
                                     project: project, courtCorners: corners) }
let image2 = bitmap { paint.drawFloor($0, preset: .rallyPainting, theme: AppearancePreset.rallyPainting.theme,
                                     project: project, courtCorners: corners) }
check(image1 == image2 && paint.strokes[0].samples.count == sampleCount, "Redraw mutated painting or cache output")
let paper1 = bitmap { ArtTextures.drawPaper($0, in: CGRect(x: 0, y: 0, width: 320, height: 180)) }
let paper2 = bitmap { ArtTextures.drawPaper($0, in: CGRect(x: 0, y: 0, width: 320, height: 180)) }
check(paper1 == paper2, "Paper texture changes on redraw")
for n in 1201...1400 {
    paint.update(preset: .rallyPainting,
                 frame: frame(n, events: [.contact(position: origin, facing: 1)]), dt: 0)
}
check(paint.strokes.count == ArtEffects.maxStrokes, "Stroke history hard limit not enforced")
check(paint.strokes.prefix(16).allSatisfy { $0.fadeRemaining != nil }, "Capacity eviction has no fade")
paint.reset()
check(paint.strokes.isEmpty && paint.ripples.isEmpty && paint.halos.isEmpty, "Reset left visual history")

for format in [GameFormat.singles, .doubles] {
    var reference: [String]?
    for preset in AppearancePreset.allCases {
        let view = PickleballScreensaverView(frame: NSRect(x: 0, y: 0, width: 320, height: 180), isPreview: true)!
        view.ambientEnabled = false
        view.courtMotion = .still
        view.setFormat(format)
        view.applyAppearance(preset)
        var fingerprint: [String] = []
        view.simStats = { fingerprint.append($0) }
        view.reseed(42)
        for n in 0..<36000 { view.step(now: 90 + Double(n) / 60, dt: 1 / 60) }
        check(!fingerprint.isEmpty, "Game comparison produced no shots")
        if let reference { check(reference == fingerprint, "\(preset) changes \(format) gameplay") }
        else { reference = fingerprint }
    }
}

let engine = RallyEngine()
engine.reseed(42)
let longPainting = ArtEffects()
var impactCount = 0
var gamesSeen = 0
for n in 0..<216000 {
    engine.step(dt: 1 / 60)
    let events: [ArtEvent] = engine.frameEvents.map {
        switch $0 {
        case .contact(let c): impactCount += 1; return .contact(position: c.ball, facing: c.player.facing)
        case .bounce(let p): return .bounce(p)
        }
    }
    gamesSeen = engine.nearGames + engine.farGames
    longPainting.update(preset: .rallyPainting,
                        frame: frame(n, events: events, ball: engine.ball,
                                     live: engine.phase != .betweenPoints && engine.phase != .dead,
                                     games: gamesSeen), dt: 1 / 60)
    check(longPainting.strokes.count <= ArtEffects.maxStrokes, "Long simulation exceeded stroke limit")
    check(longPainting.strokes.allSatisfy { $0.samples.count <= ArtEffects.maxSamples },
          "Long simulation exceeded sample limit")
}
check(impactCount > 1000 && gamesSeen > 0, "Long artwork check did not cover games and many shots")

_ = NSApplication.shared
// Lay out the fullest sheet: with the Pickleball Photos helper installed, the
// Photos album source and its button row are shown too.
PhotosBridge.isHelperInstalled = { true }
let controller = ConfigureSheetController()
controller.refresh()
let content = controller.window.contentView!
func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
let controls = descendants(content)
check(controls.contains { $0 is NSScrollView }, "Settings body is not scrollable")
check(controller.window.contentView?.bounds.height ?? .infinity <= 760,
      "Settings sheet height is not bounded")
let popup = controls.compactMap { $0 as? NSPopUpButton }
    .first { $0.itemTitles == AppearancePreset.allCases.map(\.title) }
check(popup != nil, "Appearance menu missing choices")
check(controls.compactMap { $0 as? NSPopUpButton }.contains {
    $0.itemTitles == MatchProfile.allCases.map(\.title)
}, "Rally profile menu missing choices")
check(controls.compactMap { $0 as? NSPopUpButton }.contains {
    $0.itemTitles == PictureSource.allCases.map(\.title)
}, "Picture source menu missing choices")
let saved = ThemeSettings.load().theme
for preset in AppearancePreset.allCases {
    popup?.selectItem(withTitle: preset.title)
    content.layoutSubtreeIfNeeded()
    check(content.bounds.contains(popup!.convert(popup!.bounds, to: content)), "Appearance menu clipped")
}
let cancel = controls.compactMap { $0 as? NSButton }.first { $0.title == "Cancel" }!
cancel.performClick(nil)
check(ThemeSettings.load().theme == saved, "Cancel saved a selection")
controller.refresh()
check(popup?.titleOfSelectedItem == ThemeSettings(theme: saved).appearance.title, "Refresh kept cancelled selection")

func render(_ view: PickleballScreensaverView) -> Data {
    bitmap(width: Int(view.bounds.width), height: Int(view.bounds.height)) { ctx in
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        view.draw(view.bounds)
        NSGraphicsContext.current = nil
    }
}
func artView(_ preset: AppearancePreset) -> PickleballScreensaverView {
    let view = PickleballScreensaverView(frame: NSRect(x: 0, y: 0, width: 320, height: 180), isPreview: true)!
    view.ambientEnabled = false
    view.courtMotion = .still
    view.previewDate = Date(timeIntervalSince1970: 1_791_014_400)
    view.applyAppearance(preset)
    view.reseed(42)
    return view
}
let retained = artView(.rallyPainting)
for n in 0..<1200 { retained.step(now: 90 + Double(n) / 60, dt: 1 / 60) }
let beforeUnchangedOptions = render(retained)
retained.applyAppearance(.rallyPainting)
check(render(retained) == beforeUnchangedOptions, "Unchanged appearance erased accumulated painting")
retained.applyAppearance(.classic)
retained.applyAppearance(.rallyPainting)
check(render(retained) != beforeUnchangedOptions, "Changing appearance did not reset painting")

let classicView = artView(.classic)
let livingView = artView(.livingCourt)
var comparedImpact = false
for n in 0..<600 {
    classicView.step(now: 90 + Double(n) / 60, dt: 1 / 60)
    livingView.step(now: 90 + Double(n) / 60, dt: 1 / 60)
    if !livingView.rallyEvents.isEmpty {
        check(render(classicView) != render(livingView), "Living Court impact is not visibly rendered")
        comparedImpact = true
        break
    }
}
check(comparedImpact, "Living Court visual comparison did not reach an impact")

let clearView = artView(.classic)
clearView.setPreviewWeather(code: 0, isDay: true, localMinute: 720)
clearView.step(now: 90, dt: 1 / 60)
let rainView = artView(.classic)
rainView.setPreviewWeather(code: 63, isDay: true, localMinute: 720)
rainView.step(now: 90, dt: 1 / 60)
check(render(clearView) != render(rainView), "Weather ambience has no visible effect")

let nightState = AtmosphereState(
    weatherCode: 0, isDay: true, localMinute: 1320, sunriseMinute: 390, sunsetMinute: 1170,
    calendar: utc, date: day(2026, 3, 1)
)
check(nightState.period == .night, "Advancing local time did not update daylight ambience")

let autoView = artView(.holidayAuto)
check(autoView.selectedPreset == .holidayAuto && autoView.appearancePreset == .halloween,
      "Holiday Auto did not resolve October to Haunted Court")
autoView.previewDate = Date(timeIntervalSince1970: 1_796_083_200)   // 2026-12-01
check(autoView.appearancePreset == .christmas, "Holiday Auto did not roll over to December")
autoView.previewDate = Date(timeIntervalSince1970: 1_798_761_600)   // 2027-01-01
check(autoView.appearancePreset == .classic, "Holiday Auto did not return to Classic")
for preset in [AppearancePreset.valentines, .halloween, .christmas, .fourthOfJuly] {
    let plain = artView(.classic), festive = artView(preset)
    for n in 0..<240 {
        plain.step(now: 90 + Double(n) / 60, dt: 1 / 60)
        festive.step(now: 90 + Double(n) / 60, dt: 1 / 60)
    }
    check(render(plain) != render(festive), "\(preset) is not visibly rendered")
}

func solidImage(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGImage {
    let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    return ctx.makeImage()!
}
let red = solidImage(1, 0, 0), blue = solidImage(0, 0, 1)
let photoFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try? FileManager.default.createDirectory(at: photoFolder, withIntermediateDirectories: true)
let localPhoto = photoFolder.appendingPathComponent("personal.png")
let personalData = NSBitmapImageRep(cgImage: red).representation(using: .png, properties: [:])
try? personalData?.write(to: localPhoto)
if let bookmark = try? photoFolder.bookmarkData(options: .withSecurityScope, relativeTo: nil),
   let folderProvider = FolderPictureProvider(bookmark: bookmark) {
    var waits = 0
    while folderProvider.ready == nil && waits < 40 {
        folderProvider.updateIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        waits += 1
    }
    check(folderProvider.ready != nil, "Security-scoped folder did not provide its local photo")
} else {
    check(false, "Security-scoped folder could not be initialized")
}
try? FileManager.default.removeItem(at: photoFolder)

let badFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try? FileManager.default.createDirectory(at: badFolder, withIntermediateDirectories: true)
try? Data("not an image".utf8).write(to: badFolder.appendingPathComponent("broken.png"))
if let bookmark = try? badFolder.bookmarkData(options: .withSecurityScope, relativeTo: nil),
   let brokenProvider = FolderPictureProvider(bookmark: bookmark) {
    var waits = 0
    while !brokenProvider.sourceUnavailable && waits < 40 {
        brokenProvider.updateIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        waits += 1
    }
    check(brokenProvider.sourceUnavailable, "Unreadable folder image retried instead of being removed")
}
try? FileManager.default.removeItem(at: badFolder)

let reveal = PictureReveal()
reveal.offer(red, isFallback: true)
let standIn = reveal.photo
check(standIn != nil && reveal.usingFallback, "Fallback photo not shown")
reveal.offer(blue)
check(reveal.photo !== standIn && !reveal.usingFallback, "Downloaded photo did not replace untouched fallback")
check(reveal.coverage == 0, "Fresh cover is not fully covered")
var tick = 0
for i in 0...120 {
    tick += 1
    let x = -0.8 + 1.6 * CGFloat(i) / 120
    reveal.update(frame: frame(tick, ball: Vec3(x: x, y: 0.3, z: 0.5)), dt: 1 / 60)
}
let stripe = reveal.coverage
check(stripe > 0.02 && stripe < 0.2, "Ball track did not erase a stripe (coverage \(stripe))")
check(reveal.hasRevealed, "Erasing did not mark the cover as revealed")
for i in 0...60 {
    tick += 1
    reveal.update(frame: frame(tick, ball: Vec3(x: 0, y: 0, z: CGFloat(i) / 60), live: false), dt: 1 / 60)
}
check(reveal.coverage == stripe, "Dead ball erased the cover")
let shown = reveal.photo
reveal.offer(red)
check(reveal.photo === shown, "New photo replaced a scratched cover mid-game")
tick += 1
reveal.update(frame: frame(tick, ball: Vec3(x: 0, y: 0.3, z: 0.2), games: 1), dt: 1 / 60)
check(reveal.finale != nil, "Game end did not start the full reveal")
for _ in 0...120 {
    tick += 1
    reveal.update(frame: frame(tick, ball: Vec3(x: 0.5, y: 0.3, z: 0.9), games: 1), dt: 1 / 60)
}
check(reveal.finale == 1 && reveal.coverage == stripe, "Full reveal did not hold without erasing")
tick += 1
reveal.update(frame: frame(tick, events: [.contact(position: origin, facing: 1)], games: 1), dt: 1 / 60)
check(reveal.finale == nil && reveal.photo !== shown, "Next game did not swap in the queued photo")
check(reveal.coverage < 0.01, "Next game did not start covered")
for i in 0...60 {
    tick += 1
    reveal.update(frame: frame(tick, ball: Vec3(x: 0, y: 0.3, z: CGFloat(i) / 60), games: 1), dt: 1 / 60)
}
check(reveal.coverage > 0.02, "Second game did not erase")
reveal.reset()
check(reveal.coverage == 0 && reveal.finale == nil && reveal.photo != nil, "Reset did not clear the cover")
reveal.clearPhotoSource()
check(reveal.photo == nil && reveal.wantsPhoto, "Changing picture sources retained personal image state")

// While the corners change on consecutive draws (a spin or lob zoom) the warp
// renders at half resolution; the first draw with still corners is back at
// full resolution and matches a fresh render. reset() forgets the motion.
func scratchedReveal() -> PictureReveal {
    let r = PictureReveal()
    r.offer(blue)
    for i in 0...60 {
        r.update(frame: frame(i + 1, ball: Vec3(x: -0.8 + 1.6 * CGFloat(i) / 60, y: 0.3, z: 0.5)), dt: 1 / 60)
    }
    return r
}
func revealCorners(_ k: CGFloat) -> [CGPoint] {
    [CGPoint(x: 60 + k, y: 20), CGPoint(x: 260 + k, y: 20), CGPoint(x: 220, y: 160), CGPoint(x: 100, y: 160)]
}
let movingReveal = scratchedReveal()
var warpScales: [CGFloat?] = []
for k in 0..<4 {
    _ = bitmap { movingReveal.draw($0, corners: revealCorners(CGFloat(k) * 4), scale: 1) }
    warpScales.append(movingReveal.warpScale)
}
check(warpScales == [1, 1, 0.5, 0.5], "Moving Picture Reveal warps not at half resolution: \(warpScales)")
let settledReveal = bitmap { movingReveal.draw($0, corners: revealCorners(12), scale: 1) }
check(movingReveal.warpScale == 1, "Still Picture Reveal warp not back at full resolution")
let freshReveal = scratchedReveal()
check(settledReveal == bitmap { freshReveal.draw($0, corners: revealCorners(12), scale: 1) },
      "Picture Reveal after motion differs from a fresh full-resolution render")
_ = bitmap { movingReveal.draw($0, corners: revealCorners(40), scale: 1) }
movingReveal.reset()
check(movingReveal.warpScale == nil, "Reset kept the Picture Reveal warp scale")
for k in 0..<2 { _ = bitmap { movingReveal.draw($0, corners: revealCorners(CGFloat(k) * 4), scale: 1) } }
check(movingReveal.warpScale == 1, "Picture Reveal motion carried across reset()")

// A window composites the scratched-through photo flat, in court space, and
// maps it onto the court with a layer transform whose corners are the court's
// (the same projective mapping as Core Image's perspective warp).
func revealAlpha(_ image: CGImage, x: Int, y: Int) -> UInt8 {
    guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let data = ctx.data else { return 0 }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let bytes = data.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * image.height)
    return bytes[(image.height - 1 - y) * ctx.bytesPerRow + x * 4 + 3]   // y counts up from the bottom
}
let revealLayers = scratchedReveal().layerImages()
check(revealLayers.map { $0.id } == ["reveal"], "Picture Reveal layers: \(revealLayers.map { $0.id })")
if let masked = revealLayers.first?.image {
    check(masked.width == PictureReveal.photoSize.width && masked.height == PictureReveal.photoSize.height,
          "Masked Picture Reveal photo is not court-space sized")
    // The stripe crosses the middle of the court (z 0.5); the far end is covered.
    check(revealAlpha(masked, x: 320, y: 704) > 200 && revealAlpha(masked, x: 320, y: 1337) == 0,
          "Masked Picture Reveal photo is not opaque only where scratched")
}
let courtQuad = [CGPoint(x: 512, y: 300), CGPoint(x: 3300, y: 310), CGPoint(x: 2600, y: 1520),
                 CGPoint(x: 1200, y: 1490)]
if let t = RenderCache.quadTransform(size: CGSize(width: 640, height: 1408), to: courtQuad) {
    let mapped = [CGPoint.zero, CGPoint(x: 640, y: 0), CGPoint(x: 640, y: 1408), CGPoint(x: 0, y: 1408)]
        .map { RenderCache.apply(t, to: $0) }
    check(zip(mapped, courtQuad).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 1e-6 },
          "Layer transform does not map the photo's corners onto the court's: \(mapped)")
} else {
    check(false, "No layer transform for a court quad")
}

func revealRender(_ picture: CGImage) -> Data {
    let view = artView(.pictureReveal)
    view.previewPicture = picture
    for n in 0..<1200 { view.step(now: 90 + Double(n) / 60, dt: 1 / 60) }
    return render(view)
}
check(revealRender(red) != revealRender(blue), "Picture Reveal does not show the hidden picture")

for preset in AppearancePreset.allCases {
    for size in [NSSize(width: 320, height: 180), NSSize(width: 1280, height: 720),
                 NSSize(width: 1080, height: 1920)] {
        let view = PickleballScreensaverView(frame: NSRect(origin: .zero, size: size), isPreview: true)!
        view.ambientEnabled = false
        view.previewDate = Date(timeIntervalSince1970: 1_791_014_400)
        view.applyAppearance(preset)
        view.reseed(42)
        for n in 0..<600 { view.step(now: 55 + Double(n) / 60, dt: 1 / 60) }
        for motion in CourtMotion.allCases {
            view.courtMotion = motion
            for yaw in [0, 90, 180, 270] {
                view.previewYaw = CGFloat(yaw) * .pi / 180
                view.step(now: 65, dt: 0)
                let data = bitmap(width: Int(size.width), height: Int(size.height)) { ctx in
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                    view.draw(view.bounds)
                    NSGraphicsContext.current = nil
                }
                check(!data.isEmpty, "Appearance render failed")
            }
        }
    }
}

// The adaptive render scale starts at full resolution, steps down only after
// sustained slow frames, never below 1080 rows, and comes back when fast.
var governor = FrameGovernor()
check(FrameGovernor.deepestLevel(pixelRows: 1080) == 0, "A 1080p scene may not drop resolution")
check(FrameGovernor.levels[FrameGovernor.deepestLevel(pixelRows: 2160)] == 0.5,
      "A 4K scene should be allowed to halve its resolution")
var clock = 0.0
var changes = 0
for _ in 0..<600 {   // 10 s of 30 ms frames at 4K
    governor.record(drawMs: 30)
    if governor.tick(now: clock, pixelRows: 2160) { changes += 1 }
    clock += 0.030
}
check(governor.level > 0 && changes <= 4, "Slow frames did not lower the render scale gradually")
let lowered = governor.level
for _ in 0..<1200 {  // 20 s of fast 60 fps frames
    governor.record(drawMs: 2)
    _ = governor.tick(now: clock, pixelRows: 2160)
    clock += 1.0 / 60
}
check(governor.level < lowered, "Fast frames did not restore the render scale")
var steady = FrameGovernor()
for _ in 0..<600 {   // 10 s of 12 ms draws that still make every 60 fps frame
    steady.record(drawMs: 12)
    _ = steady.tick(now: clock, pixelRows: 2160)
    clock += 1.0 / 60
}
check(steady.level == 0, "A Mac holding 60 fps lost full resolution")
var pinned = FrameGovernor()
pinned.pinnedFull = true
for _ in 0..<600 {
    pinned.record(drawMs: 40)
    _ = pinned.tick(now: clock, pixelRows: 2160)
    clock += 0.040
}
check(pinned.level == 0, "Full resolution setting did not pin the render scale")

// In a window the saver composites Core Animation layers; the layer tree must
// look like the single-context drawing (same orientation, same content).
do {
    let flat = artView(.classic)
    let layered = artView(.classic)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = layered
    check(layered.layerMode, "A view in a window did not switch to layer composition")
    for n in 0..<240 {
        flat.step(now: 90 + Double(n) / 60, dt: 1 / 60)
        layered.step(now: 90 + Double(n) / 60, dt: 1 / 60)
    }
    func displayAll(_ layer: CALayer) {
        layer.layoutIfNeeded()
        layer.displayIfNeeded()
        layer.sublayers?.forEach(displayAll)
    }
    let flatPixels = render(flat)
    let layeredPixels = bitmap { ctx in
        guard let root = layered.layer else { return }
        displayAll(root)
        root.render(in: ctx)
    }
    var total = 0
    for (a, b) in zip(flatPixels, layeredPixels) { total += abs(Int(a) - Int(b)) }
    let meanDiff = Double(total) / Double(max(1, flatPixels.count))
    check(meanDiff < 8, "Layer composition differs from the flat drawing (mean difference \(meanDiff))")
    window.contentView = nil
}

if !failures.isEmpty {
    for failure in failures { fputs("FAIL: \(failure)\n", stderr) }
    exit(1)
}
print("All artwork regression checks passed")
