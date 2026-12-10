// Offscreen preview harness: drives the screensaver with a synthetic clock and
// writes numbered PNG frames, so animation changes can be reviewed without
// installing the saver. Not part of the `make` build. Build and run from the
// repo root (asset loading falls back to paths relative to the CWD):
//
//   swiftc -sdk "$(xcrun --show-sdk-path)" -target "$(uname -m)-apple-macos14.0" \
//     -framework Cocoa -framework ScreenSaver \
//     PickleballScreensaver/*.swift scripts/preview/main.swift -o /tmp/pbpreview
//   /tmp/pbpreview /tmp/frames [seconds] [startClock] [flags]
//
// startClock sets the synthetic wall clock (seconds): the turntable spin fires
// at each minute boundary, so 55 shows a spin 5 s in, 90 keeps short runs flat.
// Flags:
//   --seed=N       deterministic simulation (replays the same rallies every run)
//   --stats        print per-shot log lines and end-of-run aggregates
//   --sim-only     run the simulation without rendering (fast; for distributions)
//   --singles / --doubles        force the game format
//   --profile=casual|dink-battle|fast-hands|power-game
//   --appearance=NAME  classic|blacklight|living-court|ink-and-paper|rally-painting|sun-faded-rec-league|saturday-broadcast|picture-reveal|
//                      valentines|halloween|christmas|fourth-of-july|holiday-auto
//   --rotation=classic,blacklight  rotate selected appearances; --rotation-minutes=N
//   --prepare-async  prepare a new appearance off the main thread and switch once it is
//                  ready, as a window does (frames then depend on thread timing; for benches)
//   --date=YYYY-MM-DD  synthetic calendar date (UTC) for the clock, daily drill and Holiday Auto
//   --weather=CODE [--day|--night] [--local-time=HH:MM]  synthetic ambience
//   --widgets[=METRO]  show the weather and tournament cards with fixed sample data
//                  (no network) for a tracked metro, default Dallas
//   --blacklight / --classic     legacy appearance overrides
//   --picture=PATH image hidden under the Picture Reveal court (default: bundled background.png)
//   --force-drop / --force-drive every third shot is a drop / drive
//   --force-speedup / --force-lob / --lefty   force those behaviors
//   --no-runaround time-rich backhands are never run around for a forehand
//   --clean        rallies end on winners only (no scripted errors)
//   --size=WxH     render at a different size (default 1280x720)
//   --motion=slow|standard|still  override saved court motion
//   --yaw=N        hold the camera at N degrees for an occlusion snapshot
//   --frame=N      write only the Nth sampled frame
//   --sample-every=N  write every Nth simulation step (default every 2 at 60 fps)
//   --fps=N        simulation/display cadence (default 60; engine stays at 120 Hz)
//   --bench        time step() and draw() for every display step (no PNGs written) and
//                  print mean / p95 / max milliseconds; use --size=3840x2160 for a 4K TV.
//                  The first frame builds every cache: it is reported as "cold" and left
//                  out of the mean, p95 and max. "window" is the CPU a window spends per
//                  frame (sky + scene + overlay keys); "comp" is the background and
//                  overlay blits, which a window leaves to Core Animation.
//   --bench-all    the same for every appearance (Holiday Auto excluded), one row each
//   --bench-layers draw like the window path: sky, floor art and scene each into their own
//                  cleared bitmap, the sky and floor skipped while their layers would be
//                  hidden, nothing composited (background, court, lines, sprites, overlays)
//   --bench-spans  also print the mean milliseconds of each timed region of the frame
//   --bench-warmup=SECONDS  run the simulation (no drawing) this long before timing,
//                  e.g. 120 to bench a long Rally Painting game
//   --ghosts       keep the ambient wallpaper ghosts in a seeded run (random spawns)
//   --reduce-motion / --no-reduce-motion  force macOS Reduce motion on or off (it stops
//                  the spin, lob zooms, animated skies and ghosts); a bench runs with it
//                  off unless --reduce-motion, other runs follow the machine's setting
//   --bench-fills  time one full-bitmap translucent fill several ways (color spaces,
//                  stretched, unscaled, offset and tiled images; RGBA and BGRA bitmaps)
//                  and many small shapes as one path or one path each, to show which
//                  CoreGraphics paths are fast, then exit
//   --render-scale=N  bench only: draw into a bitmap N times the view size (0.25–4),
//                  e.g. 2 for a Retina backing store or 0.5 for a reduced-resolution pass
import AppKit

