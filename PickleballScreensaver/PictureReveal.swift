import AppKit
import CoreImage
import ImageIO

/// Picture Reveal: a photo hidden under the court surface. The ball's ground
/// track erases the cover in soft stripes during live play; each finished game
/// shows the whole picture, and the next game starts covered with a new photo.
///
/// All state lives in court space (x ∈ -1...1 across, z ∈ 0...1 along), so the
/// picture follows the turntable spin and lob zoom. Drawing warps the masked
/// photo onto the projected court with Core Image and caches the result until
/// the mask, the photo, or the projection changes.
final class PictureReveal {
    static let photoSize = (width: 640, height: 1408)      // 20:44, court proportions
    static let maskPixelsPerFoot: CGFloat = 16
    static let maskSize = (width: 320, height: 704)        // 20 ft × 44 ft at 16 px/ft
    static let brushFeet: CGFloat = 2                      // eraser width
    static let publishInterval: CGFloat = 1 / 20           // max mask refresh rate for drawing
    static let finaleDuration: CGFloat = 1.5
    static let crossFadeDuration: CGFloat = 0.6

    private let mask: CGContext
    private(set) var maskRevision = 0
    private var maskDirty = false
    private var sincePublish: CGFloat = 0
    private var lastPoint: CGPoint?
    private var lastFrame: Int?
    private var lastGames: Int?

    /// Photo currently under the court (court-space, `photoSize`).
    private(set) var photo: CGImage?
    private var photoID = 0
    private var photoCI: CIImage?
    /// Next photo to show once the current game's finale ends.
    private var queued: CGImage?
    /// The bundled stand-in is showing; a downloaded photo replaces it as
    /// soon as one arrives, if the cover is still untouched.
    private(set) var usingFallback = false
    /// True once this cover has been scratched.
    private(set) var hasRevealed = false

    /// 0...1 while the end-of-game full reveal is showing, nil otherwise.
    private(set) var finale: CGFloat?
    /// Previous photo fading out after a swap, with its remaining time.
    private var outgoing: (image: CIImage, cg: CGImage, id: Int, remaining: CGFloat)?

    private lazy var ciContext = CIContext(options: [.cacheIntermediates: false])
    /// The corners of the last draw, and whether they had just changed then:
    /// two changes in a row mean the camera is moving (spin, lob zoom).
    private var lastCorners: [CGPoint]?
    private var cornersChanged = false
    /// Pixels per point the last draw warped at (half the device scale while
    /// the camera moves).
    private(set) var warpScale: CGFloat?
    private var revealedCache: (key: CacheKey, image: CGImage, rect: CGRect)?
    private var fullCache: [Int: (key: CacheKey, image: CGImage, rect: CGRect)] = [:]
    /// The scratched-through photo in court space, for a window's layers.
    private var maskedCache: (photo: Int, mask: Int, image: CGImage)?

    private struct CacheKey: Equatable {
        let corners: [CGPoint]
        let scale: CGFloat
        let photo: Int
        let mask: Int
    }

