import AppKit
import QuartzCore

// MARK: - Render caches
// Most of the frame changes far less often than the 60 fps display: the
// wallpaper, the court, its lines and the net hold still between turntable
// spins, and the widget cards change at most once a minute. Each is drawn once
// into an offscreen bitmap at device scale and then blitted (or handed to a
// Core Animation layer), instead of being rasterized again every frame.

/// An offscreen bitmap and the view-space rect it covers.
struct CachedImage {
    let image: CGImage
    let rect: CGRect
    let scale: CGFloat
}

enum RenderCache {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Device pixels per view point for `ctx` (1 in the preview harness, the
    /// backing or reduced render scale inside a layer).
    static func deviceScale(of ctx: CGContext) -> CGFloat {
        let t = ctx.userSpaceToDeviceSpaceTransform
        return max(0.05, hypot(t.a, t.b))
    }

    /// Draws `body` into a transparent bitmap covering `rect` (view points) at
    /// `scale` pixels per point. The closure draws in view coordinates, and an
    /// AppKit graphics context is current so text and symbols draw too. (Keep
    /// it premultiplied RGBA even for opaque content: an image without alpha is
    /// converted on every draw into an RGBA bitmap once CG's converted copy is
    /// evicted, which during a spin cost ~10 ms a frame at 4K.)
    static func render(_ rect: CGRect, scale: CGFloat, _ body: (CGContext) -> Void) -> CachedImage? {
        let r = rect.integral
        let w = Int(ceil(r.width * scale)), h = Int(ceil(r.height * scale))
        guard w > 0, h > 0, w <= 16_384, h <= 16_384,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        body(ctx)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage() else { return nil }
        return CachedImage(image: image,
                           rect: CGRect(x: r.minX, y: r.minY,
                                        width: CGFloat(w) / scale, height: CGFloat(h) / scale),
                           scale: scale)
    }

    /// Renders only the soft shadow that `shape` would cast, without the shape:
    /// the shape is drawn far outside the bitmap and the shadow offset brings
    /// its shadow back in. `offset` and `blur` are in view points, like
    /// `CGContext.setShadow` in a view. Drawing the result at a fraction of
    /// device scale costs a fraction of a full-resolution blur and is visually
    /// the same, because the blur removes the detail the lower resolution loses.
    static func shadow(of shape: CGPath, offset: CGSize, blur: CGFloat, color: CGColor,
                       scale: CGFloat) -> CachedImage? {
        let box = shape.boundingBoxOfPath
        let margin = blur * 1.5 + 2
        let area = box.offsetBy(dx: offset.width, dy: offset.height).insetBy(dx: -margin, dy: -margin)
        let shift = area.width + box.width + margin * 4
        return render(area, scale: scale) { ctx in
            // Shadow parameters are in the bitmap's base (pixel) space.
            ctx.setShadow(offset: CGSize(width: (offset.width - shift) * scale, height: offset.height * scale),
                          blur: blur * scale, color: color)
            ctx.translateBy(x: shift, y: 0)
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.addPath(shape)
            ctx.fillPath()
        }
    }

    /// Renders only the glow that `body`'s drawing would cast as one group (a
    /// transparency layer with a shadow), without the drawing itself: the
    /// group is drawn in a second bitmap half to the right and its shadow is
    /// offset back into the left half, which is kept. `area` must hold the
    /// drawing and its glow; `blur` is in view points.
    static func glow(_ area: CGRect, blur: CGFloat, color: CGColor, scale: CGFloat,
                     _ body: (CGContext) -> Void) -> CachedImage? {
        let r = area.integral
        let shift = r.width
        guard let both = render(CGRect(x: r.minX, y: r.minY, width: r.width * 2, height: r.height),
                                scale: scale, { ctx in
            ctx.setShadow(offset: CGSize(width: -shift * scale, height: 0), blur: blur * scale, color: color)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.translateBy(x: shift, y: 0)
            body(ctx)
            ctx.endTransparencyLayer()
        }) else { return nil }
        let w = Int(ceil(r.width * scale))
        guard let image = both.image.cropping(to: CGRect(x: 0, y: 0, width: w, height: both.image.height))
        else { return nil }
        return CachedImage(image: image,
                           rect: CGRect(x: r.minX, y: r.minY, width: CGFloat(w) / scale, height: both.rect.height),
                           scale: scale)
    }

    /// The part of `cached` that covers `area` (view points), widened to whole
    /// device pixels. The pixels are shared, not copied: an overlay drawn into
    /// a wide bitmap is cropped to what it drew, so its layer composites (and
    /// its image uploads) only that.
    static func crop(_ cached: CachedImage, to area: CGRect) -> CachedImage {
        let r = cached.rect, s = cached.scale
        let w = CGFloat(cached.image.width), h = CGFloat(cached.image.height)
        let x0 = max(0, ((area.minX - r.minX) * s).rounded(.down))
        let x1 = min(w, ((area.maxX - r.minX) * s).rounded(.up))
        let y0 = max(0, ((r.maxY - area.maxY) * s).rounded(.down))   // from the top
        let y1 = min(h, ((r.maxY - area.minY) * s).rounded(.up))
        guard x1 > x0, y1 > y0,
              let image = cached.image.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        else { return cached }
        return CachedImage(image: image,
                           rect: CGRect(x: r.minX + x0 / s, y: r.maxY - y1 / s,
                                        width: (x1 - x0) / s, height: (y1 - y0) / s),
                           scale: s)
    }

    static func draw(_ cached: CachedImage, in ctx: CGContext, alpha: CGFloat = 1) {
        guard alpha > 0 else { return }
        if alpha < 1 {
            ctx.saveGState()
            ctx.setAlpha(alpha)
            ctx.draw(cached.image, in: cached.rect)
            ctx.restoreGState()
        } else {
            ctx.draw(cached.image, in: cached.rect)
        }
    }
}

/// A cached image a window shows as its own Core Animation layer, placed and
/// faded per frame by the compositor instead of being drawn into a layer.
/// Without a window (the preview harness, tests) the same content is drawn
/// in its pass.
struct CompositeSprite {
    /// Where the sprite stacks among the view's layers (`zPosition`).
    enum Band {
        case underSky     // above the background, under the sky layer
        case overSky      // above the sky layer, under the court
        case underCourt   // above the over-sky sprites, under the court surface
        case floorArt     // above the court surface and floor layer, under the line glow
        case underLines   // above the court surface and floor art, under the lines

