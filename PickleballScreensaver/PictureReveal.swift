import AppKit
import CoreImage
import ImageIO
import Photos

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
    private var outgoing: (image: CIImage, id: Int, remaining: CGFloat)?

    private lazy var ciContext = CIContext(options: [.cacheIntermediates: false])
    private var revealedCache: (key: CacheKey, image: CGImage, rect: CGRect)?
    private var fullCache: [Int: (key: CacheKey, image: CGImage, rect: CGRect)] = [:]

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
    func draw(_ ctx: CGContext, corners: [CGPoint], scale: CGFloat) {
        guard corners.count == 4 else { return }
        if let fade = outgoing,
           let full = warped(fade.image, id: fade.id, maskRevision: -1, corners: corners, scale: scale, masked: false) {
            drawWarped(ctx, full, alpha: smoothstep(fade.remaining / Self.crossFadeDuration))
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
        if let photoCI { outgoing = (photoCI, photoID, Self.crossFadeDuration) }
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

final class PhotosPictureProvider: PictureProviding {
    static let maxPixelSize = 2048
    private static let retryDelay: TimeInterval = 30

    private(set) var ready: CGImage?
    private(set) var statusMessage: String
    private var identifiers: [String]
    private var nextIndex = 0
    private var inFlight = false
    private var loaded = false
    private var nextAttemptAt: TimeInterval = 0
    private let imageManager = PHImageManager.default()
    private let decodeQueue = DispatchQueue(label: "com.pickleball.screensaver.photos", qos: .utility)

    var sourceUnavailable: Bool { loaded && identifiers.isEmpty }

    init(albumIdentifier: String) {
        identifiers = []
        statusMessage = "Loading the selected Photos album…"
        decodeQueue.async { [weak self] in
            let result = PHAssetCollection.fetchAssetCollections(
                withLocalIdentifiers: [albumIdentifier], options: nil
            )
            var loaded: [String] = []
            var message = "The selected Photos album is no longer available."
            if let album = result.firstObject {
                let options = PHFetchOptions()
                options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                let assets = PHAsset.fetchAssets(in: album, options: options)
                loaded = (0..<assets.count).compactMap { index in
                    let asset = assets.object(at: index)
                    return asset.mediaType == .image ? asset.localIdentifier : nil
                }
                loaded.shuffle()
                message = loaded.isEmpty
                    ? "The selected Photos album has no still images."
                    : "\(loaded.count) Photos library image\(loaded.count == 1 ? "" : "s") ready."
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.identifiers = loaded
                self.loaded = true
                self.statusMessage = message
            }
        }
    }

    func takeNext() -> CGImage? {
        defer { ready = nil }
        return ready
    }

    func updateIfNeeded() {
        guard ready == nil, !inFlight, !identifiers.isEmpty else { return }
        let now = Date().timeIntervalSinceReferenceDate
        guard now >= nextAttemptAt else { return }
        inFlight = true
        let identifier = identifiers[nextIndex]
        nextIndex = (nextIndex + 1) % identifiers.count
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard let asset = assets.firstObject else {
            identifiers.removeAll { $0 == identifier }
            nextIndex %= max(1, identifiers.count)
            inFlight = false
            statusMessage = "A selected photo was removed from the Photos library."
            return
        }

        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false
        options.resizeMode = .fast
        options.deliveryMode = .highQualityFormat
        imageManager.requestImageDataAndOrientation(for: asset, options: options) {
            [weak self] data, _, _, info in
            guard let self else { return }
            if let info, (info[PHImageCancelledKey] as? NSNumber)?.boolValue == true {
                DispatchQueue.main.async {
                    self.scheduleRetry("A Photos image request was canceled.")
                }
                return
            }
            guard let data else {
                DispatchQueue.main.async {
                    self.scheduleRetry("A selected photo could not be read.")
                }
                return
            }
            self.decodeQueue.async {
                let image = Self.decode(data)
                DispatchQueue.main.async {
                    self.inFlight = false
                    if let image {
                        self.ready = image
                        self.nextAttemptAt = 0
                    } else {
                        self.scheduleRetry("A selected photo could not be decoded.")
                    }
                }

            }
        }
    }

    private func scheduleRetry(_ message: String) {
        inFlight = false
        nextAttemptAt = Date().timeIntervalSinceReferenceDate + Self.retryDelay
        statusMessage = message
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary
        )
    }
}