let args = CommandLine.arguments
func usageError(_ message: String) -> Never {
    fputs("preview: \(message)\n", stderr)
    exit(2)
}
func flagValue(_ name: String) -> String? {
    args.first(where: { $0.hasPrefix("--\(name)=") }).map { String($0.dropFirst(name.count + 3)) }
}
func positiveInt(_ name: String, fallback: Int) -> Int {
    guard let value = flagValue(name) else { return fallback }
    guard let number = Int(value), number > 0 else { fatalError("bad --\(name)=\(value)") }
    return number
}
let positional = args.dropFirst().filter { !$0.hasPrefix("--") }
let outDir = positional.count > 0 ? positional[positional.startIndex] : "/tmp/pbpreview-frames"
let seconds = positional.count > 1 ? Double(positional[positional.index(positional.startIndex, offsetBy: 1)]) ?? 10 : 10
let startClock = positional.count > 2 ? Double(positional[positional.index(positional.startIndex, offsetBy: 2)]) ?? 90 : 90
guard seconds.isFinite, seconds > 0, startClock.isFinite, startClock >= 0 else {
    fatalError("seconds must be positive and startClock must be nonnegative")
}
let simOnly = args.contains("--sim-only")
let benchAll = args.contains("--bench-all")
let bench = benchAll || args.contains("--bench")
// Frames written to disk must repeat exactly, so Rally Painting rebuilds its
// stroke bitmap in line; a bench times the render thread as the saver runs it.
ArtEffects.bakesInBackground = bench
let benchLayers = args.contains("--bench-layers")
let benchSpans = args.contains("--bench-spans")
var benchWarmup: Double = 0
if let value = flagValue("bench-warmup") {
    guard let warmup = Double(value), warmup.isFinite, warmup >= 0 else {
        usageError("--bench-warmup must be a nonnegative number of seconds")
    }
    benchWarmup = warmup
}
var renderScale: CGFloat = 1
if let value = flagValue("render-scale") {
    guard let scale = Double(value), scale.isFinite, (0.25...4).contains(scale) else {
        usageError("--render-scale must be between 0.25 and 4")
    }
    renderScale = CGFloat(scale)
}
let wantStats = args.contains("--stats")
let fps = positiveInt("fps", fallback: 60)
guard (4...240).contains(fps) else { fatalError("--fps must be between 4 and 240") }
guard let frames = Int(exactly: (seconds * Double(fps)).rounded(.towardZero)), frames > 0 else {
    usageError("duration must contain at least one display step and fit an integer step count")
}
let sampleEvery = positiveInt("sample-every", fallback: max(1, fps / 30))
let size = (flagValue("size") ?? "1280x720").split(separator: "x")
guard size.count == 2, let width = Int(size[0]), let height = Int(size[1]), width > 0, height > 0 else {
    fatalError("--size must be positive WIDTHxHEIGHT")
}
var selectedFrame: Int?
if let value = flagValue("frame") {
    guard let frame = Int(value), frame >= 0, frame <= (frames - 1) / sampleEvery else {
        usageError("--frame must identify a sampled frame within the requested duration")
    }
    selectedFrame = frame
}

let outURL = URL(fileURLWithPath: outDir, isDirectory: true)
if !simOnly && !bench {
    do {
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
    } catch {
        fatalError("cannot create output directory \(outURL.path): \(error.localizedDescription)")
    }
}