        var zPosition: CGFloat {
            switch self {
            case .underSky: return -9
            case .overSky: return -7
            case .underCourt: return -6.5
            case .floorArt: return -4.8
            case .underLines: return -4.5
            }
        }
    }
    let id: String
    let image: CachedImage
    let frame: CGRect
    let opacity: CGFloat
    let band: Band
    /// Orders sprites within a band (added to its `zPosition`).
    var zBias: CGFloat = 0
    /// When set, the layer is the image's own size at the origin, mapped by
    /// this transform (`frame` is ignored): a court-space image the compositor
    /// warps onto the projected court (`RenderCache.quadTransform`).
    var transform: CATransform3D?
}

extension RenderCache {
    /// The layer transform that maps a `size` rectangle at the origin onto
    /// `corners` (the images of its bottom-left, bottom-right, top-right and
    /// top-left corners), or nil for a degenerate quad. Any four points in
    /// general position are a projective image of a rectangle, so this is the
    /// same mapping as Core Image's CIPerspectiveTransform, as a 3x3 homography
    /// written into a CATransform3D (row vectors: x' = (x m11 + y m21 + m41) / w).
    static func quadTransform(size: CGSize, to corners: [CGPoint]) -> CATransform3D? {
        guard corners.count == 4, size.width > 0, size.height > 0 else { return nil }
        let p0 = corners[0], p1 = corners[1], p2 = corners[2], p3 = corners[3]
        // Unit square to quad (Heckbert): (0,0)→p0, (1,0)→p1, (1,1)→p2, (0,1)→p3.
        let dx1 = p1.x - p2.x, dx2 = p3.x - p2.x, dx3 = p0.x - p1.x + p2.x - p3.x
        let dy1 = p1.y - p2.y, dy2 = p3.y - p2.y, dy3 = p0.y - p1.y + p2.y - p3.y
        var g: CGFloat = 0, h: CGFloat = 0
        if dx3 != 0 || dy3 != 0 {
            let den = dx1 * dy2 - dx2 * dy1
            guard abs(den) > 1e-12 else { return nil }
            g = (dx3 * dy2 - dx2 * dy3) / den
            h = (dx1 * dy3 - dx3 * dy1) / den
        }
        let a = p1.x - p0.x + g * p1.x, b = p3.x - p0.x + h * p3.x
        let d = p1.y - p0.y + g * p1.y, e = p3.y - p0.y + h * p3.y
        let w = size.width, ht = size.height
        guard [a, b, d, e, g, h].allSatisfy({ $0.isFinite }) else { return nil }
        var t = CATransform3DIdentity
        t.m11 = a / w;  t.m12 = d / w;  t.m14 = g / w
        t.m21 = b / ht; t.m22 = e / ht; t.m24 = h / ht
        t.m41 = p0.x;   t.m42 = p0.y;   t.m44 = 1
        return t
    }

