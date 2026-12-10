import AppKit

// MARK: - Holiday appearances
// Love Match, Haunted Court, Candy Cane Classic and Star-Spangled Smash share
// one effects layer: sky decor behind the court, court decals, net
// decorations, floor bursts at live impacts, and a costume for the ball and
// its trail (the paddle costumes live in HolidayCostumes). Like ArtEffects it
// only reads the engine's ordered frame events, and all of its randomness
// comes from its own seeded generator, so every holiday plays exactly the
// same rallies as Classic.

enum Holiday: String, CaseIterable {
    case valentines, halloween, christmas, fourthOfJuly

    /// Scoreboard names for Team A (near) and Team B (far).
    var teamNames: (a: String, b: String) {
        switch self {
        case .valentines: return ("CUPIDS", "SWEETHEARTS")
        case .halloween: return ("GHOULS", "GOBLINS")
        case .christmas: return ("ELVES", "REINDEER")
        case .fourthOfJuly: return ("STARS", "STRIPES")
        }
    }
}

/// SplitMix64: deterministic decor randomness, independent of the rally RNG.
struct HolidayRNG {
    private(set) var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> CGFloat { CGFloat(next() >> 11) / CGFloat(UInt64(1) << 53) }
    mutating func range(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat { lo + (hi - lo) * unit() }
}

/// Stable value in 0..<1 per index, for decor that must hold still between frames.
func holidayHash(_ i: Int, _ salt: Int) -> CGFloat {
    var rng = HolidayRNG(seed: UInt64(truncatingIfNeeded: i &* 7919 &+ salt &* 104_729 &+ 17))
    return rng.unit()
}

struct SkyParticle {
    var x: CGFloat, y: CGFloat       // fractions of the view (y up)
    var vx: CGFloat, vy: CGFloat     // fractions per second
    var size: CGFloat                // fraction of the view height
    var phase: CGFloat
    var tint: Int
}

struct Firework {
    let x: CGFloat
    let burstY: CGFloat
    let fuse: CGFloat                // seconds rising before the burst
    let radius: CGFloat              // fraction of the view height
    let tint: Int
    let sparks: Int
    var age: CGFloat = 0

    static let bloom: CGFloat = 1.8
    var finished: Bool { age >= fuse + Self.bloom }
}

struct HolidayBurst {
    let position: Vec3
    let facing: CGFloat
    let bounce: Bool
    let spin: CGFloat
    var age: CGFloat = 0
}

struct HolidayTrailPoint {
    let point: CGPoint
    let radius: CGFloat
    let frac: CGFloat
    let index: Int
}

final class HolidayEffects {
    static let maxSky = 48
    static let maxFireworks = 8
    static let maxBursts = 24
    static let burstDuration: CGFloat = 1.4
    private static let seed: UInt64 = 0x5011_DA75

    private(set) var sky: [SkyParticle] = []
    private(set) var fireworks: [Firework] = []
    private(set) var bursts: [HolidayBurst] = []
    private(set) var time: CGFloat = 0
    private var rng = HolidayRNG(seed: HolidayEffects.seed)
    private var lastFrame: Int?
    private var lastLive: Bool?
    private var fireworkTimer: CGFloat = 0.4
    private var skyHoliday: Holiday?

    func reset() {
        sky.removeAll()
        fireworks.removeAll()
        bursts.removeAll()
        time = 0
        rng = HolidayRNG(seed: Self.seed)
        lastFrame = nil
        lastLive = nil
        fireworkTimer = 0.4
        skyHoliday = nil
    }

    // MARK: Update

    /// Adapts one display step. `animate` is false under Reduce motion: the
    /// sky holds still, but impacts still mark the court.
    func update(holiday: Holiday, frame: ArtFrame, dt: CGFloat, animate: Bool) {
        guard lastFrame != frame.number else { return }
        lastFrame = frame.number
        if skyHoliday != holiday {
            skyHoliday = holiday
            sky.removeAll()
            fireworks.removeAll()
            prefillSky(holiday)
        }

        for i in bursts.indices { bursts[i].age += dt }
        bursts.removeAll { $0.age >= Self.burstDuration }
        for event in frame.events {
            switch event {
            case .contact(let position, let facing): addBurst(position, facing: facing, bounce: false)
            case .bounce(let position): addBurst(position, facing: 0, bounce: true)
            }
        }
        // Every finished rally gets a finale shell. Under Reduce motion it would never
        // age, and frozen shells would evict the static opening fireworks.
        if animate, holiday == .fourthOfJuly, lastLive == true, !frame.live {
            launchFirework(big: true)
        }
        lastLive = frame.live

        guard animate, dt > 0 else { return }
        time += dt
        for i in sky.indices {
            sky[i].x += sky[i].vx * dt
            sky[i].y += sky[i].vy * dt
        }
        sky.removeAll { $0.x < -0.15 || $0.x > 1.15 || $0.y < -0.12 || $0.y > 1.12 }
        while sky.count < min(Self.maxSky, targetCount(holiday)) {
            sky.append(makeParticle(holiday, entering: true))
        }
        if holiday == .fourthOfJuly {
            for i in fireworks.indices { fireworks[i].age += dt }
            fireworks.removeAll { $0.finished }
            fireworkTimer -= dt
            if fireworkTimer <= 0 {
                fireworkTimer = rng.range(0.6, 1.5)
                launchFirework(big: false)
            }
        }
    }

    private func addBurst(_ position: Vec3, facing: CGFloat, bounce: Bool) {
        bursts.append(HolidayBurst(position: position, facing: facing, bounce: bounce,
                                   spin: rng.range(0, .pi * 2)))
        if bursts.count > Self.maxBursts { bursts.removeFirst() }
    }

    private func targetCount(_ holiday: Holiday) -> Int {
        switch holiday {
        case .valentines: return 16
        case .halloween: return 5
        case .christmas: return 44
        case .fourthOfJuly: return 0
        }
    }

    private func prefillSky(_ holiday: Holiday) {
        for _ in 0..<targetCount(holiday) { sky.append(makeParticle(holiday, entering: false)) }
        if holiday == .fourthOfJuly {
            // Open on a sky that is already celebrating
            launchFirework(big: false)
            fireworks[fireworks.count - 1].age = fireworks[fireworks.count - 1].fuse + 0.35
            launchFirework(big: false)
            fireworks[fireworks.count - 1].age = fireworks[fireworks.count - 1].fuse * 0.5
            launchFirework(big: false)
            fireworks[fireworks.count - 1].age = fireworks[fireworks.count - 1].fuse + 0.9
        }
    }

    private func makeParticle(_ holiday: Holiday, entering: Bool) -> SkyParticle {
        switch holiday {
        case .valentines:
            return SkyParticle(x: rng.range(0, 1), y: entering ? -0.08 : rng.range(0, 1),
                               vx: 0, vy: rng.range(0.025, 0.055), size: rng.range(0.012, 0.032),
                               phase: rng.range(0, .pi * 2), tint: Int(rng.unit() * 3))
        case .halloween:
            let leftward = rng.unit() < 0.5
            let speed = rng.range(0.04, 0.08)
            return SkyParticle(x: entering ? (leftward ? 1.1 : -0.1) : rng.range(0.3, 1),
                               y: rng.range(0.62, 0.95), vx: leftward ? -speed : speed,
                               vy: rng.range(-0.006, 0.006), size: rng.range(0.018, 0.034),
                               phase: rng.range(0, .pi * 2), tint: 0)
        case .christmas:
            return SkyParticle(x: rng.range(-0.05, 1), y: entering ? 1.08 : rng.range(0, 1),
                               vx: rng.range(0.004, 0.016), vy: -rng.range(0.03, 0.07),
                               size: rng.range(0.002, 0.006), phase: rng.range(0, .pi * 2), tint: 0)
        case .fourthOfJuly:
            return SkyParticle(x: 0, y: 0, vx: 0, vy: 0, size: 0, phase: 0, tint: 0)
        }
    }

    private func launchFirework(big: Bool) {
        if fireworks.count >= Self.maxFireworks { fireworks.removeFirst() }
        fireworks.append(Firework(x: big ? rng.range(0.55, 0.80) : rng.range(0.34, 0.96),
                                  burstY: big ? rng.range(0.72, 0.86) : rng.range(0.62, 0.92),
                                  fuse: big ? 0.5 : rng.range(0.7, 1.1),
                                  radius: big ? 0.24 : rng.range(0.11, 0.18),
                                  tint: min(3, Int(rng.unit() * 4)),
                                  sparks: big ? 40 : 28))
    }

    // MARK: Palette helpers

    private static let bulbColors = [
        CGColor(red: 1, green: 0.15, blue: 0.15, alpha: 1), CGColor(red: 0.2, green: 1, blue: 0.35, alpha: 1),
        CGColor(red: 1, green: 0.82, blue: 0.2, alpha: 1), CGColor(red: 0.3, green: 0.6, blue: 1, alpha: 1),
    ]