guard let view = PickleballScreensaverView(frame: NSRect(x: 0, y: 0, width: width, height: height),
                                           isPreview: true) else {
    fatalError("failed to create PickleballScreensaverView")
}
if let value = flagValue("profile") {
    guard let profile = MatchProfile(rawValue: value) else { usageError("unknown --profile=\(value)") }
    view.setMatchProfile(profile)
}
if args.contains("--force-drop")  { view.thirdDriveFrac = 0.0 }
if args.contains("--force-drive") { view.thirdDriveFrac = 1.0 }
if args.contains("--clean")       { view.endingErrorFrac = 0.0 }
if args.contains("--singles")       { view.setFormat(.singles) }
if args.contains("--doubles")       { view.setFormat(.doubles) }
if args.contains("--lefty")         { view.leftyProb = 1.0 }
if args.contains("--force-speedup") { view.speedupProbPerDink = 1.0 }
if args.contains("--force-lob")     { view.lobProb = 1.0 }
if args.contains("--no-runaround")  { view.runAroundProb = 0.0 }
if args.contains("--blacklight") {
    view.applyAppearance(.blacklight)
    view.clearAppearanceRotation()
}
if args.contains("--classic") {
    view.applyAppearance(.classic)
    view.clearAppearanceRotation()
}
if let value = flagValue("appearance") {
    guard let preset = AppearancePreset(rawValue: value) else { usageError("unknown --appearance=\(value)") }
    view.applyAppearance(preset)
    view.clearAppearanceRotation()
}
if let value = flagValue("rotation") {
    let presets = value.split(separator: ",").map(String.init).compactMap(AppearancePreset.init(rawValue:))
    guard !presets.isEmpty, presets.count == value.split(separator: ",").count else {
        usageError("unknown appearance in --rotation=\(value)")
    }
    let minutes = flagValue("rotation-minutes").flatMap(Int.init) ?? 1
    guard minutes > 0 else { usageError("--rotation-minutes must be positive") }
    view.setAppearanceRotation(presets, intervalMinutes: minutes, startingAt: startClock)
}
view.preparesAppearanceAsync = args.contains("--prepare-async")
// The synthetic date: seeded runs default to a fixed day so screenshots repeat
var dateBase: TimeInterval?
if let value = flagValue("date") {
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = TimeZone(secondsFromGMT: 0)
    parser.dateFormat = "yyyy-MM-dd"
    guard let day = parser.date(from: value) else { usageError("bad --date=\(value) (want YYYY-MM-DD)") }
    dateBase = day.timeIntervalSince1970
    view.previewDate = day
}
if let value = flagValue("picture") {
    guard let image = NSImage(contentsOfFile: value)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        usageError("cannot load --picture=\(value)")
    }
    view.previewPicture = image
}
if let value = flagValue("motion") {
    guard let motion = CourtMotion(rawValue: value) else { fatalError("bad --motion=\(value)") }
    view.courtMotion = motion
}
if let value = flagValue("yaw") {
    guard let yaw = Double(value), yaw.isFinite else { fatalError("bad --yaw=\(value)") }
    view.previewYaw = CGFloat(yaw) * .pi / 180
}
if let value = flagValue("weather") {
    guard let code = Int(value) else { usageError("bad --weather=\(value)") }
    var minute: Int?
    if let time = flagValue("local-time") {
        let parts = time.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let mins = Int(parts[1]),
              (0..<24).contains(hour), (0..<60).contains(mins) else {
            usageError("--local-time must be HH:MM")
        }
        minute = hour * 60 + mins
    }
    let isDay = args.contains("--day") ? true : args.contains("--night") ? false : nil
    view.setPreviewWeather(code: code, isDay: isDay, localMinute: minute)
}

// Aggregates accumulated from the engine's stats lines
var rallyLengths: [Int] = []
var strokes = (fh: 0, bh: 0)
var endings: [String: Int] = [:]
var dinks = (cross: 0, total: 0)
if wantStats {
    view.simStats = { line in
        print(line)
        let fields = line.split(separator: " ")
        func value(_ key: String) -> String? {
            fields.first(where: { $0.hasPrefix(key + "=") }).map { String($0.dropFirst(key.count + 1)) }
        }
        if line.hasPrefix("rally ") {
            if let n = value("shots").flatMap({ Int($0) }) { rallyLengths.append(n) }
            if let e = value("ending") { endings[e, default: 0] += 1 }
        }
        if line.hasPrefix("shot ") {
            if line.contains(" stance=FH") { strokes.fh += 1 }
            if line.contains(" stance=BH") { strokes.bh += 1 }
            if value("type") == "dink" {
                dinks.total += 1
                if value("cross") == "1" { dinks.cross += 1 }
            }
        }
    }
}

