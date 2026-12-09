import AppKit

enum ArtEvent {
    case contact(position: Vec3, facing: CGFloat)
    case bounce(Vec3)
}

struct ArtFrame {
    let number: Int
    let events: [ArtEvent]
    let ball: Vec3
    let live: Bool
    let games: Int
}

struct ArtPulse {
    let position: Vec3
    let facing: CGFloat
    var age: CGFloat = 0
}

struct PaintSample {
    let position: Vec3
    var anchor: Bool
}

struct PaintStroke {
    let id: Int
    let facing: CGFloat
    var samples: [PaintSample]
    var fadeRemaining: CGFloat?

    var opacity: CGFloat { fadeRemaining.map { smoothstep($0 / ArtEffects.gameFadeDuration) } ?? 1 }
}

final class ArtEffects {
    static let maxRipples = 24
    static let maxHalos = 16
    static let maxStrokes = 96
    static let maxSamples = 128
    static let rippleDuration: CGFloat = 1.2
    static let haloDuration: CGFloat = 0.35
    static let gameFadeDuration: CGFloat = 2

    private(set) var ripples: [ArtPulse] = []
    private(set) var halos: [ArtPulse] = []
    private(set) var strokes: [PaintStroke] = []
    private var lastFrame: Int?
    private var lastGames: Int?
    private var nextStrokeID = 0
    private var painting = false
    private var sampleClock: CGFloat = 0
    private var projectionKey: [CGPoint] = []
    private var projectionChangedLast = false
    private var brushCache: [Int: (ribbon: CGPath, spine: CGPath)] = [:]

    // Rally Painting's finished strokes live in one bitmap the size of the
    // court: refilling up to 96 translucent ribbons every frame cost ~17 ms at
    // 4K late in a game. New strokes are added to it as they finish; when old
    // strokes start to dissolve it is rebuilt, off the render thread unless
    // `bakesInBackground` is off (previews, for repeatable frames).
    static var bakesInBackground = true
    private var bake: PaintBake?
    private var bakeJob: PaintBakeJob?

    func reset() {
        ripples.removeAll()
        halos.removeAll()
        strokes.removeAll()
        lastFrame = nil
        lastGames = nil
        nextStrokeID = 0
        painting = false
        sampleClock = 0
        projectionKey.removeAll()
        projectionChangedLast = false
        brushCache.removeAll()
        bake = nil
        bakeJob = nil
    }

    func update(preset: AppearancePreset, frame: ArtFrame, dt: CGFloat) {
        guard preset == .livingCourt || preset == .rallyPainting else { return }
        guard lastFrame != frame.number else { return }
        lastFrame = frame.number

        for i in ripples.indices { ripples[i].age += dt }
        for i in halos.indices { halos[i].age += dt }
        ripples.removeAll { $0.age >= Self.rippleDuration }
        halos.removeAll { $0.age >= Self.haloDuration }
        for i in strokes.indices {
            if let remaining = strokes[i].fadeRemaining { strokes[i].fadeRemaining = remaining - dt }
        }
        strokes.removeAll { ($0.fadeRemaining ?? 1) <= 0 }
        if let games = lastGames, games != frame.games {
            painting = false
            for i in strokes.indices { strokes[i].fadeRemaining = Self.gameFadeDuration }
        }
        lastGames = frame.games

        for event in frame.events {
            switch event {
            case .contact(let position, let facing):
                if preset == .livingCourt {
                    halos.append(ArtPulse(position: position, facing: facing))
                    if halos.count > Self.maxHalos { halos.removeFirst() }
                } else {
                    appendSample(position, anchor: true)
                    startStroke(position, facing: facing)
                }
            case .bounce(let position):
                if preset == .livingCourt {
                    ripples.append(ArtPulse(position: position, facing: 0))
                    if ripples.count > Self.maxRipples { ripples.removeFirst() }
                } else {
                    appendSample(position, anchor: true)
                }
            }
        }
        if preset == .rallyPainting {
            sampleClock += dt
            if frame.live && sampleClock >= 1 / 30 {
                appendSample(frame.ball, anchor: false)
                sampleClock.formTruncatingRemainder(dividingBy: 1 / 30)
            }
            if !frame.live { painting = false; sampleClock = 0 }
        }
        if brushCache.count > strokes.count {
            let liveIDs = Set(strokes.map(\.id))
            brushCache = brushCache.filter { liveIDs.contains($0.key) }
        }
    }