    init() {
        mask = CGContext(data: nil, width: Self.maskSize.width, height: Self.maskSize.height,
                         bitsPerComponent: 8, bytesPerRow: Self.maskSize.width,
                         space: CGColorSpaceCreateDeviceGray(),
                         bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        mask.setLineCap(.round)
        mask.setLineJoin(.round)
        clearMask()
    }

    /// Wants a photo: nothing is showing yet, or no photo is queued for the
    /// next game.
    var wantsPhoto: Bool { photo == nil || queued == nil }

    /// Offer a decoded photo of any size. It shows immediately when nothing
    /// (or only the untouched fallback) is showing; otherwise it is queued for
    /// the next game.
    func offer(_ image: CGImage, isFallback: Bool = false) {
        guard let prepared = Self.courtSpace(image) else { return }
        if photo == nil || (usingFallback && !isFallback && !hasRevealed && finale == nil) {
            setPhoto(prepared)
            usingFallback = isFallback
        } else if !isFallback {
            queued = prepared
        }
    }

    /// Clears the cover and game tracking (appearance change, reseed, format
    /// change). The current photo is kept.
    func reset() {
        clearMask()
        lastPoint = nil
        lastFrame = nil
        lastGames = nil
        finale = nil
        outgoing = nil
        sincePublish = 0
        revealedCache = nil
        fullCache.removeAll()
        maskedCache = nil
        lastCorners = nil
        cornersChanged = false
        warpScale = nil
    }

    /// Drops every image associated with the current source. Used when the
    /// user changes Photos albums/folders so old personal content cannot
    /// remain queued after the source is gone.
    func clearPhotoSource() {
        photo = nil
        photoID += 1
        photoCI = nil
        queued = nil
        usingFallback = false
        outgoing = nil
        revealedCache = nil
        fullCache.removeAll()
        reset()
    }

    func update(frame: ArtFrame, dt: CGFloat) {
        guard lastFrame != frame.number else { return }
        lastFrame = frame.number

        if var fade = outgoing {
            fade.remaining -= dt
            outgoing = fade.remaining > 0 ? fade : nil
        }
        if let games = lastGames, games != frame.games, finale == nil {
            finale = 0
            lastPoint = nil
        }
        lastGames = frame.games
        if let progress = finale {
            // Hold the full picture until the next game's first contact.
            finale = min(1, progress + dt / Self.finaleDuration)
            let contact = frame.events.contains { if case .contact = $0 { return true }; return false }
            if contact && finale! >= 1 { startNextGame() } else { return }
        }

        if frame.live {
            let point = maskPoint(frame.ball)
            erase(from: lastPoint ?? point, to: point)
            lastPoint = point
        } else {
            lastPoint = nil
        }
        sincePublish += dt
        if maskDirty && sincePublish >= Self.publishInterval {
            maskRevision += 1
            maskDirty = false
            sincePublish = 0
        }
    }

    /// Fraction of the court that has been uncovered (0...1).
    var coverage: CGFloat {
        guard let data = mask.data else { return 0 }
        let bytes = data.bindMemory(to: UInt8.self, capacity: mask.bytesPerRow * mask.height)
        var revealed = 0
        for row in 0..<mask.height {
            for col in 0..<mask.width where bytes[row * mask.bytesPerRow + col] > 127 { revealed += 1 }
        }
        return CGFloat(revealed) / CGFloat(mask.width * mask.height)
    }

    // MARK: Drawing

    /// Draws the uncovered picture on the court. `corners` are the projected
    /// court corners in view points: near-left, near-right, far-right, far-left.
    func draw(_ ctx: CGContext, corners: [CGPoint], scale deviceScale: CGFloat) {
        guard corners.count == 4 else { return }
        // While the camera moves every frame is a new warp (a Core Image render
        // and a read back). Render those at half resolution, a quarter of the
        // pixels: in motion the softer picture doesn't show. Once the camera
        // holds still the warp is redrawn at full resolution and cached.
        let changed = lastCorners != nil && lastCorners != corners
        let moving = changed && cornersChanged
        lastCorners = corners
        cornersChanged = changed
        let scale = moving ? deviceScale / 2 : deviceScale
        warpScale = scale
        if let fade = outgoing {
            let alpha = smoothstep(fade.remaining / Self.crossFadeDuration)
            if alpha >= 1.0 / 255,
               let full = warped(fade.image, id: fade.id, maskRevision: -1, corners: corners, scale: scale,
                                 masked: false) {
                drawWarped(ctx, full, alpha: alpha)
            }
        }
        guard let photoCI else { return }
        if hasRevealed,
           let revealed = warped(photoCI, id: photoID, maskRevision: maskRevision,
                                 corners: corners, scale: scale, masked: true) {
            drawWarped(ctx, revealed, alpha: 1)
        }
        if let progress = finale, progress > 0,
           let full = warped(photoCI, id: photoID, maskRevision: -1, corners: corners, scale: scale, masked: false) {
            drawWarped(ctx, full, alpha: smoothstep(progress))
        }
    }

    // MARK: Composited (a window)

    /// The court-space images a window shows as layers that Core Animation
    /// maps onto the court (`RenderCache.quadTransform`), back to front with
    /// their opacities: the outgoing photo while it fades, the scratched-through
    /// photo, and the full photo during a game's finale. The GPU then does the
    /// perspective warp `draw` does with Core Image, so a moving camera costs no
    /// CPU; only a changed mask (at most 20 times a second) is recomposed, flat.
    func layerImages() -> [(id: String, image: CGImage, alpha: CGFloat)] {
        var layers: [(id: String, image: CGImage, alpha: CGFloat)] = []
        if let fade = outgoing {
            let alpha = smoothstep(fade.remaining / Self.crossFadeDuration)
            if alpha >= 1.0 / 255 { layers.append(("reveal-out", fade.cg, alpha)) }
        }
        guard let photo else { return layers }
        if hasRevealed, let masked = maskedPhoto(photo) {
            layers.append(("reveal", masked, 1))
        }
        if let progress = finale, progress > 0 {
            layers.append(("reveal-full", photo, smoothstep(progress)))
        }
        return layers
    }

    /// The photo where the mask is uncovered, transparent elsewhere.
    private func maskedPhoto(_ photo: CGImage) -> CGImage? {
        if let cached = maskedCache, cached.photo == photoID, cached.mask == maskRevision {
            return cached.image
        }
        let rect = CGRect(x: 0, y: 0, width: photo.width, height: photo.height)
        guard let maskImage = mask.makeImage(),
              let ctx = CGContext(data: nil, width: photo.width, height: photo.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: photo.colorSpace ?? RenderCache.sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // A gray image without alpha clips by its samples, as CIBlendWithMask
        // uses the mask's luminance; it is scaled up smoothly to the photo.
        ctx.interpolationQuality = .medium
        ctx.clip(to: rect, mask: maskImage)
        ctx.draw(photo, in: rect)
        guard let image = ctx.makeImage() else { return nil }
        maskedCache = (photoID, maskRevision, image)
        return image
    }

    private func drawWarped(_ ctx: CGContext, _ warped: (image: CGImage, rect: CGRect), alpha: CGFloat) {
        guard alpha > 0 else { return }
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.interpolationQuality = .medium
        ctx.draw(warped.image, in: warped.rect)
        ctx.restoreGState()
    }

    private func warped(_ source: CIImage, id: Int, maskRevision revision: Int, corners: [CGPoint],
                        scale: CGFloat, masked: Bool) -> (image: CGImage, rect: CGRect)? {
        let key = CacheKey(corners: corners, scale: scale, photo: id, mask: revision)
        if masked, let cached = revealedCache, cached.key == key { return (cached.image, cached.rect) }
        if !masked, let cached = fullCache[id], cached.key == key { return (cached.image, cached.rect) }

        var image = source
        if masked, let maskImage = mask.makeImage() {
            let maskCI = CIImage(cgImage: maskImage).transformed(by: CGAffineTransform(
                scaleX: source.extent.width / CGFloat(Self.maskSize.width),
                y: source.extent.height / CGFloat(Self.maskSize.height)))
            image = source.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(),
                kCIInputMaskImageKey: maskCI,
            ]).cropped(to: source.extent)
        }
        func vector(_ p: CGPoint) -> CIVector { CIVector(x: p.x * scale, y: p.y * scale) }
        let output = image.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputBottomLeft": vector(corners[0]),
            "inputBottomRight": vector(corners[1]),
            "inputTopRight": vector(corners[2]),
            "inputTopLeft": vector(corners[3]),
        ])
        let extent = output.extent.integral
        guard !extent.isEmpty, extent.width.isFinite, extent.height.isFinite,
              let cg = ciContext.createCGImage(output, from: extent) else { return nil }
        let rect = CGRect(x: extent.minX / scale, y: extent.minY / scale,
                          width: extent.width / scale, height: extent.height / scale)
        if masked {
            revealedCache = (key, cg, rect)
        } else {
            fullCache = fullCache.filter { $0.key == photoID || $0.key == outgoing?.id }
            fullCache[id] = (key, cg, rect)
        }
        return (cg, rect)
    }

    // MARK: Internals

    private func startNextGame() {
        if let photoCI, let photo { outgoing = (photoCI, photo, photoID, Self.crossFadeDuration) }
        finale = nil
        clearMask()
        lastPoint = nil
        if let next = queued {
            queued = nil
            setPhoto(next)
            usingFallback = false
        }
    }

    private func setPhoto(_ image: CGImage) {
        photo = image
        photoID += 1
        photoCI = CIImage(cgImage: image)
        revealedCache = nil
    }

    private func clearMask() {
        mask.setFillColor(gray: 0, alpha: 1)
        mask.fill(CGRect(x: 0, y: 0, width: mask.width, height: mask.height))
        hasRevealed = false
        maskDirty = false
        maskRevision += 1
    }

    private func maskPoint(_ ball: Vec3) -> CGPoint {
        CGPoint(x: (ball.x + 1) / 2 * CGFloat(Self.maskSize.width),
                y: ball.z * CGFloat(Self.maskSize.height))
    }

    private func erase(from a: CGPoint, to b: CGPoint) {
        let bounds = CGRect(x: 0, y: 0, width: mask.width, height: mask.height)
        let width = Self.brushFeet * Self.maskPixelsPerFoot
        // Skip segments entirely off the court (apron, out balls).
        guard bounds.insetBy(dx: -width, dy: -width).contains(a) ||
              bounds.insetBy(dx: -width, dy: -width).contains(b) else { return }
        mask.saveGState()
        // Lighten keeps overlapping segments from building up beads at joints.
        mask.setBlendMode(.lighten)
        mask.setShadow(offset: .zero, blur: width * 0.35, color: CGColor(gray: 1, alpha: 1))
        mask.setStrokeColor(gray: 1, alpha: 1)
        mask.setLineWidth(width * 0.7)
        mask.move(to: a)
        mask.addLine(to: b == a ? CGPoint(x: b.x + 0.01, y: b.y) : b)
        mask.strokePath()
        mask.restoreGState()
        if bounds.contains(b) || bounds.contains(a) { hasRevealed = true }
        maskDirty = true
    }

    /// Aspect-fills any image into a court-proportioned bitmap.
    static func courtSpace(_ image: CGImage) -> CGImage? {
        let w = photoSize.width, h = photoSize.height
        guard image.width > 0, image.height > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        let s = max(CGFloat(w) / iw, CGFloat(h) / ih)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: (CGFloat(w) - iw * s) / 2, y: (CGFloat(h) - ih * s) / 2,
                                   width: iw * s, height: ih * s))
        return ctx.makeImage()
    }
}