// Seed AFTER the tunables and sink are wired so the whole run is deterministic.
// Flags that change per-player rolls (--lefty) need a reseed to take effect
// immediately, so an unseeded run still gets a fresh (entropy) reseed.
var seeded = false
var seedValue: UInt64 = 42
for a in args where a.hasPrefix("--seed=") {
    guard let s = UInt64(a.dropFirst("--seed=".count)) else { fatalError("bad \(a)") }
    view.reseed(s)
    seedValue = s
    seeded = true
}
if !seeded && args.contains("--lefty") {
    view.reseed(UInt64.random(in: .min ... .max))
}
// Reduce motion turns off the minute spin, lob zooms, the animated skies and
// the ghosts. A benchmark measures them whatever the machine's setting (CI
// runners have it on); --reduce-motion / --no-reduce-motion force either way.
if args.contains("--reduce-motion") {
    view.reduceMotionOverride = true
} else if args.contains("--no-reduce-motion") || bench {
    view.reduceMotionOverride = false
}
if seeded { view.ambientEnabled = false }
// Seeded runs leave the ambient ghosts out; --ghosts keeps them (their spawns are not seeded).
if args.contains("--ghosts") { view.ambientEnabled = true }
if seeded && dateBase == nil { dateBase = 1_791_014_400 }
if args.contains("--widgets") || flagValue("widgets") != nil {
    let name = flagValue("widgets") ?? "Dallas"
    guard let metro = TournamentMetros.all.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
        usageError("unknown --widgets=\(name); use a tracked metro such as Dallas or Denver")
    }
    let start = dateBase.map { Date(timeIntervalSince1970: $0 + startClock) } ?? Date()
    view.setPreviewWidgets(metro: metro, date: start)
}

// Fill microbenchmark: the same translucent full-bitmap fill through each color
// path, to see which ones CoreGraphics converts per pixel.
if args.contains("--bench-fills") {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let rgba = CGImageAlphaInfo.premultipliedLast.rawValue
    let bgra = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    func bitmap(_ w: Int, _ h: Int, _ info: UInt32) -> CGContext {
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space, bitmapInfo: info) else {
            fatalError("failed to create bitmap context")
        }
        return ctx
    }
    let rect = CGRect(x: 0, y: 0, width: width, height: height)
    let generic = CGColor(red: 0.4, green: 1, blue: 0.45, alpha: 0.1)
    let converted = generic.converted(to: space, intent: .defaultIntent, options: nil) ?? generic
    let srgb = CGColor(srgbRed: 0.4, green: 1, blue: 0.45, alpha: 0.1)
    let opaque = CGColor(srgbRed: 0.4, green: 1, blue: 0.45, alpha: 1)
    // Translucent images in each byte order: 1x1 (stretched), full size, and a
    // 256-pixel-wide tile.
    func image(_ w: Int, _ h: Int, _ info: UInt32) -> CGImage {
        let ctx = bitmap(w, h, info)
        ctx.setFillColor(srgb)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }
    func time(_ label: String, _ body: () -> Void) -> String {
        body()   // warm up
        let runs = 10
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<runs { body() }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 / Double(runs)
        return "\(label) \(String(format: "%.2f", ms))"
    }
    for (name, info) in [("rgba", rgba), ("bgra", bgra)] {
        let ctx = bitmap(width, height, info)
        let pixel = image(1, 1, info), full = image(width, height, info), tile = image(256, height, info)
        func drawImage(_ img: CGImage, in r: CGRect, alpha: CGFloat = 1,
                       quality: CGInterpolationQuality = .default) {
            ctx.saveGState()
            ctx.interpolationQuality = quality
            ctx.setAlpha(alpha)
            ctx.draw(img, in: r)
            ctx.restoreGState()
        }
        let results = [
            time("generic-cgcolor") { ctx.setFillColor(generic); ctx.fill(rect) },
            time("setFillColor-rgb") { ctx.setFillColor(red: 0.4, green: 1, blue: 0.45, alpha: 0.1); ctx.fill(rect) },
            time("converted-srgb") { ctx.setFillColor(converted); ctx.fill(rect) },
            time("srgb-cgcolor") { ctx.setFillColor(srgb); ctx.fill(rect) },
            time("opaque-srgb") { ctx.setFillColor(opaque); ctx.fill(rect) },
            time("stretched-image") { drawImage(pixel, in: rect) },
            time("stretched-image-none") { drawImage(pixel, in: rect, quality: .none) },
            time("unscaled-image") { drawImage(full, in: rect) },
            time("unscaled-image-alpha") { drawImage(full, in: rect, alpha: 0.5) },
            time("unscaled-image-halfpx") { drawImage(full, in: rect.offsetBy(dx: 0.5, dy: 0.5)) },
            time("unscaled-image-halfpx-none") {
                drawImage(full, in: rect.offsetBy(dx: 0.5, dy: 0.5), quality: .none)
            },
            time("tiled-256") {
                var x = 0
                while x < width {
                    drawImage(tile, in: CGRect(x: x, y: 0, width: 256, height: height))
                    x += 256
                }
            },
        ]
        print("fills \(width)x\(height) \(name) ms: " + results.joined(separator: ", "))
    }
    // Many small disjoint shapes: one path holding all of them (one draw call,
    // but its bounding box spans much of the screen) against one path each.
    // Shaped like the rain streaks and a big Fourth of July burst.
    let ctx = bitmap(width, height, rgba)
    let h = CGFloat(height), w = CGFloat(width)
    let rain: [(CGPoint, CGPoint)] = (0..<22).map { i in
        let x = CGFloat(i * 73 % 101) / 101 * w, y = h * (0.40 + 0.55 * CGFloat(i * 37 % 89) / 89)
        return (CGPoint(x: x, y: y), CGPoint(x: x - 7, y: y - h * 0.045))
    }
    let center = CGPoint(x: w * 0.66, y: h * 0.78), radius = h * 0.24
    let sparks: [(CGPoint, CGPoint)] = (0..<40).map { s in
        let a = CGFloat(s) / 40 * .pi * 2
        return (CGPoint(x: center.x + cos(a) * radius * 0.72, y: center.y + sin(a) * radius * 0.72),
                CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius))
    }
    let tipR = h * 0.005
    func strokeSegments(_ segments: [(CGPoint, CGPoint)], width lw: CGFloat, together: Bool) {
        ctx.setStrokeColor(srgb)
        ctx.setLineWidth(lw)
        ctx.setLineCap(.round)
        for (a, b) in segments {
            ctx.move(to: a)
            ctx.addLine(to: b)
            if !together { ctx.strokePath() }
        }
        if together { ctx.strokePath() }
    }
    func fillTips(together: Bool) {
        ctx.setFillColor(srgb)
        for (_, tip) in sparks {
            ctx.addEllipse(in: CGRect(x: tip.x - tipR, y: tip.y - tipR, width: tipR * 2, height: tipR * 2))
            if !together { ctx.fillPath() }
        }
        if together { ctx.fillPath() }
    }
    let paths = [
        time("rain-one-path") { strokeSegments(rain, width: max(1, h / 1000), together: true) },
        time("rain-each") { strokeSegments(rain, width: max(1, h / 1000), together: false) },
        time("sparks-one-path") { strokeSegments(sparks, width: h * 0.0045, together: true) },
        time("sparks-each") { strokeSegments(sparks, width: h * 0.0045, together: false) },
        time("tips-one-path") { fillTips(together: true) },
        time("tips-each") { fillTips(together: false) },
    ]
    print("paths \(width)x\(height) rgba ms: " + paths.joined(separator: ", "))
    exit(0)
}