    private func startStroke(_ position: Vec3, facing: CGFloat) {
        if strokes.count >= Self.maxStrokes { strokes.removeFirst() }
        nextStrokeID += 1
        strokes.append(PaintStroke(id: nextStrokeID, facing: facing,
                                   samples: [PaintSample(position: floor(position), anchor: true)]))
        painting = true
        sampleClock = 0
        // Start fading before eviction, leaving room for the next several rallies.
        for i in 0..<max(0, strokes.count - 80) where strokes[i].fadeRemaining == nil {
            strokes[i].fadeRemaining = Self.gameFadeDuration
        }
    }

    private func appendSample(_ position: Vec3, anchor: Bool) {
        guard painting, let index = strokes.indices.last else { return }
        let point = floor(position)
        let previous = strokes[index].samples.last!.position
        if hypot((point.x - previous.x) * Court.ftPerX, (point.z - previous.z) * Court.ftPerZ) < 0.01 {
            if anchor { strokes[index].samples[strokes[index].samples.count - 1].anchor = true }
            return
        }
        if strokes[index].samples.count >= Self.maxSamples {
            let samples = strokes[index].samples
            strokes[index].samples = samples.enumerated().compactMap { i, sample in
                i == 0 || i == samples.count - 1 || sample.anchor || i.isMultiple(of: 2) ? sample : nil
            }
            // Real flights have at most two bounce anchors; retain a hard bound even for synthetic input.
            if strokes[index].samples.count >= Self.maxSamples { strokes[index].samples.remove(at: 1) }
        }
        strokes[index].samples.append(PaintSample(position: point, anchor: anchor))
        brushCache.removeValue(forKey: strokes[index].id)
    }

    private func floor(_ position: Vec3) -> Vec3 { Vec3(x: position.x, y: 0, z: position.z) }