    /// Where `quadTransform`'s matrix sends a point of the layer (for tests).
    static func apply(_ t: CATransform3D, to p: CGPoint) -> CGPoint {
        let w = p.x * t.m14 + p.y * t.m24 + t.m44
        return CGPoint(x: (p.x * t.m11 + p.y * t.m21 + t.m41) / w,
                       y: (p.x * t.m12 + p.y * t.m22 + t.m42) / w)
    }
}

/// One cached image and the key it was drawn for. A class, so a slot stored on
/// the view can be filled from a closure that also reads the view.
final class ImageSlot<Key: Equatable> {
    private var key: Key?
    private var cached: CachedImage?
    private var lastRequested: Key?
    private var lastRequestChanged = false
    /// True while the last request returned nil because its key keeps
    /// changing (`settle`): the caller is drawing directly, frame by frame.
    private(set) var bypassed = false

    /// The image for `key`, drawn by `make` when the key changed. With
    /// `settle`, a key that changed on this request and the one before returns
    /// nil so the caller draws directly: while the camera spins or zooms the key
    /// changes every frame, and caching would only add a copy. A single change
    /// (the first frame, a resize, a new appearance) is cached at once, so a
    /// still scene draws the same pixels on every frame.
    func image(for key: Key, settle: Bool = false, make: () -> CachedImage?) -> CachedImage? {
        let changed = lastRequested != nil && lastRequested != key
        defer {
            lastRequested = key
            lastRequestChanged = changed
        }
        if let cached, self.key == key {
            bypassed = false
            return cached
        }
        if settle && changed && lastRequestChanged {
            bypassed = true
            return nil
        }
        bypassed = false
        cached = make()
        self.key = key
        return cached
    }

    /// Puts an image made elsewhere (off the main thread, ahead of time) in
    /// the slot, as if `make` had drawn it for `key`.
    func store(_ image: CachedImage, for key: Key) {
        self.key = key
        cached = image
    }

    func clear() {
        key = nil
        cached = nil
        lastRequested = nil
        lastRequestChanged = false
        bypassed = false
    }
}

// MARK: - Adaptive render scale

/// Watches how long the per-frame drawing takes and how often frames arrive,
/// and picks the resolution of the moving scene. Every session starts at full
/// resolution; a Mac that keeps up never leaves it, and one that can't (for
/// example an older Mac driving a 4K TV) steps down until it holds 60 fps.
struct FrameGovernor {
    /// Fractions of the display's backing scale.
    static let levels: [CGFloat] = [1.0, 0.85, 0.75, 0.67, 0.5]
    /// Never draw the scene with fewer than this many pixel rows.
    static let minimumRows: CGFloat = 1080

    private(set) var level = 0
    private(set) var renderMs: Double = 0      // moving average of the draw passes
    private(set) var intervalMs: Double = 1000.0 / 60
    var budgetMs: Double = 1000.0 / 60
    var pinnedFull = false {
        didSet { if pinnedFull { level = 0 } }
    }
    private var overSince: Double?
    private var underSince: Double?
    private var lastChange: Double = -.infinity
    private var lastFrame: Double?

    var fraction: CGFloat { Self.levels[level] }

    /// The lowest level allowed for a scene `pixelRows` tall at full scale.
    static func deepestLevel(pixelRows: CGFloat) -> Int {
        var deepest = 0
        for (i, f) in levels.enumerated() where pixelRows * f >= minimumRows - 0.5 { deepest = i }
        return deepest
    }

    /// Records the drawing time of one frame. `now` is in seconds.
    mutating func record(drawMs: Double) {
        renderMs += (drawMs - renderMs) * 0.1
    }