    private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: r, green: g, blue: b, alpha: a)
    }

    private func fireworkColor(_ tint: Int, _ alpha: CGFloat) -> CGColor {
        switch tint % 4 {
        case 0: return rgb(1, 0.25, 0.28, alpha)
        case 1: return rgb(1, 1, 1, alpha)
        case 2: return rgb(0.38, 0.58, 1, alpha)
        default: return rgb(1, 0.85, 0.35, alpha)
        }
    }

    private func patriot(_ i: Int, _ alpha: CGFloat) -> CGColor {
        [rgb(1, 0.22, 0.25, alpha), rgb(1, 1, 1, alpha), rgb(0.35, 0.55, 1, alpha)][((i % 3) + 3) % 3]
    }

    // MARK: Shapes

    /// Heart centered on `center`; `size` is its half-width.
    static func heartPath(center: CGPoint, size: CGFloat, rotation: CGFloat = 0) -> CGPath {
        let t = CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: rotation).scaledBy(x: size, y: size)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: -0.9), transform: t)
        path.addCurve(to: CGPoint(x: -1, y: 0.25), control1: CGPoint(x: -0.55, y: -0.45),
                      control2: CGPoint(x: -1, y: -0.2), transform: t)
        path.addCurve(to: CGPoint(x: 0, y: 0.55), control1: CGPoint(x: -1, y: 0.85),
                      control2: CGPoint(x: -0.2, y: 1.0), transform: t)
        path.addCurve(to: CGPoint(x: 1, y: 0.25), control1: CGPoint(x: 0.2, y: 1.0),
                      control2: CGPoint(x: 1, y: 0.85), transform: t)
        path.addCurve(to: CGPoint(x: 0, y: -0.9), control1: CGPoint(x: 1, y: -0.2),
                      control2: CGPoint(x: 0.55, y: -0.45), transform: t)
        path.closeSubpath()
        return path
    }

    /// Star with `points` tips (4 = sparkle, 5 = flag star) in screen space.
    static func starPath(center: CGPoint, radius: CGFloat, points: Int, inner: CGFloat,
                         rotation: CGFloat = 0) -> CGPath {
        let path = CGMutablePath()
        for i in 0..<(points * 2) {
            let a = rotation + .pi / 2 + CGFloat(i) * .pi / CGFloat(points)
            let r = i.isMultiple(of: 2) ? radius : radius * inner
            let p = CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }

    /// A closed outline given in feet around a court-space center, projected.
    private func courtShape(_ project: (Vec3) -> CGPoint, center: Vec3,
                            _ feet: [(CGFloat, CGFloat)], height: CGFloat = 0) -> CGPath {
        let path = CGMutablePath()
        for (i, f) in feet.enumerated() {
            let p = project(Vec3(x: center.x + f.0 / Court.ftPerX, y: center.y + height,
                                 z: center.z + f.1 / Court.ftPerZ))
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }

    private func heartFeet(size: CGFloat, flip: Bool = false) -> [(CGFloat, CGFloat)] {
        (0..<40).map { i -> (CGFloat, CGFloat) in
            let t = CGFloat(i) / 40 * .pi * 2
            let u = pow(sin(t), 3)
            let v = (13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)) / 16
            return (u * size, (flip ? -v : v) * size)
        }
    }

    private func starFeet(radius: CGFloat, rotation: CGFloat) -> [(CGFloat, CGFloat)] {
        (0..<10).map { i -> (CGFloat, CGFloat) in
            let a = rotation + .pi / 2 + CGFloat(i) * .pi / 5
            let r = i.isMultiple(of: 2) ? radius : radius * 0.42
            return (cos(a) * r, sin(a) * r)
        }
    }

    // MARK: Sky (behind the court and the widget rail)

    /// The animated sky. With `composited`, the parts `skySprites` returns
    /// (Valentine's bokeh, Halloween's fog) are left out: a window shows them
    /// as Core Animation layers. The Halloween moon is never drawn here; it is
    /// part of the cached background (`drawStaticSky`).
    func drawSky(_ ctx: CGContext, holiday: Holiday, bounds: CGRect, composited: Bool = false) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let w = bounds.width, h = bounds.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: bounds.minX + x * w, y: bounds.minY + y * h) }

        switch holiday {
        case .valentines:
            // Soft bokeh, then hearts drifting up on a breeze
            if !composited {
                for i in 0..<Self.bokehCount {
                    let b = bokeh(i, bounds: bounds)
                    ctx.setFillColor(rgb(1, 0.55, 0.75, b.alpha))
                    ctx.fillEllipse(in: CGRect(x: b.center.x - b.radius, y: b.center.y - b.radius,
                                               width: b.radius * 2, height: b.radius * 2))
                }
            }
            for p in sky {
                let c = pt(p.x + sin(time * 1.2 + p.phase) * 0.012, p.y)
                let colors = [rgb(1, 0.25, 0.45, 0.55), rgb(1, 0.60, 0.78, 0.50), rgb(0.95, 0.08, 0.22, 0.50)]
                ctx.setFillColor(colors[p.tint % 3])
                ctx.addPath(Self.heartPath(center: c, size: p.size * h, rotation: sin(time + p.phase) * 0.3))
                ctx.fillPath()
            }
        case .halloween:
            // Stars that the moon's disc covers are left out: the moon is in
            // the background now, under the sky, and they used to be under it.
            let moon = Self.moonGeometry(bounds)
            drawStars(ctx, count: 40, pt: pt, scale: h, hiddenBy: (moon.center, moon.radius))
            for p in sky { drawBat(ctx, center: pt(p.x, p.y + sin(time * 2 + p.phase) * 0.01),
                                   size: p.size * h, flap: sin(time * 11 + p.phase), facingRight: p.vx > 0) }
            // Low green fog along the floor, fading out as it rises. It is drawn
            // once into a full-width image that is copied unscaled onto whole
            // device pixels, its top riding the breathing fog line: a
            // translucent fill (or a stretched image) this size costs several
            // milliseconds a frame at 4K, a plain copy about one. A window
            // slides it as a layer instead.
            if !composited {
                RenderProfiler.measure(.holidayFog) {
                    let scale = RenderCache.deviceScale(of: ctx)
                    if let fog = fogImage(width: w, height: h, scale: scale) {
                        let top = ((bounds.minY + fogTop(h)) * scale).rounded() / scale
                        ctx.draw(fog.image, in: CGRect(x: bounds.minX, y: top - fog.rect.height,
                                                       width: fog.rect.width, height: fog.rect.height))
                    }
                }
            }
        case .christmas:
            drawStars(ctx, count: 30, pt: pt, scale: h)
            for p in sky {
                let c = pt(p.x + sin(time * 0.8 + p.phase) * 0.01, p.y)
                let r = max(1, p.size * h)
                ctx.setFillColor(rgb(1, 1, 1, 0.55 + 0.35 * holidayHash(Int(p.phase * 100), 5)))
                ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            }
        case .fourthOfJuly:
            drawStars(ctx, count: 50, pt: pt, scale: h)
            for f in fireworks { drawFirework(ctx, f, pt: pt, scale: h) }
        }
    }

    // The fog fades over the mean fog line's height (0.28 of the view); the
    // image reaches 0.30, the highest the line breathes, so the screen's bottom
    // edge is always covered. Below 0.28 of the height from its top it is at
    // full density.
    struct FogKey: Equatable { let width: CGFloat; let height: CGFloat; let scale: CGFloat }
    private var fogKey: FogKey?
    private var fogCache: CachedImage?

    private func fogImage(width w: CGFloat, height h: CGFloat, scale: CGFloat) -> CachedImage? {
        let key = FogKey(width: w, height: h, scale: scale)
        if fogKey == key { return fogCache }
        fogKey = key
        fogCache = Self.makeFog(width: w, height: h, scale: scale)
        return fogCache
    }

    /// The fog's image for a view `w` by `h`. Pure, so an appearance switch
    /// can build it off the main thread.
    static func makeFog(width w: CGFloat, height h: CGFloat, scale: CGFloat) -> CachedImage? {
        let span = h * 0.28, extent = (h * 0.30 * scale).rounded(.up) / scale
        // A real gradient, made once: full density from `span` below the top
        // down, fading out to the top. (Per frame, 64 flat band fills stood in
        // for it, and their shared edges left bright streak rows.)
        guard let gradient = CGGradient(colorsSpace: RenderCache.sRGB,
                                        colors: [CGColor(red: 0.40, green: 1, blue: 0.45, alpha: 0.16),
                                                 CGColor(red: 0.40, green: 1, blue: 0.45, alpha: 0)] as CFArray,
                                        locations: [0, 1]) else { return nil }
        return RenderCache.render(CGRect(x: 0, y: 0, width: w, height: extent), scale: scale) { fog in
            fog.drawLinearGradient(gradient, start: CGPoint(x: 0, y: extent - span),
                                   end: CGPoint(x: 0, y: extent), options: [.drawsBeforeStartLocation])
        }
    }

    /// The breathing fog line's height above the bottom of a view `h` tall.
    private func fogTop(_ h: CGFloat) -> CGFloat { h * (0.28 + 0.02 * sin(time * 0.5)) }

    // MARK: Composited sky sprites

    static let bokehCount = 14

    private func bokeh(_ i: Int, bounds: CGRect) -> (center: CGPoint, radius: CGFloat, alpha: CGFloat) {
        let h = bounds.height
        let center = CGPoint(x: bounds.minX + holidayHash(i, 31) * bounds.width,
                             y: bounds.minY + (0.15 + 0.85 * holidayHash(i, 32)) * h)
        return (center, Self.bokehRadius(i, height: h), 0.05 + 0.04 * sin(time * 0.6 + CGFloat(i)))
    }

    private static func bokehRadius(_ i: Int, height h: CGFloat) -> CGFloat {
        h * (0.03 + 0.06 * holidayHash(i, 33))
    }

    /// One bokeh disc of radius `r`, centered on the origin.
    private static func makeBokeh(radius r: CGFloat, scale: CGFloat) -> CachedImage? {
        RenderCache.render(CGRect(x: -r, y: -r, width: r * 2, height: r * 2), scale: scale) { ctx in
            ctx.setFillColor(CGColor(red: 1, green: 0.55, blue: 0.75, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
        }
    }

    struct BokehKey: Equatable { let radius: CGFloat; let scale: CGFloat }

    /// A holiday's sky sprite images, built before an appearance switch so the
    /// switch frame doesn't (the 4K fog alone is a ~2.5 Mpx gradient).
    struct PreparedSky {
        var fog: (key: FogKey, image: CachedImage)?
        var bokeh: [Int: (key: BokehKey, image: CachedImage)] = [:]
    }

    /// Builds what `skySprites` would for `holiday` in `bounds` at `scale`.
    /// Pure: safe off the main thread.
    static func prepareSky(holiday: Holiday, bounds: CGRect, scale: CGFloat) -> PreparedSky {
        var sky = PreparedSky()
        switch holiday {
        case .valentines:
            for i in 0..<bokehCount {
                let r = bokehRadius(i, height: bounds.height)
                if let image = makeBokeh(radius: r, scale: scale) {
                    sky.bokeh[i] = (BokehKey(radius: r, scale: scale), image)
                }
            }
        case .halloween:
            if let image = makeFog(width: bounds.width, height: bounds.height, scale: scale) {
                sky.fog = (FogKey(width: bounds.width, height: bounds.height, scale: scale), image)
            }
        case .christmas, .fourthOfJuly:
            break
        }
        return sky
    }

    /// Installs prepared sky images; `skySprites` uses them while their keys match.
    func install(_ sky: PreparedSky) {
        if let fog = sky.fog {
            fogKey = fog.key
            fogCache = fog.image
        }
        for (i, bokeh) in sky.bokeh { bokehSprites[i] = bokeh }
    }
    private var bokehSprites: [Int: (key: BokehKey, image: CachedImage)] = [:]

    /// The sky's large translucent parts as images a window composites as
    /// layers, each with its frame and opacity for this step: Valentine's
    /// bokeh (under the hearts) and Halloween's fog (over the bats). Drawn on
    /// the CPU they cost milliseconds a frame at 4K; as layers, only GPU time.
    func skySprites(holiday: Holiday, bounds: CGRect, scale: CGFloat) -> [CompositeSprite] {
        switch holiday {
        case .valentines:
            var sprites: [CompositeSprite] = []
            sprites.reserveCapacity(Self.bokehCount)
            for i in 0..<Self.bokehCount {
                let b = bokeh(i, bounds: bounds)
                let key = BokehKey(radius: b.radius, scale: scale)
                let image: CachedImage
                if let cached = bokehSprites[i], cached.key == key {
                    image = cached.image
                } else {
                    guard let made = Self.makeBokeh(radius: b.radius, scale: scale) else { continue }
                    bokehSprites[i] = (key, made)
                    image = made
                }
                sprites.append(CompositeSprite(id: "bokeh\(i)", image: image,
                                               frame: image.rect.offsetBy(dx: b.center.x, dy: b.center.y),
                                               opacity: b.alpha, band: .underSky))
            }
            return sprites
        case .halloween:
            guard let fog = fogImage(width: bounds.width, height: bounds.height, scale: scale) else { return [] }
            let top = bounds.minY + fogTop(bounds.height)
            return [CompositeSprite(id: "fog", image: fog,
                                    frame: CGRect(x: bounds.minX, y: top - fog.rect.height,
                                                  width: fog.rect.width, height: fog.rect.height),
                                    opacity: 1, band: .overSky)]
        case .christmas, .fourthOfJuly:
            return []
        }
    }

    // MARK: Static sky (part of the cached background)

    private static func moonGeometry(_ bounds: CGRect) -> (center: CGPoint, radius: CGFloat) {
        (CGPoint(x: bounds.minX + 0.84 * bounds.width, y: bounds.minY + 0.80 * bounds.height),
         bounds.height * 0.085)
    }

    /// Sky decor that never moves, drawn into the view's cached background:
    /// Halloween's harvest moon, its halo and craters. (Blended every frame,
    /// its sprite cost about a millisecond at 4K.) Static and pure, so an
    /// appearance's background can be prepared off the main thread.
    static func drawStaticSky(_ ctx: CGContext, holiday: Holiday, bounds: CGRect) {
        guard holiday == .halloween else { return }
        let moon = Self.moonGeometry(bounds)
        drawMoon(ctx, center: moon.center, radius: moon.radius, scale: RenderCache.deviceScale(of: ctx))
    }

    private static func drawMoon(_ ctx: CGContext, center moon: CGPoint, radius mr: CGFloat, scale: CGFloat) {
        ctx.saveGState()
        // Shadow blur is in device pixels, so scale it to keep the halo's size
        // in points on a Retina bitmap.
        ctx.setShadow(offset: .zero, blur: mr * 1.2 * scale, color: CGColor(red: 1, green: 0.85, blue: 0.55, alpha: 0.9))
        ctx.setFillColor(CGColor(red: 1, green: 0.92, blue: 0.70, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: moon.x - mr, y: moon.y - mr, width: mr * 2, height: mr * 2))
        ctx.restoreGState()
        ctx.setFillColor(CGColor(red: 0.85, green: 0.72, blue: 0.48, alpha: 0.55))
        for (dx, dy, cr) in [(-0.35, 0.25, 0.18), (0.30, -0.20, 0.24), (0.05, 0.45, 0.10), (-0.10, -0.40, 0.12)] as [(CGFloat, CGFloat, CGFloat)] {
            ctx.fillEllipse(in: CGRect(x: moon.x + dx * mr - cr * mr, y: moon.y + dy * mr - cr * mr,
                                       width: cr * mr * 2, height: cr * mr * 2))
        }
    }

    // Christmas bulb halos: pre-blurred sprites instead of 24 live shadow blurs
    // a frame. They twinkle by opacity, but an image drawn with a global alpha
    // leaves CoreGraphics' copy path (~15x slower at 4K), so each color is
    // pre-rendered at `glowLevels` opacities and the nearest is drawn as is.
    private static let glowLevels = 16
    private struct BulbKey: Equatable { let radius: CGFloat; let scale: CGFloat }
    private var bulbGlowKey: BulbKey?
    private var bulbGlows: [Int: CachedImage] = [:]

    private func bulbGlow(_ color: Int, base: CGColor, opacity: CGFloat, radius r: CGFloat,
                          scale: CGFloat) -> CachedImage? {
        let key = BulbKey(radius: r, scale: scale)
        if bulbGlowKey != key {
            bulbGlowKey = key
            bulbGlows.removeAll()
        }
        let level = min(Self.glowLevels, max(1, Int((opacity * CGFloat(Self.glowLevels)).rounded())))
        let slot = color * (Self.glowLevels + 1) + level
        if let cached = bulbGlows[slot] { return cached }
        let bulb = CGPath(ellipseIn: CGRect(x: -r * 0.75, y: -r * 1.1, width: r * 1.5, height: r * 2),
                          transform: nil)
        let tint = base.copy(alpha: base.alpha * CGFloat(level) / CGFloat(Self.glowLevels)) ?? base
        guard let image = RenderCache.shadow(of: bulb, offset: .zero, blur: r * 3, color: tint,
                                             scale: scale) else { return nil }
        bulbGlows[slot] = image
        return image
    }

    private func drawStars(_ ctx: CGContext, count: Int, pt: (CGFloat, CGFloat) -> CGPoint, scale: CGFloat,
                           hiddenBy disc: (center: CGPoint, radius: CGFloat)? = nil) {
        for i in 0..<count {
            let c = pt(holidayHash(i, 1), 0.45 + 0.55 * holidayHash(i, 2))
            let r = scale / 720 * (0.6 + 1.4 * holidayHash(i, 3))
            if let disc, hypot(c.x - disc.center.x, c.y - disc.center.y) < disc.radius + r { continue }
            let a = 0.35 + 0.3 * sin(time * (1 + 2 * holidayHash(i, 4)) + CGFloat(i))
            ctx.setFillColor(rgb(1, 1, 0.95, a))
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        }
    }

    private func drawBat(_ ctx: CGContext, center c: CGPoint, size s: CGFloat, flap: CGFloat, facingRight: Bool) {
        ctx.saveGState()
        ctx.translateBy(x: c.x, y: c.y)
        if !facingRight { ctx.scaleBy(x: -1, y: 1) }
        ctx.setFillColor(rgb(0.02, 0.01, 0.03, 0.95))
        let lift = flap * 0.55
        for side: CGFloat in [-1, 1] {
            let wing = CGMutablePath()
            wing.move(to: CGPoint(x: 0, y: 0))
            wing.addQuadCurve(to: CGPoint(x: side * s * 1.1, y: s * (0.35 + lift)),
                              control: CGPoint(x: side * s * 0.5, y: s * (0.55 + lift)))
            wing.addQuadCurve(to: CGPoint(x: side * s * 0.75, y: s * (0.05 + lift * 0.5)),
                              control: CGPoint(x: side * s * 0.95, y: s * (0.1 + lift)))
            wing.addQuadCurve(to: CGPoint(x: side * s * 0.45, y: s * (-0.05 + lift * 0.3)),
                              control: CGPoint(x: side * s * 0.6, y: s * (0.1 + lift * 0.5)))
            wing.addQuadCurve(to: CGPoint(x: 0, y: -s * 0.1),
                              control: CGPoint(x: side * s * 0.25, y: s * 0.05))
            wing.closeSubpath()
            ctx.addPath(wing)
        }
        ctx.fillPath()
        ctx.fillEllipse(in: CGRect(x: -s * 0.16, y: -s * 0.22, width: s * 0.32, height: s * 0.4))
        // Ears
        ctx.move(to: CGPoint(x: -s * 0.12, y: s * 0.12)); ctx.addLine(to: CGPoint(x: -s * 0.08, y: s * 0.3))
        ctx.addLine(to: CGPoint(x: -s * 0.02, y: s * 0.14))
        ctx.move(to: CGPoint(x: s * 0.12, y: s * 0.12)); ctx.addLine(to: CGPoint(x: s * 0.08, y: s * 0.3))
        ctx.addLine(to: CGPoint(x: s * 0.02, y: s * 0.14))
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func drawFirework(_ ctx: CGContext, _ f: Firework, pt: (CGFloat, CGFloat) -> CGPoint, scale: CGFloat) {
        if f.age < f.fuse {
            // Rising shell with a short sparkling tail
            let k = f.age / f.fuse
            let y = f.burstY * (1 - (1 - k) * (1 - k))
            for j in 0..<6 {
                let ty = y - CGFloat(j) * 0.012
                guard ty > 0 else { continue }
                let c = pt(f.x + sin(CGFloat(j) * 2.1 + f.age * 20) * 0.002, ty)
                let r = scale * 0.0035 * (1 - CGFloat(j) / 7)
                ctx.setFillColor(rgb(1, 0.85, 0.55, 0.9 - CGFloat(j) * 0.14))
                ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            }
            return
        }
        let k = min(1, (f.age - f.fuse) / Firework.bloom)
        let spread = 1 - (1 - k) * (1 - k) * (1 - k)
        let fade = 1 - smoothstep((k - 0.35) / 0.65)
        let center = pt(f.x, f.burstY)
        let radius = f.radius * scale * spread
        let droop = scale * 0.05 * k * k
        ctx.saveGState()
        ctx.setLineCap(.round)
        if k < 0.25 {
            // Flash at the moment of the burst
            let flash = scale * f.radius * 0.5 * (1 - k / 0.25)
            ctx.setFillColor(rgb(1, 1, 0.9, 0.35 * (1 - k / 0.25)))
            ctx.fillEllipse(in: CGRect(x: center.x - flash, y: center.y - flash, width: flash * 2, height: flash * 2))
        }
        // Sparks come in two tints. While the burst is small, each tint's
        // streaks and tips go out as one stroke and one fill. Once it has
        // spread so far that no two shapes touch, each goes out on its own:
        // a path spanning the whole burst is rasterized over its bounding box,
        // which costs more than the extra calls (see --bench-fills' paths).
        let lineWidth = max(1.2, scale * 0.0045)
        let maxTip = max(1, scale * 0.0042) * 1.2
        let chord = 2 * sin(.pi / CGFloat(f.sparks))   // between neighbors, per unit radius
        let apart = radius * 0.72 * chord > lineWidth + 2 && radius * chord > maxTip * 2 + 2
        let streaks = [CGMutablePath(), CGMutablePath()]
        let tips = [CGMutablePath(), CGMutablePath()]
        let streakColors = [fireworkColor(f.tint, 0.9 * fade), fireworkColor(f.tint + 1, 0.9 * fade)]
        let tipColors = [fireworkColor(f.tint, fade), fireworkColor(f.tint + 1, fade)]
        ctx.setLineWidth(lineWidth)
        for s in 0..<f.sparks {
            let a = CGFloat(s) / CGFloat(f.sparks) * .pi * 2 + CGFloat(f.tint)
            let tip = CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius - droop)
            let tail = CGPoint(x: center.x + cos(a) * radius * 0.72, y: center.y + sin(a) * radius * 0.72 - droop * 0.6)
            let group = s.isMultiple(of: 3) ? 1 : 0
            let twinkle = 0.5 + 0.5 * sin(f.age * 25 + CGFloat(s))
            let r = max(1, scale * 0.0042) * (0.6 + 0.6 * twinkle)
            let dot = CGRect(x: tip.x - r, y: tip.y - r, width: r * 2, height: r * 2)
            if apart {
                ctx.setStrokeColor(streakColors[group])
                ctx.move(to: tail)
                ctx.addLine(to: tip)
                ctx.strokePath()
                ctx.setFillColor(tipColors[group])
                ctx.fillEllipse(in: dot)
            } else {
                streaks[group].move(to: tail)
                streaks[group].addLine(to: tip)
                tips[group].addEllipse(in: dot)
            }
        }
        if !apart {
            for group in 0..<2 {
                ctx.setStrokeColor(streakColors[group])
                ctx.addPath(streaks[group])
                ctx.strokePath()
                ctx.setFillColor(tipColors[group])
                ctx.addPath(tips[group])
                ctx.fillPath()
            }
        }
        ctx.restoreGState()
    }

    // MARK: Court decals (inside the court clip, under the lines)

    /// Only Halloween's court decor moves (the eyes blink). Everything else,
    /// its cobwebs included, is drawn into the view's cached court surface.
    static func courtDecorAnimates(_ holiday: Holiday) -> Bool { holiday == .halloween }

    /// `live` picks the decor that never moves (false: drawn once into the
    /// cached court) or the animated part (true: drawn every frame); nil draws both.
    func drawCourtDecor(_ ctx: CGContext, holiday: Holiday, project: (Vec3) -> CGPoint, live: Bool? = nil) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let nearMid = (Court.kitchenNearZ + 0.5) / 2, farMid = (Court.kitchenFarZ + 0.5) / 2
        let drawStatic = live != true, drawLive = live != false
        switch holiday {
        case _ where !drawStatic && !Self.courtDecorAnimates(holiday):
            break
        case .valentines:
            for (z, flip) in [(nearMid, false), (farMid, true)] {
                let heart = courtShape(project, center: Vec3(x: 0, y: 0, z: z), heartFeet(size: 2.6, flip: flip))
                ctx.setFillColor(rgb(1, 0.92, 0.95, 0.20))
                ctx.addPath(heart); ctx.fillPath()
                ctx.setStrokeColor(rgb(1, 0.95, 0.97, 0.45))
                ctx.setLineWidth(1.5)
                ctx.addPath(heart); ctx.strokePath()
            }
            // Scattered little hearts in the service boxes
            for i in 0..<24 {
                let z = i < 12 ? holidayHash(i, 41) * (Court.kitchenNearZ - 0.04) + 0.02
                               : Court.kitchenFarZ + 0.02 + holidayHash(i, 41) * (1 - Court.kitchenFarZ - 0.04)
                let c = Vec3(x: -0.92 + 1.84 * holidayHash(i, 42), y: 0, z: z)
                ctx.setFillColor(rgb(1, 0.55, 0.72, 0.30))
                ctx.addPath(courtShape(project, center: c, heartFeet(size: 0.55, flip: i >= 12)))
                ctx.fillPath()
            }
        case .halloween:
            // Cobwebs in the four corners
            ctx.setStrokeColor(rgb(0.90, 0.92, 0.95, 0.28))
            ctx.setLineWidth(0.8)
            for corner in [(-1.0, 0.0), (1.0, 0.0), (-1.0, 1.0), (1.0, 1.0)] as [(CGFloat, CGFloat)] where drawStatic {
                let sx: CGFloat = corner.0 < 0 ? 1 : -1, sz: CGFloat = corner.1 == 0 ? 1 : -1
                let origin = Vec3(x: corner.0, y: 0, z: corner.1)
                func at(_ a: CGFloat, _ r: CGFloat) -> CGPoint {
                    project(Vec3(x: origin.x + sx * cos(a) * r / Court.ftPerX, y: 0,
                                 z: origin.z + sz * sin(a) * r / Court.ftPerZ))
                }
                let spokes = 6, radius: CGFloat = 4.5
                for s in 0...spokes {
                    let a = CGFloat(s) / CGFloat(spokes) * .pi / 2
                    ctx.move(to: at(a, 0)); ctx.addLine(to: at(a, radius))
                }
                for ring in 1...4 {
                    let r = radius * CGFloat(ring) / 4.6
                    ctx.move(to: at(0, r))
                    for s in 1...spokes {
                        let a0 = CGFloat(s - 1) / CGFloat(spokes) * .pi / 2
                        let a1 = CGFloat(s) / CGFloat(spokes) * .pi / 2
                        ctx.addQuadCurve(to: at(a1, r), control: at((a0 + a1) / 2, r * 0.82))
                    }
                }
                ctx.strokePath()
            }
            // Glowing pumpkin-orange eyes peeking from the kitchen shadows
            for i in 0..<3 where drawLive {
                let blink: CGFloat = sin(time * 0.7 + CGFloat(i) * 2.3) > -0.85 ? 1 : 0.1
                let c = Vec3(x: -0.7 + 0.7 * CGFloat(i), y: 0, z: i == 1 ? farMid + 0.04 : nearMid - 0.04)
                ctx.setFillColor(rgb(1, 0.85, 0.2, 0.35 * blink))
                for dx: CGFloat in [-0.35, 0.35] {
                    ctx.addPath(courtShape(project, center: Vec3(x: c.x + dx / Court.ftPerX, y: 0, z: c.z),
                                           (0..<12).map { k -> (CGFloat, CGFloat) in
                                               let t = CGFloat(k) / 12 * .pi * 2
                                               return (cos(t) * 0.22, sin(t) * 0.12)
                                           }))
                }
                ctx.fillPath()
            }
        case .christmas:
            // Snowflake decals dusting the service boxes
            ctx.setStrokeColor(rgb(1, 1, 1, 0.18))
            ctx.setLineWidth(1)
            for i in 0..<16 {
                let z = i < 8 ? holidayHash(i, 51) * (Court.kitchenNearZ - 0.06) + 0.03
                              : Court.kitchenFarZ + 0.03 + holidayHash(i, 51) * (1 - Court.kitchenFarZ - 0.06)
                let c = Vec3(x: -0.9 + 1.8 * holidayHash(i, 52), y: 0, z: z)
                drawFlake(ctx, project: project, center: c, radius: 0.6 + 0.6 * holidayHash(i, 53),
                          rotation: holidayHash(i, 54) * .pi)
            }
        case .fourthOfJuly:
            // Kitchen stripes (red surface + white bands) and starry service boxes: a flag on court
            let bands = 7
            for b in 0..<bands where b.isMultiple(of: 2) == false {
                let z0 = Court.kitchenNearZ + (Court.kitchenFarZ - Court.kitchenNearZ) * CGFloat(b) / CGFloat(bands)
                let z1 = Court.kitchenNearZ + (Court.kitchenFarZ - Court.kitchenNearZ) * CGFloat(b + 1) / CGFloat(bands)
                ctx.setFillColor(rgb(1, 0.97, 0.95, 0.92))
                ctx.move(to: project(Vec3(x: -1, y: 0, z: z0)))
                ctx.addLine(to: project(Vec3(x: 1, y: 0, z: z0)))
                ctx.addLine(to: project(Vec3(x: 1, y: 0, z: z1)))
                ctx.addLine(to: project(Vec3(x: -1, y: 0, z: z1)))
                ctx.closePath()
                ctx.fillPath()
            }
            ctx.setFillColor(rgb(1, 1, 1, 0.88))
            for row in 0..<6 {
                for col in 0..<9 {
                    let i = row * 9 + col
                    let x = -0.9 + 1.8 * (CGFloat(col) + (row.isMultiple(of: 2) ? 0.25 : 0.75)) / 9
                    let near = row < 3
                    let span = near ? Court.kitchenNearZ : 1 - Court.kitchenFarZ
                    let base = near ? 0 : Court.kitchenFarZ
                    let z = base + span * (CGFloat(row % 3) + 0.5) / 3
                    ctx.addPath(courtShape(project, center: Vec3(x: x, y: 0, z: z),
                                           starFeet(radius: 0.55, rotation: holidayHash(i, 61) * 0.2)))
                }
            }
            ctx.fillPath()
        }
    }

    private func drawFlake(_ ctx: CGContext, project: (Vec3) -> CGPoint, center: Vec3, radius: CGFloat,
                           rotation: CGFloat, height: CGFloat = 0) {
        func at(_ a: CGFloat, _ r: CGFloat) -> CGPoint {
            project(Vec3(x: center.x + cos(a) * r / Court.ftPerX, y: center.y + height,
                         z: center.z + sin(a) * r / Court.ftPerZ))
        }
        for arm in 0..<6 {
            let a = rotation + CGFloat(arm) * .pi / 3
            ctx.move(to: at(a, 0)); ctx.addLine(to: at(a, radius))
            for (along, len) in [(0.45, 0.28), (0.72, 0.2)] as [(CGFloat, CGFloat)] {
                let base = at(a, radius * along)
                for side: CGFloat in [-1, 1] {
                    let tip = project(Vec3(
                        x: center.x + (cos(a) * radius * along + cos(a + side * .pi / 4) * radius * len) / Court.ftPerX,
                        y: center.y + height,
                        z: center.z + (sin(a) * radius * along + sin(a + side * .pi / 4) * radius * len) / Court.ftPerZ))
                    ctx.move(to: base); ctx.addLine(to: tip)
                }
            }
        }
        ctx.strokePath()
    }

    /// Red dashes over the white court lines: candy canes.
    func drawCandyCaneLines(_ ctx: CGContext, segments: [(CGPoint, CGPoint)], width: CGFloat, dash: CGFloat) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(rgb(0.90, 0.06, 0.12, 0.95))
        ctx.setLineWidth(width)
        // The pattern repeats every two dashes; keep the phase small as time grows.
        ctx.setLineDash(phase: -(time * dash * 0.8).truncatingRemainder(dividingBy: dash * 2),
                        lengths: [dash, dash])
        // One stroke for all the lines: they cross at the corners and the
        // kitchen and service-line junctions, where separate strokes would
        // blend twice. (Separately they were also slower: most of these lines
        // span the court's box on their own.)
        for (a, b) in segments { ctx.move(to: a); ctx.addLine(to: b) }
        ctx.strokePath()
    }

    // MARK: Net decorations (drawn with the net)

    static let bulbCount = 24

    /// The parts of the net decor that never move, drawn into the view's
    /// cached net image: Christmas's light-string wire.
    func drawNetStatic(_ ctx: CGContext, holiday: Holiday, project: (Vec3) -> CGPoint, scale: CGFloat) {
        guard holiday == .christmas else { return }
        func top(_ wx: CGFloat, below feet: CGFloat = 0) -> CGPoint {
            project(Vec3(x: wx, y: Court.netTopY(wx) - feet / Court.ftPerY, z: 0.5))
        }
        let n = Self.bulbCount
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(rgb(0.05, 0.20, 0.08, 0.9))
        ctx.setLineWidth(max(0.8, scale * 0.0016))
        ctx.move(to: top(-1, below: 0.1))
        for i in 0..<n {
            let a = -1 + 2 * CGFloat(i) / CGFloat(n), b = -1 + 2 * CGFloat(i + 1) / CGFloat(n)
            ctx.addQuadCurve(to: top(b, below: 0.1), control: top((a + b) / 2, below: 0.55))
        }
        ctx.strokePath()
    }

    func drawNetDecor(_ ctx: CGContext, holiday: Holiday, project: (Vec3) -> CGPoint, scale: CGFloat) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        func top(_ wx: CGFloat, below feet: CGFloat = 0) -> CGPoint {
            project(Vec3(x: wx, y: Court.netTopY(wx) - feet / Court.ftPerY, z: 0.5))
        }
        switch holiday {
        case .valentines:
            for i in 0..<11 {
                let wx = -0.9 + 1.8 * CGFloat(i) / 10
                let swing = sin(time * 1.6 + CGFloat(i)) * 0.15
                let c = top(wx, below: 0.35)
                ctx.setStrokeColor(rgb(1, 0.85, 0.9, 0.6))
                ctx.setLineWidth(0.7)
                ctx.move(to: top(wx)); ctx.addLine(to: c); ctx.strokePath()
                ctx.setFillColor(i.isMultiple(of: 2) ? rgb(0.95, 0.08, 0.25) : rgb(1, 0.92, 0.95))
                ctx.addPath(Self.heartPath(center: c, size: scale * 0.007, rotation: swing))
                ctx.fillPath()
            }
        case .halloween:
            // A spider bobbing on its thread
            let anchor = top(0.55)
            let drop = 0.9 + 0.5 * sin(time * 0.9)
            let body = top(0.55, below: drop)
            ctx.setStrokeColor(rgb(0.9, 0.92, 0.95, 0.6))
            ctx.setLineWidth(0.6)
            ctx.move(to: anchor); ctx.addLine(to: body); ctx.strokePath()
            let r = max(2, scale * 0.0075)
            ctx.setStrokeColor(rgb(0.02, 0.01, 0.03))
            ctx.setLineWidth(max(0.7, r * 0.22))
            for side: CGFloat in [-1, 1] {
                for leg in 0..<4 {
                    let a = (CGFloat(leg) - 1.5) * 0.45 + sin(time * 6 + CGFloat(leg)) * 0.08
                    let knee = CGPoint(x: body.x + side * r * 1.5 * cos(a), y: body.y + r * 1.2 + r * 1.5 * sin(a))
                    let foot = CGPoint(x: body.x + side * r * 2.6 * cos(a), y: body.y - r * 0.5 + r * 2 * sin(a))
                    ctx.move(to: body); ctx.addLine(to: knee); ctx.addLine(to: foot)
                }
            }
            ctx.strokePath()
            ctx.setFillColor(rgb(0.02, 0.01, 0.03))
            ctx.fillEllipse(in: CGRect(x: body.x - r, y: body.y - r * 1.2, width: r * 2, height: r * 2.4))
            ctx.setFillColor(rgb(1, 0.15, 0.1))
            ctx.fillEllipse(in: CGRect(x: body.x - r * 0.45, y: body.y + r * 0.2, width: r * 0.3, height: r * 0.3))
            ctx.fillEllipse(in: CGRect(x: body.x + r * 0.15, y: body.y + r * 0.2, width: r * 0.3, height: r * 0.3))
        case .christmas:
            // Twinkling string lights draped along the tape (the wire itself
            // is static, drawn with the cached net by `drawNetStatic`)
            let n = Self.bulbCount
            let bulbs = Self.bulbColors
            let r = max(1.2, scale * 0.0055)
            let deviceScale = RenderCache.deviceScale(of: ctx)
            // Halos land on whole device pixels and draw unscaled at full alpha:
            // a plain copy instead of resampling or fading 24 sprites a frame.
            ctx.interpolationQuality = .none
            func snap(_ v: CGFloat) -> CGFloat { (v * deviceScale).rounded() / deviceScale }
            for i in 0..<n {
                let wx = -1 + 2 * (CGFloat(i) + 0.5) / CGFloat(n)
                let c = top(wx, below: 0.42)
                let glow = 0.55 + 0.45 * sin(time * 2.5 + CGFloat(i) * 1.7)
                let alpha = 0.35 + 0.65 * glow
                if let halo = bulbGlow(i % 4, base: bulbs[i % 4], opacity: alpha * glow, radius: r,
                                       scale: deviceScale) {
                    ctx.draw(halo.image, in: CGRect(x: snap(halo.rect.minX + c.x), y: snap(halo.rect.minY + c.y),
                                                    width: halo.rect.width, height: halo.rect.height))
                }
                ctx.setFillColor(bulbs[i % 4].copy(alpha: alpha) ?? bulbs[i % 4])
                ctx.fillEllipse(in: CGRect(x: c.x - r * 0.75, y: c.y - r * 1.1, width: r * 1.5, height: r * 2))
            }
        case .fourthOfJuly:
            // Bunting pennants
            let n = 12
            for i in 0..<n {
                let a = -1 + 2 * CGFloat(i) / CGFloat(n), b = -1 + 2 * CGFloat(i + 1) / CGFloat(n)
                let flutter = sin(time * 3 + CGFloat(i)) * 0.06
                ctx.setFillColor(patriot(i, 0.95))
                ctx.move(to: top(a))
                ctx.addLine(to: top(b))
                ctx.addLine(to: top((a + b) / 2 + flutter / 4, below: 0.9))
                ctx.closePath()
                ctx.fillPath()
            }
        }
    }

    // MARK: Floor bursts (live impacts)

    /// `floor` picks bounce decals (true) or airborne contact bursts (false); nil draws both.
    /// Contact bursts pass `behindNet` and `isBehindNet` so each side draws in its own layer.
    func drawBursts(_ ctx: CGContext, holiday: Holiday, theme: Theme, project: (Vec3) -> CGPoint,
                    pixelsPerFoot: (Vec3) -> CGFloat, floor: Bool? = nil,
                    behindNet: Bool? = nil, isBehindNet: ((Vec3) -> Bool)? = nil) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        for burst in bursts {
            if let floor, burst.bounce != floor { continue }
            if let behindNet, let isBehindNet, isBehindNet(burst.position) != behindNet { continue }
            let k = burst.age / Self.burstDuration
            let fade = 1 - smoothstep(k)
            let pos = burst.position
            let team = theme.teamColor(facing: burst.facing)
            switch (holiday, burst.bounce) {
            case (.valentines, true):
                // The arrow lands: a heart pressed into the court...
                let stamp = 0.35 + 0.5 * smoothstep(min(1, k * 2))
                ctx.setFillColor(rgb(1, 0.3, 0.55, 0.32 * fade))
                ctx.addPath(courtShape(project, center: Vec3(x: pos.x, y: 0, z: pos.z), heartFeet(size: stamp)))
                ctx.fillPath()
                // ...and a ring of little hearts pops up around it
                for i in 0..<6 {
                    let a = burst.spin + CGFloat(i) * .pi / 3
                    let d = 0.3 + 1.4 * smoothstep(k * 1.3)
                    let p = Vec3(x: pos.x + cos(a) * d / Court.ftPerX, y: k * 1.2 / Court.ftPerY,
                                 z: pos.z + sin(a) * d / Court.ftPerZ)
                    ctx.setFillColor(i.isMultiple(of: 2) ? rgb(1, 0.2, 0.45, 0.85 * fade) : rgb(1, 0.75, 0.85, 0.85 * fade))
                    ctx.addPath(Self.heartPath(center: project(p), size: pixelsPerFoot(p) * 0.32 * (1 - 0.4 * k)))
                    ctx.fillPath()
                }
            case (.valentines, false):
                let p = Vec3(x: pos.x, y: pos.y + k * 2 / Court.ftPerY, z: pos.z)
                ctx.setFillColor(team.withAlphaComponent(0.8 * fade).cgColor)
                ctx.addPath(Self.heartPath(center: project(p), size: pixelsPerFoot(p) * (0.25 + 0.35 * k),
                                           rotation: sin(k * 8) * 0.2))
                ctx.fillPath()
            case (.halloween, true):
                let grow = 0.35 + 0.65 * smoothstep(min(1, k * 3))
                let blob = (0..<20).map { i -> (CGFloat, CGFloat) in
                    let t = CGFloat(i) / 20 * .pi * 2
                    let r = grow * (0.55 + 0.35 * holidayHash(i + Int(burst.spin * 10), 71))
                    return (cos(t) * r, sin(t) * r)
                }
                ctx.setFillColor(rgb(0.45, 1, 0.25, 0.45 * fade))
                ctx.addPath(courtShape(project, center: Vec3(x: pos.x, y: 0, z: pos.z), blob))
                ctx.fillPath()
                for d in 0..<5 {
                    let a = burst.spin + CGFloat(d) * 1.3
                    let dist = grow * (0.9 + 0.5 * holidayHash(d, 72))
                    let p = Vec3(x: pos.x + cos(a) * dist / Court.ftPerX, y: 0, z: pos.z + sin(a) * dist / Court.ftPerZ)
                    let c = project(p), r = pixelsPerFoot(p) * 0.08
                    ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r * 0.5, width: r * 2, height: r))
                }
            case (.halloween, false):
                // A tiny ghost floats up out of the paddle: boo!
                let p = Vec3(x: pos.x + sin(k * 9) * 0.25 / Court.ftPerX, y: pos.y + k * 2.5 / Court.ftPerY, z: pos.z)
                drawGhostling(ctx, center: project(p), size: pixelsPerFoot(p) * 0.42, alpha: 0.75 * fade)
            case (.christmas, true):
                // The snowball splats, leaving a powdery blob under a snowflake
                let grow = 0.4 + 0.8 * smoothstep(min(1, k * 3))
                let splat = (0..<16).map { i -> (CGFloat, CGFloat) in
                    let t = CGFloat(i) / 16 * .pi * 2
                    let r = grow * (0.6 + 0.4 * holidayHash(i + Int(burst.spin * 10), 74))
                    return (cos(t) * r, sin(t) * r)
                }
                ctx.setFillColor(rgb(1, 1, 1, 0.5 * fade))
                ctx.addPath(courtShape(project, center: Vec3(x: pos.x, y: 0, z: pos.z), splat))
                ctx.fillPath()
                ctx.setStrokeColor(rgb(1, 1, 1, 0.85 * fade))
                ctx.setLineWidth(1.5)
                drawFlake(ctx, project: project, center: Vec3(x: pos.x, y: 0, z: pos.z),
                          radius: 0.4 + 1.1 * smoothstep(k * 1.4), rotation: burst.spin + k)
            case (.christmas, false):
                let c = project(pos), r = pixelsPerFoot(pos) * (0.3 + 0.6 * k)
                ctx.setFillColor(rgb(1, 0.85, 0.3, 0.9 * fade))
                ctx.addPath(Self.starPath(center: c, radius: r, points: 4, inner: 0.22, rotation: k * 2))
                ctx.fillPath()
            case (.fourthOfJuly, true):
                ctx.setLineWidth(1.8)
                for i in 0..<14 {
                    let a = burst.spin + CGFloat(i) * .pi * 2 / 14
                    let r0 = 0.15 + 1.3 * smoothstep(k), r1 = 0.45 + 1.6 * smoothstep(k)
                    ctx.setStrokeColor(patriot(i, 0.9 * fade))
                    ctx.move(to: project(Vec3(x: pos.x + cos(a) * r0 / Court.ftPerX, y: 0, z: pos.z + sin(a) * r0 / Court.ftPerZ)))
                    ctx.addLine(to: project(Vec3(x: pos.x + cos(a) * r1 / Court.ftPerX, y: 0, z: pos.z + sin(a) * r1 / Court.ftPerZ)))
                    ctx.strokePath()
                }
            case (.fourthOfJuly, false):
                let c = project(pos), reach = pixelsPerFoot(pos) * (0.2 + 0.9 * smoothstep(k))
                for i in 0..<10 {
                    let a = burst.spin + CGFloat(i) * .pi / 5
                    let p = CGPoint(x: c.x + cos(a) * reach, y: c.y + sin(a) * reach - reach * 0.3 * k)
                    let r = max(0.8, pixelsPerFoot(pos) * 0.06)
                    ctx.setFillColor(i.isMultiple(of: 2) ? rgb(1, 0.85, 0.4, fade) : patriot(i, fade))
                    ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                }
            }
        }
    }

    private func drawGhostling(_ ctx: CGContext, center c: CGPoint, size s: CGFloat, alpha: CGFloat) {
        let body = CGMutablePath()
        body.move(to: CGPoint(x: c.x - s * 0.5, y: c.y - s * 0.55))
        body.addLine(to: CGPoint(x: c.x - s * 0.5, y: c.y + s * 0.05))
        body.addArc(center: CGPoint(x: c.x, y: c.y + s * 0.05), radius: s * 0.5, startAngle: .pi, endAngle: 0, clockwise: true)
        body.addLine(to: CGPoint(x: c.x + s * 0.5, y: c.y - s * 0.55))
        for i in 0..<4 {
            let x0 = c.x + s * 0.5 - CGFloat(i) * s * 0.25
            body.addQuadCurve(to: CGPoint(x: x0 - s * 0.25, y: c.y - s * 0.55),
                              control: CGPoint(x: x0 - s * 0.125, y: c.y - s * (i.isMultiple(of: 2) ? 0.35 : 0.75)))
        }
        body.closeSubpath()
        ctx.setFillColor(rgb(0.95, 0.97, 1, alpha))
        ctx.addPath(body)
        ctx.fillPath()
        ctx.setFillColor(rgb(0.05, 0.02, 0.08, alpha))
        let e = s * 0.1
        ctx.fillEllipse(in: CGRect(x: c.x - s * 0.2 - e, y: c.y + s * 0.05, width: e * 2, height: e * 2.6))
        ctx.fillEllipse(in: CGRect(x: c.x + s * 0.2 - e, y: c.y + s * 0.05, width: e * 2, height: e * 2.6))
        ctx.fillEllipse(in: CGRect(x: c.x - e, y: c.y - s * 0.25, width: e * 2, height: e * 2.4))
    }

    // MARK: Ball costumes

    /// `heading` is the ball's on-screen direction of travel (radians), so the
    /// arrow and rocket fly point-first and the eyeball looks where it's going.
    func drawBall(_ ctx: CGContext, holiday: Holiday, theme: Theme, center p: CGPoint, radius r: CGFloat,
                  spin: CGFloat, heading: CGFloat) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        switch holiday {
        case .valentines: drawArrow(ctx, center: p, radius: r, heading: heading)
        case .halloween: drawEyeball(ctx, theme: theme, center: p, radius: r, spin: spin, heading: heading)
        case .christmas: drawSnowball(ctx, center: p, radius: r, spin: spin)
        case .fourthOfJuly: drawRocket(ctx, center: p, radius: r, heading: heading)
        }
    }

    /// A soft round glow: a radial gradient, far cheaper per frame than a blur.
    private func glow(_ ctx: CGContext, at c: CGPoint, radius: CGFloat,
                      _ r: CGFloat, _ g: CGFloat, _ b: CGFloat, alpha: CGFloat) {
        guard radius > 0, let grad = CGGradient(colorsSpace: RenderCache.sRGB,
                                                colors: [rgb(r, g, b, alpha), rgb(r, g, b, 0)] as CFArray,
                                                locations: [0, 1]) else { return }
        ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: radius, options: [])
    }

    /// Cupid's arrow: wood shaft, pink fletching, and a heart for a point.
    private func drawArrow(_ ctx: CGContext, center p: CGPoint, radius r: CGFloat, heading: CGFloat) {
        let len = max(r * 5, 16)
        glow(ctx, at: p, radius: len * 0.55, 1, 0.35, 0.6, alpha: 0.35)
        ctx.translateBy(x: p.x, y: p.y)
        ctx.rotate(by: heading)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(rgb(0.55, 0.33, 0.16))
        ctx.setLineWidth(max(1, r * 0.3))
        ctx.move(to: CGPoint(x: -len * 0.55, y: 0))
        ctx.addLine(to: CGPoint(x: len * 0.3, y: 0))
        ctx.strokePath()
        let fw = max(1.5, r * 0.75)
        for side: CGFloat in [-1, 1] {
            for k in 0..<2 {
                let x0 = -len * 0.5 + CGFloat(k) * len * 0.1
                ctx.move(to: CGPoint(x: x0 + len * 0.14, y: 0))
                ctx.addLine(to: CGPoint(x: x0, y: side * fw))
                ctx.addLine(to: CGPoint(x: x0 - len * 0.08, y: side * fw))
                ctx.addLine(to: CGPoint(x: x0 + len * 0.04, y: 0))
                ctx.closePath()
                ctx.setFillColor(k == 0 ? rgb(1, 0.45, 0.7) : rgb(1, 0.85, 0.92))
                ctx.fillPath()
            }
        }
        // Rotating a heart by +90 degrees points its tip along +x, the flight.
        let tip = Self.heartPath(center: CGPoint(x: len * 0.33, y: 0), size: max(2.5, r * 0.85), rotation: .pi / 2)
        ctx.setFillColor(rgb(0.95, 0.1, 0.3))
        ctx.addPath(tip)
        ctx.fillPath()
        ctx.setStrokeColor(rgb(1, 0.82, 0.35))
        ctx.setLineWidth(max(0.6, r * 0.12))
        ctx.addPath(tip)
        ctx.strokePath()
    }

    /// A glowing, bloodshot eyeball that stares along its flight.
    private func drawEyeball(_ ctx: CGContext, theme: Theme, center p: CGPoint, radius r: CGFloat,
                             spin: CGFloat, heading: CGFloat) {
        glow(ctx, at: p, radius: r * 2.3, 0.45, 1, 0.3, alpha: 0.45)
        let body = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
        ctx.saveGState()
        ctx.addEllipse(in: body)
        ctx.clip()
        if let shade = CGGradient(colorsSpace: RenderCache.sRGB,
                                  colors: [rgb(1, 1, 0.97), rgb(0.95, 0.92, 0.88), rgb(0.78, 0.66, 0.66)] as CFArray,
                                  locations: [0, 0.55, 1]) {
            let hi = CGPoint(x: p.x - r * 0.3, y: p.y + r * 0.3)
            ctx.drawRadialGradient(shade, startCenter: hi, startRadius: 0, endCenter: p, endRadius: r * 1.05,
                                   options: [.drawsAfterEndLocation])
        }
        ctx.setStrokeColor(rgb(0.85, 0.1, 0.12, 0.75))
        ctx.setLineWidth(max(0.4, r * 0.06))
        for i in 0..<7 {
            let a = CGFloat(i) / 7 * .pi * 2 + spin * 0.15 + 0.4
            let bend = (holidayHash(i, 63) - 0.5) * 0.8
            ctx.move(to: CGPoint(x: p.x + cos(a) * r * 1.02, y: p.y + sin(a) * r * 1.02))
            ctx.addQuadCurve(to: CGPoint(x: p.x + cos(a + bend * 0.5) * r * 0.55, y: p.y + sin(a + bend * 0.5) * r * 0.55),
                             control: CGPoint(x: p.x + cos(a + bend) * r * 0.8, y: p.y + sin(a + bend) * r * 0.8))
        }
        ctx.strokePath()
        ctx.restoreGState()
        // Iris looks ahead, with a nervous twitch from the spin
        let look = CGPoint(x: p.x + cos(heading) * r * 0.32 + cos(spin * 0.7) * r * 0.05,
                           y: p.y + sin(heading) * r * 0.32 + sin(spin * 0.7) * r * 0.05)
        let ir = r * 0.46
        if let iris = CGGradient(colorsSpace: RenderCache.sRGB,
                                 colors: [rgb(1, 0.75, 0.15), rgb(0.85, 0.35, 0.05), rgb(0.35, 0.08, 0.02)] as CFArray,
                                 locations: [0, 0.6, 1]) {
            ctx.saveGState()
            ctx.addEllipse(in: CGRect(x: look.x - ir, y: look.y - ir, width: ir * 2, height: ir * 2))
            ctx.clip()
            ctx.drawRadialGradient(iris, startCenter: look, startRadius: 0, endCenter: look, endRadius: ir, options: [])
            ctx.restoreGState()
        }
        let pr = r * 0.2
        ctx.setFillColor(rgb(0.02, 0.01, 0.02))
        ctx.fillEllipse(in: CGRect(x: look.x - pr, y: look.y - pr * 1.3, width: pr * 2, height: pr * 2.6))
        ctx.setFillColor(rgb(1, 1, 1, 0.9))
        let gr = max(0.5, r * 0.1)
        ctx.fillEllipse(in: CGRect(x: look.x - ir * 0.45 - gr, y: look.y + ir * 0.35 - gr, width: gr * 2, height: gr * 2))
        ctx.setStrokeColor(theme.ballOutline.copy(alpha: 0.6) ?? theme.ballOutline)
        ctx.setLineWidth(max(0.5, r * 0.07))
        ctx.strokeEllipse(in: body)
    }

    /// A packed, slightly lumpy snowball that tumbles with the spin.
    private func drawSnowball(_ ctx: CGContext, center p: CGPoint, radius r: CGFloat, spin: CGFloat) {
        glow(ctx, at: p, radius: r * 2, 0.85, 0.93, 1, alpha: 0.35)
        let n = 12
        let pts = (0..<n).map { i -> CGPoint in
            let a = spin + CGFloat(i) / CGFloat(n) * .pi * 2
            let rr = r * (0.9 + 0.16 * holidayHash(i, 61))
            return CGPoint(x: p.x + cos(a) * rr, y: p.y + sin(a) * rr)
        }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        let lump = CGMutablePath()
        lump.move(to: mid(pts[n - 1], pts[0]))
        for i in 0..<n { lump.addQuadCurve(to: mid(pts[i], pts[(i + 1) % n]), control: pts[i]) }
        lump.closeSubpath()
        ctx.saveGState()
        ctx.addPath(lump)
        ctx.clip()
        if let shade = CGGradient(colorsSpace: RenderCache.sRGB,
                                  colors: [rgb(1, 1, 1), rgb(0.93, 0.96, 1), rgb(0.66, 0.75, 0.90)] as CFArray,
                                  locations: [0, 0.5, 1]) {
            let hi = CGPoint(x: p.x - r * 0.35, y: p.y + r * 0.35)
            ctx.drawRadialGradient(shade, startCenter: hi, startRadius: 0, endCenter: p, endRadius: r * 1.1,
                                   options: [.drawsAfterEndLocation])
        }
        // Packed-snow speckle, turning with the ball
        ctx.setFillColor(rgb(0.62, 0.72, 0.88, 0.7))
        for i in 0..<6 {
            let a = spin + holidayHash(i, 64) * .pi * 2
            let d = r * (0.2 + 0.6 * holidayHash(i, 65))
            let s = max(0.4, r * 0.09)
            ctx.fillEllipse(in: CGRect(x: p.x + cos(a) * d - s, y: p.y + sin(a) * d - s, width: s * 2, height: s * 2))
        }
        ctx.restoreGState()
        ctx.setStrokeColor(rgb(0.55, 0.65, 0.82, 0.7))
        ctx.setLineWidth(max(0.5, r * 0.07))
        ctx.addPath(lump)
        ctx.strokePath()
        let twinkle = 0.5 + 0.5 * sin(time * 6)
        ctx.setFillColor(rgb(1, 1, 1, 0.95))
        ctx.addPath(Self.starPath(center: CGPoint(x: p.x + r * 0.45, y: p.y + r * 0.5),
                                  radius: max(1, r * 0.5 * (0.5 + 0.5 * twinkle)), points: 4, inner: 0.22))
        ctx.fillPath()
    }

    /// A bottle rocket: red body, white band, blue nose cone and a sparking tail.
    private func drawRocket(_ ctx: CGContext, center p: CGPoint, radius r: CGFloat, heading: CGFloat) {
        let len = max(r * 5, 16), bh = max(2.5, r * 0.95)
        let flick = 0.8 + 0.2 * sin(time * 40)
        let tail = CGPoint(x: p.x - cos(heading) * len * 0.45, y: p.y - sin(heading) * len * 0.45)
        glow(ctx, at: tail, radius: len * 0.35 * flick, 1, 0.6, 0.15, alpha: 0.75)
        glow(ctx, at: p, radius: len * 0.5, 1, 0.35, 0.25, alpha: 0.2)
        ctx.translateBy(x: p.x, y: p.y)
        ctx.rotate(by: heading)
        // Guide stick
        ctx.setLineCap(.round)
        ctx.setStrokeColor(rgb(0.6, 0.42, 0.22))
        ctx.setLineWidth(max(0.6, r * 0.14))
        ctx.move(to: CGPoint(x: -len * 1.0, y: -bh * 0.3))
        ctx.addLine(to: CGPoint(x: -len * 0.2, y: -bh * 0.3))
        ctx.strokePath()
        // Fins
        ctx.setFillColor(rgb(0.15, 0.30, 0.85))
        for side: CGFloat in [-1, 1] {
            ctx.move(to: CGPoint(x: -len * 0.42, y: side * bh * 0.45))
            ctx.addLine(to: CGPoint(x: -len * 0.46, y: side * bh * 1.05))
            ctx.addLine(to: CGPoint(x: -len * 0.24, y: side * bh * 0.45))
            ctx.closePath()
        }
        ctx.fillPath()
        // Body, band and nose cone
        let body = CGRect(x: -len * 0.42, y: -bh / 2, width: len * 0.64, height: bh)
        ctx.setFillColor(rgb(0.9, 0.12, 0.18))
        ctx.addPath(CGPath(roundedRect: body, cornerWidth: bh * 0.2, cornerHeight: bh * 0.2, transform: nil))
        ctx.fillPath()
        ctx.setFillColor(rgb(1, 1, 1))
        ctx.fill(CGRect(x: -len * 0.12, y: -bh / 2, width: len * 0.1, height: bh))
        ctx.setFillColor(rgb(0.15, 0.30, 0.85))
        ctx.move(to: CGPoint(x: len * 0.22, y: -bh / 2))
        ctx.addLine(to: CGPoint(x: len * 0.5, y: 0))
        ctx.addLine(to: CGPoint(x: len * 0.22, y: bh / 2))
        ctx.closePath()
        ctx.fillPath()
        ctx.setFillColor(rgb(1, 1, 1, 0.35))
        ctx.fill(CGRect(x: -len * 0.4, y: bh * 0.12, width: len * 0.6, height: bh * 0.2))
        // Sparks spraying from the tail
        for i in 0..<6 {
            let t = (time * 3 + CGFloat(i) / 6).truncatingRemainder(dividingBy: 1)
            let x = -len * 0.45 - t * len * 0.45
            let y = (holidayHash(i, 93) - 0.5) * bh * 2 * t
            let s = max(0.6, r * 0.16 * (1 - t))
            ctx.setFillColor(i.isMultiple(of: 2) ? rgb(1, 0.85, 0.4, 1 - t) : rgb(1, 1, 1, 1 - t))
            ctx.fillEllipse(in: CGRect(x: x - s, y: y - s, width: s * 2, height: s * 2))
        }
    }

    // MARK: Trails

    func drawTrail(_ ctx: CGContext, holiday: Holiday, points: [HolidayTrailPoint]) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        for pt in points {
            let r = pt.radius * pt.frac
            guard r > 0.2 else { continue }
            let c = pt.point
            switch holiday {
            case .valentines:
                guard pt.index.isMultiple(of: 2) else { continue }
                ctx.setFillColor(rgb(1, 0.35, 0.6, 0.55 * pt.frac))
                ctx.addPath(Self.heartPath(center: c, size: r * 0.9))
                ctx.fillPath()
            case .halloween:
                let grow = pt.radius * (1.5 - 0.7 * pt.frac)
                let dx = sin(time * 3 + CGFloat(pt.index) * 0.6) * pt.radius * 0.5
                ctx.setFillColor(rgb(0.5, 1, 0.4, 0.08 + 0.12 * pt.frac))
                ctx.fillEllipse(in: CGRect(x: c.x + dx - grow, y: c.y - grow, width: grow * 2, height: grow * 2))
            case .christmas:
                // Powder puffs shed by the snowball, spreading as they age,
                // with an occasional glint
                let jx = (holidayHash(pt.index, 81) - 0.5) * pt.radius * 1.2
                let jy = (holidayHash(pt.index, 82) - 0.5) * pt.radius * 1.2
                let puff = pt.radius * (0.5 + 0.9 * (1 - pt.frac))
                ctx.setFillColor(rgb(1, 1, 1, 0.08 + 0.30 * pt.frac))
                ctx.fillEllipse(in: CGRect(x: c.x + jx - puff, y: c.y + jy - puff, width: puff * 2, height: puff * 2))
                if pt.index % 4 == 0 {
                    let twinkle = 0.5 + 0.5 * sin(time * 9 + CGFloat(pt.index))
                    ctx.setFillColor(rgb(1, 1, 1, 0.8 * pt.frac))
                    ctx.addPath(Self.starPath(center: CGPoint(x: c.x - jx, y: c.y - jy), radius: r * (0.4 + 0.6 * twinkle),
                                              points: 4, inner: 0.25))
                    ctx.fillPath()
                }
            case .fourthOfJuly:
                for (scale, color) in [(1.35, rgb(1, 0.2, 0.15, 0.22 * pt.frac)), (0.9, rgb(1, 1, 0.95, 0.30 * pt.frac)),
                                       (0.45, rgb(0.3, 0.5, 1, 0.35 * pt.frac))] as [(CGFloat, CGColor)] {
                    let s = r * scale
                    ctx.setFillColor(color)
                    ctx.fillEllipse(in: CGRect(x: c.x - s, y: c.y - s, width: s * 2, height: s * 2))
                }
                if pt.index % 3 == 0 {
                    let jx = (holidayHash(pt.index, 91) - 0.5) * pt.radius * 2.4
                    let jy = (holidayHash(pt.index, 92) - 0.5) * pt.radius * 2.4
                    let s = max(0.6, pt.radius * 0.12)
                    ctx.setFillColor(rgb(1, 0.85, 0.4, pt.frac))
                    ctx.fillEllipse(in: CGRect(x: c.x + jx - s, y: c.y + jy - s, width: s * 2, height: s * 2))
                }
            }
        }
    }
}