    func drawFloor(_ ctx: CGContext, preset: AppearancePreset, theme: Theme,
                   project: (Vec3) -> CGPoint, courtCorners: [CGPoint]) {
        guard preset == .livingCourt || preset == .rallyPainting else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        if preset == .livingCourt {
            for ripple in ripples {
                let progress = ripple.age / Self.rippleDuration
                for ring in 0..<2 {
                    let radius = (0.25 + progress * 1.7) * (ring == 0 ? 1 : 0.68)
                    let path = CGMutablePath()
                    for i in 0...48 {
                        let angle = CGFloat(i) * .pi * 2 / 48
                        let p = project(Vec3(x: ripple.position.x + cos(angle) * radius / Court.ftPerX,
                                             y: 0, z: ripple.position.z + sin(angle) * radius / Court.ftPerZ))
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    ctx.setStrokeColor(theme.accent.withAlphaComponent(0.30 * (1 - smoothstep(progress))).cgColor)
                    ctx.setLineWidth(ring == 0 ? 1.5 : 0.8)
                    ctx.addPath(path)
                    ctx.strokePath()
                }
            }
        } else if preset == .rallyPainting {
            drawPainting(ctx, theme: theme, project: project, courtCorners: courtCorners)
        }
    }

    private func paths(_ stroke: PaintStroke, project: (Vec3) -> CGPoint) -> (ribbon: CGPath, spine: CGPath) {
        if let cached = brushCache[stroke.id] { return cached }
        let made = brushPaths(stroke, project: project)
        brushCache[stroke.id] = made
        return made
    }

    private func drawPainting(_ ctx: CGContext, theme: Theme, project: (Vec3) -> CGPoint,
                              courtCorners: [CGPoint]) {
        let changed = projectionKey != courtCorners
        // While the camera spins or zooms the projection changes every frame:
        // draw every stroke directly, as a bitmap would be redrawn each frame.
        let churning = changed && projectionChangedLast
        projectionChangedLast = changed
        if changed {
            projectionKey = courtCorners
            brushCache.removeAll(keepingCapacity: true)
        }
        let team = (near: theme.teamColor(facing: 1), far: theme.teamColor(facing: -1))
        func color(_ stroke: PaintStroke) -> NSColor { stroke.facing > 0 ? team.near : team.far }
        func drawLive(_ stroke: PaintStroke) {
            guard stroke.samples.count > 1 else { return }
            PaintBake.Brush(paths: paths(stroke, project: project), color: color(stroke),
                            opacity: stroke.opacity).paint(ctx)
        }
        if churning {
            bake = nil
            bakeJob = nil
            strokes.forEach(drawLive)
            return
        }

        let scale = RenderCache.deviceScale(of: ctx)
        let key = PaintBake.Key(corners: courtCorners, scale: scale,
                                near: team.near.cgColor, far: team.far.cgColor)
        let activeID = painting ? strokes.last?.id : nil
        let settled = strokes.filter { $0.fadeRemaining == nil && $0.id != activeID && $0.samples.count > 1 }
        let settledIDs = settled.map(\.id)
        func job(_ ids: [Int]) -> PaintBake.Job {
            let chosen = settled.filter { ids.contains($0.id) }
            return PaintBake.Job(key: key, clip: ctx.boundingBoxOfClipPath, corners: courtCorners,
                                 ids: chosen.map(\.id), strokes: chosen.map {
                                     PaintBake.Brush(paths: paths($0, project: project), color: color($0), opacity: 1)
                                 })
        }

        // A finished background rebuild for this projection replaces the bake.
        if let finished = bakeJob?.take() {
            bakeJob = nil
            if let finished, finished.key == key { bake = finished }
        }
        if bake?.key != key {
            bake = settled.isEmpty ? nil : PaintBake.make(job(settledIDs))
            bakeJob = nil
        }

        // Which strokes the bake draws, and at what opacity.
        var covered = Set<Int>()
        var bakeAlpha: CGFloat = 1
        if var current = bake {
            let byID = Dictionary(uniqueKeysWithValues: strokes.map { ($0.id, $0) })
            let baked = current.ids.compactMap { byID[$0] }
            if baked.isEmpty {
                bake = nil
            } else if baked.count == current.ids.count, let fade = baked[0].fadeRemaining,
                      baked.allSatisfy({ $0.fadeRemaining == fade }) {
                // Everything in it is dissolving together (a game ended): fade
                // the bitmap as one, and draw the new game's strokes live.
                covered = current.idSet
                bakeAlpha = baked[0].opacity
            } else if settledIDs.starts(with: current.ids) {
                if settledIDs.count > current.ids.count {
                    current.append(job(Array(settledIDs[current.ids.count...])))
                    bake = current
                }
                covered = current.idSet
            } else if Self.bakesInBackground {
                // Older strokes began to dissolve: rebuild without them off the
                // render thread. Until it lands the bitmap still shows them.
                if bakeJob?.ids != settledIDs {
                    let work = PaintBakeJob(job(settledIDs))
                    bakeJob = work
                    work.start()
                }
                covered = current.idSet
            } else {
                bake = PaintBake.make(job(settledIDs))
                covered = bake?.idSet ?? []
            }
        }

        // Strokes older than the bake draw under it, newer ones over it.
        let firstBaked = bake?.ids.first ?? Int.max
        for stroke in strokes where stroke.id < firstBaked && !covered.contains(stroke.id) { drawLive(stroke) }
        if let bake, bakeAlpha > 0 {
            ctx.saveGState()
            ctx.resetClip()   // the bitmap is already clipped to the court
            ctx.setAlpha(bakeAlpha)
            ctx.draw(bake.image, in: bake.rect)
            ctx.restoreGState()
        }
        for stroke in strokes where stroke.id >= firstBaked && !covered.contains(stroke.id) { drawLive(stroke) }
    }

    func drawHalos(_ ctx: CGContext, theme: Theme, behindNet: Bool,
                   project: (Vec3) -> CGPoint, pixelsPerFoot: (Vec3) -> CGFloat,
                   isBehindNet: (Vec3) -> Bool) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        for halo in halos where isBehindNet(halo.position) == behindNet {
            let progress = halo.age / Self.haloDuration
            let r = max(3, pixelsPerFoot(halo.position) * (0.5 + progress * 0.7))
            let p = project(halo.position)
            ctx.setStrokeColor(theme.teamColor(facing: halo.facing)
                .withAlphaComponent(0.45 * (1 - smoothstep(progress))).cgColor)
            ctx.setLineWidth(1.5 * (1 - progress) + 0.5)
            ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }
    }