    /// Records a frame tick and returns true when the level changed.
    mutating func tick(now: Double, pixelRows: CGFloat) -> Bool {
        if let lastFrame {
            // Ignore long gaps (sleep, the saver being hidden) so one stall
            // doesn't read as a slow Mac.
            let gap = (now - lastFrame) * 1000
            if gap < 250 { intervalMs += (gap - intervalMs) * 0.1 }
        }
        lastFrame = now
        let deepest = pinnedFull ? 0 : Self.deepestLevel(pixelRows: pixelRows)
        if level > deepest { level = deepest; lastChange = now; return true }
        guard !pinnedFull else { return false }

        // Step down only when frames are being missed, or the drawing alone
        // nearly fills the frame budget: a Mac holding 60 fps keeps full
        // resolution. Step up only with room for the biggest level change
        // (0.5 -> 0.67 is 1.8x the pixels; 0.45 x 1.8 stays under 0.9).
        let over = intervalMs > budgetMs * 1.15 || renderMs > budgetMs * 0.90
        let under = renderMs < budgetMs * 0.45 && intervalMs < budgetMs * 1.08
        overSince = over ? (overSince ?? now) : nil
        underSince = under ? (underSince ?? now) : nil
        guard now - lastChange >= 3 else { return false }
        if let since = overSince, now - since >= 1, level < deepest {
            level += 1
        } else if let since = underSince, now - since >= 5, level > 0 {
            level -= 1
        } else {
            return false
        }
        lastChange = now
        overSince = nil
        underSince = nil
        return true
    }
}

/// Draws a Core Animation layer with a closure. Implicit animations are off:
/// every property change is a new frame, not a transition.
final class LayerPainter: NSObject, CALayerDelegate {
    var paint: ((CGContext) -> Void)?

    func draw(_ layer: CALayer, in ctx: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        paint?(ctx)
        NSGraphicsContext.restoreGraphicsState()
    }

    func action(for layer: CALayer, forKey event: String) -> CAAction? { NSNull() }
}

extension CALayer {
    /// Turns off the implicit animations Core Animation adds to property changes.
    func disableImplicitAnimations() {
        actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(),
                   "frame": NSNull(), "opacity": NSNull(), "hidden": NSNull(),
                   "contentsScale": NSNull(), "sublayers": NSNull()]
    }
}

// MARK: - Profiling

/// Regions of the frame the benchmark can time on their own. Spans may nest
/// (the holiday sky contains its fog; the court contains its shadow
/// when it is drawn directly; paddles contain their shadow and sprite draws),
/// so they don't add up to the pass totals.
enum RenderSpan: Int, CaseIterable {
    case background, holidaySky, holidayFog, skySprites, weather, ghosts
    case courtImages, court, courtShadow, floorArt, courtLines, candyCane
    case bursts, ballShadow, trail, halos, paddles, paddleShadow, paddleSprite, ball, net, netDecor
    case overlayKeys, overlayRail, overlayRailShadow, overlayRows, overlayScore, overlayClock, overlayScanlines

    var label: String {
        switch self {
        case .background: return "background"
        case .holidaySky: return "holiday-sky"
        case .holidayFog: return "fog"
        case .skySprites: return "sky-sprites"
        case .weather: return "weather"
        case .ghosts: return "ghosts"
        case .courtImages: return "court-images"
        case .court: return "court"
        case .courtShadow: return "court-shadow"
        case .floorArt: return "floor-art"
        case .courtLines: return "lines"
        case .candyCane: return "candy-cane"
        case .bursts: return "bursts"
        case .ballShadow: return "ball-shadow"
        case .trail: return "trail"
        case .halos: return "halos"
        case .paddles: return "paddles"
        case .paddleShadow: return "paddle-shadow"
        case .paddleSprite: return "paddle-sprite"
        case .ball: return "ball"
        case .net: return "net"
        case .netDecor: return "net-decor"
        case .overlayKeys: return "overlay-keys"
        case .overlayRail: return "overlay-rail"
        case .overlayRailShadow: return "overlay-rail-shadow"
        case .overlayRows: return "overlay-rows"
        case .overlayScore: return "overlay-score"
        case .overlayClock: return "overlay-clock"
        case .overlayScanlines: return "overlay-scanlines"
        }
    }
}

/// Accumulates the time spent in each `RenderSpan`. Off unless the benchmark
/// turns it on; disabled, a span costs one branch.
enum RenderProfiler {
    static var enabled = false
    private(set) static var totalNs = [UInt64](repeating: 0, count: RenderSpan.allCases.count)

    @inline(__always)
    static func measure<T>(_ span: RenderSpan, _ body: () throws -> T) rethrows -> T {
        guard enabled else { return try body() }
        let start = DispatchTime.now().uptimeNanoseconds
        defer { totalNs[span.rawValue] &+= DispatchTime.now().uptimeNanoseconds &- start }
        return try body()
    }

    static func reset() {
        for i in totalNs.indices { totalNs[i] = 0 }
    }
}