// Benchmark: time the simulation step and the full-frame draw separately.
// The bitmaps are reused so allocation doesn't count against the draw.
if bench {
    guard frames > 1 else { usageError("--bench needs at least two display steps") }
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let pxW = Int((CGFloat(width) * renderScale).rounded()), pxH = Int((CGFloat(height) * renderScale).rounded())
    func bitmap() -> CGContext {
        guard let ctx = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            fatalError("failed to create bitmap context")
        }
        ctx.scaleBy(x: renderScale, y: renderScale)
        return ctx
    }
    let ctx = bitmap()
    // The window path's sky, floor and scene layers: separate transparent backing stores.
    let layerContexts: (sky: CGContext, scene: CGContext, floor: CGContext)? =
        benchLayers ? (bitmap(), bitmap(), bitmap()) : nil
    func ms(_ ns: UInt64) -> Double { Double(ns) / 1_000_000 }
    func stats(_ values: [Double]) -> (mean: Double, p95: Double, max: Double) {
        let sorted = values.sorted()
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        return (values.reduce(0, +) / Double(values.count), p95, sorted.last ?? 0)
    }
    let presets: [AppearancePreset?] = benchAll
        ? AppearancePreset.allCases.filter { $0 != .holidayAuto } : [nil]
    let warmupSteps = Int((benchWarmup * Double(fps)).rounded())
    let warmupNote = benchWarmup > 0 ? " after \(benchWarmup) s of play" : ""
    // Reduce motion freezes the sky and removes the ambient ghosts, so say
    // when the machine running the bench has it on.
    let modeNote = (benchLayers ? ", layer passes" : ", one context")
        + ((view.reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
           ? ", Reduce motion on" : "")
    print("bench \(width)x\(height) @\(renderScale)x (\(pxW)x\(pxH) px), \(frames - 1) frames from clock \(startClock + benchWarmup)\(warmupNote)\(modeNote)")
    func pad(_ text: String, _ n: Int) -> String {
        text.count >= n ? text : text + String(repeating: " ", count: n - text.count)
    }
    let header = "   draw ms       p95       max    cold   step ms     fps |  window   comp |   base    sky  scene   keys  overlay"
    print(pad("appearance", 22) + header)
    RenderProfiler.enabled = benchSpans
    // A --force-lob bench warms up until a lob is struck, so timing starts with
    // the lob zoom, and reports how many lobs fell in the timed frames.
    let countLobs = args.contains("--force-lob")
    let priorSink = view.simStats
    var lobs = 0
    if countLobs {
        view.simStats = { line in
            priorSink?(line)
            if line.hasPrefix("shot ") && line.contains(" type=lob ") { lobs += 1 }
        }
    }
    for preset in presets {
        if let preset {
            view.applyAppearance(preset)
            view.clearAppearanceRotation()
            view.reseed(seedValue)
            view.resetCamera()
        }
        var clock = startClock
        func warmStep() {
            clock += 1.0 / Double(fps)
            if let dateBase { view.previewDate = Date(timeIntervalSince1970: dateBase + clock) }
            view.step(now: clock, dt: 1 / CGFloat(fps))
        }
        for _ in 0..<warmupSteps { warmStep() }
        lobs = 0
        var lobWait = 0
        while countLobs && lobs == 0 && lobWait < 120 * fps {
            warmStep()
            lobWait += 1
        }
        let lobNote = countLobs
            ? (lobs > 0 ? "timing began at a lob, \(String(format: "%.1f", Double(lobWait) / Double(fps))) s after the warm-up"
                        : "no lob within 120 s of the warm-up")
            : ""
        lobs = 0
        var drawTimes: [Double] = [], stepTimes: [Double] = []
        drawTimes.reserveCapacity(frames); stepTimes.reserveCapacity(frames)
        var passTotals = [Double](repeating: 0, count: 5)
        var coldSpans: [UInt64] = []
        // Appearance switches in the timed frames (a rotation): the frame that
        // switched and what it cost.
        var shownPreset = view.appearancePreset
        var switches: [String] = []
        func line(_ totals: [UInt64], per divisor: Double, floor: Double) -> String {
            let spans = RenderSpan.allCases
                .map { (label: $0.label, value: ms(totals[$0.rawValue]) / divisor) }
                .filter { $0.value >= floor }
                .sorted { $0.value > $1.value }
                .map { "\($0.label) \(String(format: "%.2f", $0.value))" }
            return spans.isEmpty ? "none" : spans.joined(separator: ", ")
        }
        for frame in 0..<frames {
            clock += 1.0 / Double(fps)
            if let dateBase { view.previewDate = Date(timeIntervalSince1970: dateBase + clock) }
            // The first frame builds the caches; time it, but keep it out of the
            // steady-state figures and spans.
            if frame == 0 { RenderProfiler.reset() }
            if frame == 1 {
                coldSpans = RenderProfiler.totalNs
                RenderProfiler.reset()
            }
            // Spans before this frame, to split a switch frame's cost.
            let spansBefore = benchSpans && frame > 0 ? RenderProfiler.totalNs : []
            let t0 = DispatchTime.now().uptimeNanoseconds
            view.step(now: clock, dt: 1 / CGFloat(fps))
            let t1 = DispatchTime.now().uptimeNanoseconds
            if let layerContexts {
                view.drawLayerPasses(sky: layerContexts.sky, scene: layerContexts.scene,
                                     floor: layerContexts.floor)
            } else {
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                view.draw(view.bounds)
                NSGraphicsContext.current = nil
            }
            let t2 = DispatchTime.now().uptimeNanoseconds
            stepTimes.append(ms(t1 - t0)); drawTimes.append(ms(t2 - t1))
            if view.appearancePreset != shownPreset {
                shownPreset = view.appearancePreset
                switches.append(String(format: "%@ at frame %d: step %.1f ms, draw %.1f ms",
                                       shownPreset.rawValue, frame, ms(t1 - t0), ms(t2 - t1)))
                if !spansBefore.isEmpty {
                    let after = RenderProfiler.totalNs
                    let delta = zip(after, spansBefore).map { $0 &- $1 }
                    switches.append("  its spans: " + line(delta, per: 1, floor: 0.5))
                }
                // Where the draw went by pass, so time outside every span is
                // still placed (keys includes building the composited sprites).
                let passes = view.lastPassMs
                switches.append(String(format: "  its passes: base %.2f, sky %.2f, scene %.2f, keys %.2f, overlay %.2f",
                                       passes[0], passes[1], passes[2], passes[3], passes[4]))
            }
            if frame > 0 {
                for (i, v) in view.lastPassMs.enumerated() { passTotals[i] += v }
            }
        }
        let steady = Double(frames - 1)
        let d = stats(Array(drawTimes.dropFirst())), st = stats(Array(stepTimes.dropFirst()))
        let name = (preset ?? view.appearancePreset).rawValue
        let p: [Double] = passTotals.map { $0 / steady }
        let fpsEstimate: Double = 1000 / max(0.001, d.mean + st.mean)
        let windowMs: Double = p[1] + p[2] + p[3]
        let compositeMs: Double = p[0] + p[4]
        let row = String(format: " %9.2f %9.2f %9.2f %7.0f %9.3f %7.0f | %7.2f %6.2f | %6.2f %6.2f %6.2f %6.2f %8.2f",
                         d.mean, d.p95, d.max, drawTimes[0], st.mean, fpsEstimate,
                         windowMs, compositeMs, p[0], p[1], p[2], p[3], p[4])
        print(pad(name, 22) + row)
        if countLobs { print("    lobs: \(lobs) in the timed frames; \(lobNote)") }
        for note in switches { print(note.hasPrefix(" ") ? "    " + note : "    switched to " + note) }
        if benchSpans {
            print("    spans: " + line(RenderProfiler.totalNs, per: steady, floor: 0.005))
            // The first frame builds every cache: where its time went
            if !coldSpans.isEmpty { print("    cold spans: " + line(coldSpans, per: 1, floor: 1)) }
        }
    }
    view.simStats = priorSink
    exit(0)
}