    private func brushPaths(_ stroke: PaintStroke, project: (Vec3) -> CGPoint) -> (ribbon: CGPath, spine: CGPath) {
        let points = stroke.samples.map(\.position)
        var left: [CGPoint] = [], right: [CGPoint] = []
        let spine = CGMutablePath()
        for i in points.indices {
            let p = points[i], before = points[max(0, i - 1)], after = points[min(points.count - 1, i + 1)]
            let dx = (after.x - before.x) * Court.ftPerX, dz = (after.z - before.z) * Court.ftPerZ
            let length = max(0.001, hypot(dx, dz))
            let t = CGFloat(i) / CGFloat(points.count - 1)
            let halfWidth = 0.12 + 0.34 * sin(.pi * t)
            let ox = -dz / length * halfWidth / Court.ftPerX
            let oz = dx / length * halfWidth / Court.ftPerZ
            left.append(project(Vec3(x: p.x + ox, y: 0, z: p.z + oz)))
            right.append(project(Vec3(x: p.x - ox, y: 0, z: p.z - oz)))
            if i == 0 { spine.move(to: project(p)) } else { spine.addLine(to: project(p)) }
        }
        let ribbon = CGMutablePath()
        ribbon.move(to: left[0])
        for p in left.dropFirst() { ribbon.addLine(to: p) }
        for p in right.reversed() { ribbon.addLine(to: p) }
        ribbon.closeSubpath()
        return (ribbon, spine)
    }
}

/// Rally Painting's settled strokes, drawn once into a court-sized bitmap.
struct PaintBake {
    struct Key: Equatable {
        let corners: [CGPoint]
        let scale: CGFloat
        let near: CGColor
        let far: CGColor
    }

    /// One stroke's paths and colors, resolved on the render thread.
    struct Brush {
        let ribbon: CGPath, spine: CGPath
        let fill: CGColor, line: CGColor

        init(paths: (ribbon: CGPath, spine: CGPath), color: NSColor, opacity: CGFloat) {
            ribbon = paths.ribbon
            spine = paths.spine
            fill = color.withAlphaComponent(0.28 * opacity).cgColor
            line = color.withAlphaComponent(0.18 * opacity).cgColor
        }

        func paint(_ ctx: CGContext) {
            ctx.setFillColor(fill)
            ctx.addPath(ribbon)
            ctx.fillPath()
            ctx.setStrokeColor(line)
            ctx.setLineWidth(0.7)
            ctx.addPath(spine)
            ctx.strokePath()
        }
    }

    /// What a bake draws: strokes in order.
    struct Job {
        let key: Key
        let clip: CGRect
        let corners: [CGPoint]
        let ids: [Int]
        let strokes: [Brush]
    }

    let key: Key
    let rect: CGRect
    private let ctx: CGContext
    private(set) var image: CGImage
    private(set) var ids: [Int]
    private(set) var idSet: Set<Int>

    /// Draws `job` into a new bitmap covering the court. Safe off the main
    /// thread: it reads only immutable paths and colors.
    static func make(_ job: Job) -> PaintBake? {
        let rect = job.clip.integral
        let scale = job.key.scale
        let w = Int(ceil(rect.width * scale)), h = Int(ceil(rect.height * scale))
        guard w > 0, h > 0, w <= 16_384, h <= 16_384,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: RenderCache.sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        let court = CGMutablePath()
        court.addLines(between: job.corners)
        court.closeSubpath()
        ctx.addPath(court)
        ctx.clip()
        ctx.setLineCap(.round)
        for brush in job.strokes { brush.paint(ctx) }
        guard let image = ctx.makeImage() else { return nil }
        return PaintBake(key: job.key, rect: rect, ctx: ctx, image: image, ids: job.ids, idSet: Set(job.ids))
    }

    /// Adds newly finished strokes on top.
    mutating func append(_ job: Job) {
        for brush in job.strokes { brush.paint(ctx) }
        if let made = ctx.makeImage() { image = made }
        ids += job.ids
        idSet.formUnion(job.ids)
    }
}

/// A bake rebuilt on a background queue; the render thread polls `take()`.
final class PaintBakeJob {
    private static let queue = DispatchQueue(label: "com.pickleball.screensaver.paint-bake",
                                             qos: .userInitiated)
    let ids: [Int]
    private let job: PaintBake.Job
    private let lock = NSLock()
    private var result: PaintBake?
    private var done = false

    init(_ job: PaintBake.Job) {
        self.job = job
        ids = job.ids
    }

    func start() {
        PaintBakeJob.queue.async { [self] in
            let made = PaintBake.make(job)
            lock.lock()
            result = made
            done = true
            lock.unlock()
        }
    }

    /// Once finished: the bake, or nil if its bitmap couldn't be made.
    /// Nil (not finished) while it is still drawing.
    func take() -> PaintBake?? {
        lock.lock()
        defer { lock.unlock() }
        guard done else { return .none }
        done = false
        return .some(result)
    }
}