// MARK: - Random photos from picsum.photos (no API key)

protocol PictureProviding: AnyObject {
    var sourceUnavailable: Bool { get }
    func takeNext() -> CGImage?
    func updateIfNeeded()
    /// True once after the provider's images stopped being valid (for example
    /// the Photos album was removed), so the view drops photos already shown or queued.
    func takeClearRequest() -> Bool
}

extension PictureProviding {
    func takeClearRequest() -> Bool { false }
}

final class PictureProvider: PictureProviding {
    let sourceUnavailable = false
    static let maxBytes = 8 * 1024 * 1024
    private(set) var ready: CGImage?
    private var nextFetch: TimeInterval = 0
    private var inFlight = false
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    /// Hands over the prefetched photo, if any, and starts fetching another.
    func takeNext() -> CGImage? {
        defer { ready = nil }
        return ready
    }

    func updateIfNeeded() {
        guard ready == nil, !inFlight else { return }
        let now = Date().timeIntervalSinceReferenceDate
        guard now >= nextFetch else { return }
        inFlight = true
        let size = PictureReveal.photoSize
        // A random seed per request gives a different photo each time.
        let seed = UUID().uuidString.prefix(12)
        guard let url = URL(string: "https://picsum.photos/seed/\(seed)/\(size.width)/\(size.height)") else {
            inFlight = false
            return
        }
        session.dataTask(with: url) { [weak self] data, response, _ in
            var image: CGImage?
            if let data, data.count <= PictureProvider.maxBytes,
               (response as? HTTPURLResponse)?.statusCode == 200,
               let source = CGImageSourceCreateWithData(data as CFData, nil) {
                image = CGImageSourceCreateImageAtIndex(source, 0,
                    [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlight = false
                if let image {
                    self.ready = image
                } else {
                    self.nextFetch = Date().timeIntervalSinceReferenceDate + 120
                }
            }
        }.resume()
    }
}