var now = startClock
var written = 0
let space = CGColorSpace(name: CGColorSpace.sRGB)!
for i in 0..<frames {
    now += 1.0 / Double(fps)
    if let dateBase { view.previewDate = Date(timeIntervalSince1970: dateBase + now) }
    view.step(now: now, dt: 1 / CGFloat(fps))
    guard !simOnly, i % sampleEvery == 0,
          selectedFrame == nil || selectedFrame == i / sampleEvery else { continue }
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                              bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("failed to create bitmap context")
    }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    view.draw(view.bounds)
    NSGraphicsContext.current = nil
    guard let img = ctx.makeImage(),
          let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else {
        fatalError("failed to encode frame \(i)")
    }
    let frameURL = outURL.appendingPathComponent(String(format: "frame_%05d.png", i / sampleEvery))
    do {
        try png.write(to: frameURL)
    } catch {
        fatalError("cannot write \(frameURL.path): \(error.localizedDescription)")
    }
    written += 1
}

if wantStats, !rallyLengths.isEmpty {
    let total = rallyLengths.count
    let mid = rallyLengths.reduce(0) { $0 + ($1 >= 3 && $1 <= 10 ? 1 : 0) }
    let strokesTotal = strokes.fh + strokes.bh
    let bhFrac = strokesTotal > 0 ? Double(strokes.bh) / Double(strokesTotal) : 0
    let endingStr = endings.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    let dinkCross = dinks.total > 0 ? String(format: "%.0f%%", 100 * Double(dinks.cross) / Double(dinks.total)) : "n/a"
    print("summary rallies=\(total) shots-min=\(rallyLengths.min()!) shots-max=\(rallyLengths.max()!) " +
          "shots-3to10=\(String(format: "%.0f%%", 100 * Double(mid) / Double(total))) " +
          "backhands=\(String(format: "%.0f%%", 100 * bhFrac)) (\(strokes.bh)/\(strokesTotal)) " +
          "dink-cross=\(dinkCross) (\(dinks.cross)/\(dinks.total)) endings: \(endingStr)")
}
if simOnly {
    print("simulated \(seconds) s (\(frames) steps), no frames written")
} else {
    print("wrote \(written) frames to \(outDir)")
}
