import AppKit

// MARK: - Holiday paddle costumes
// Each holiday swaps the paddle's head for a holiday shape: an upside-down
// heart, a jack-o'-lantern, a Christmas tree, or a stars-and-stripes star. The
// costume is rendered once per theme into a bitmap the same size as
// `paddle.png`, keeping the sprite's handle, so the view's paddle geometry
// (grip pivot at 0.38 of the height, face center at 0.695) and the exact
// ball/face contact are unchanged. The team color stays on the handle and on
// each head's rim or trim, so the two sides remain easy to tell apart.

enum HolidayCostumes {
    /// Grip junction, as a fraction of the sprite height (matches the view).
    static let pivotFrac: CGFloat = 0.38
    /// Head center, as a fraction of the sprite height (the ball contact point).
    static let faceFrac: CGFloat = 0.695

    static func paddleSprite(holiday: Holiday, base: CGImage, team: NSColor) -> CGImage? {
        let w = CGFloat(base.width), h = CGFloat(base.height)
        guard let ctx = CGContext(data: nil, width: base.width, height: base.height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: RenderCache.sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let teamColor = (team.usingColorSpace(.sRGB) ?? team)

        // The sprite's handle plus a slim throat up into the head, washed with
        // the team color exactly as the everyday paddle is.
        ctx.saveGState()
        ctx.clip(to: [CGRect(x: 0, y: 0, width: w, height: pivotFrac * h),
                      CGRect(x: w * 0.42, y: pivotFrac * h - 1, width: w * 0.16, height: h * 0.20)])
        ctx.interpolationQuality = .high
        ctx.draw(base, in: rect)
        ctx.setBlendMode(.sourceAtop)
        ctx.setFillColor(teamColor.withAlphaComponent(0.65).cgColor)
        ctx.fill(rect)
        ctx.restoreGState()

        let center = CGPoint(x: w / 2, y: faceFrac * h)
        switch holiday {
        case .valentines: drawHeartHead(ctx, w: w, h: h, center: center, team: teamColor)
        case .halloween: drawPumpkinHead(ctx, w: w, h: h, center: center, team: teamColor)
        case .christmas: drawTreeHead(ctx, w: w, h: h, team: teamColor)
        case .fourthOfJuly: drawStarHead(ctx, w: w, h: h, center: center, team: teamColor)
        }
        return ctx.makeImage()
    }

    // MARK: Helpers

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private static func mix(_ c: NSColor, _ other: NSColor, _ t: CGFloat) -> CGColor {
        (c.blended(withFraction: t, of: other) ?? c).cgColor
    }

    /// Fills `path` with a top-to-bottom gradient.
    private static func fill(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor]) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let b = path.boundingBoxOfPath
        if let g = CGGradient(colorsSpace: RenderCache.sRGB, colors: colors as CFArray, locations: nil) {
            ctx.drawLinearGradient(g, start: CGPoint(x: b.midX, y: b.maxY),
                                   end: CGPoint(x: b.midX, y: b.minY), options: [])
        }
        ctx.restoreGState()
    }

    private static func stroke(_ ctx: CGContext, _ path: CGPath, _ color: CGColor, width: CGFloat) {
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.strokePath()
    }

    // MARK: Love Match: upside-down heart

    private static func drawHeartHead(_ ctx: CGContext, w: CGFloat, h: CGFloat, center: CGPoint, team: NSColor) {
        // Point up, lobes resting on the handle's throat.
        let s = w * 0.47
        let heart = HolidayEffects.heartPath(center: center, size: s, rotation: .pi)
        fill(ctx, heart, [mix(team, .white, 0.45), team.cgColor, mix(team, .black, 0.25)])
        // A small heart pattern pressed into the face
        for (dx, dy, k) in [(-0.45, 0.25, 0.16), (0.42, 0.18, 0.13), (0.0, -0.32, 0.12),
                            (-0.22, -0.05, 0.09), (0.25, 0.48, 0.10)] as [(CGFloat, CGFloat, CGFloat)] {
            ctx.setFillColor(rgb(1, 1, 1, 0.22))
            ctx.addPath(HolidayEffects.heartPath(center: CGPoint(x: center.x + dx * s, y: center.y + dy * s),
                                                 size: s * k, rotation: .pi))
            ctx.fillPath()
        }
        stroke(ctx, heart, rgb(1, 0.82, 0.9), width: w * 0.035)
        stroke(ctx, heart, rgb(0.75, 0.05, 0.3, 0.6), width: w * 0.012)
        // Glossy highlight on the upper-left of the face
        ctx.setFillColor(rgb(1, 1, 1, 0.40))
        ctx.fillEllipse(in: CGRect(x: center.x - s * 0.62, y: center.y + s * 0.05,
                                   width: s * 0.32, height: s * 0.20))
    }

    // MARK: Haunted Court: jack-o'-lantern

    private static func drawPumpkinHead(_ ctx: CGContext, w: CGFloat, h: CGFloat, center c: CGPoint, team: NSColor) {
        let rx = w * 0.47, ry = h * 0.205
        let body = CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2)
        // Stem first so the pumpkin's shoulders overlap its base
        let stem = CGPath(roundedRect: CGRect(x: c.x - w * 0.055, y: c.y + ry * 0.82,
                                              width: w * 0.11, height: h * 0.085),
                          cornerWidth: w * 0.03, cornerHeight: w * 0.03, transform: nil)
        fill(ctx, stem, [rgb(0.40, 0.70, 0.20), rgb(0.18, 0.42, 0.08)])
        let pumpkin = CGPath(ellipseIn: body, transform: nil)
        fill(ctx, pumpkin, [rgb(1, 0.66, 0.18), rgb(0.95, 0.47, 0.05), rgb(0.70, 0.28, 0.02)])
        // Ribs
        ctx.saveGState()
        ctx.addPath(pumpkin)
        ctx.clip()
        ctx.setStrokeColor(rgb(0.65, 0.24, 0.02, 0.55))
        ctx.setLineWidth(w * 0.018)
        for f: CGFloat in [0.32, 0.68] {
            ctx.strokeEllipse(in: CGRect(x: c.x - rx * f, y: c.y - ry * 1.02, width: rx * f * 2, height: ry * 2.04))
        }
        ctx.restoreGState()
        // Carved face with a candle glow (drawn once, so a live shadow is fine)
        ctx.saveGState()
        ctx.translateBy(x: c.x, y: c.y)
        ctx.setShadow(offset: .zero, blur: w * 0.06, color: rgb(1, 0.85, 0.2, 1))
        ctx.setFillColor(rgb(1, 0.88, 0.25))
        let k = CGSize(width: rx * 0.95, height: ry * 0.95)
        for sx: CGFloat in [-1, 1] {
            ctx.move(to: CGPoint(x: sx * k.width * 0.55, y: k.height * 0.05))
            ctx.addLine(to: CGPoint(x: sx * k.width * 0.15, y: k.height * 0.05))
            ctx.addLine(to: CGPoint(x: sx * k.width * 0.35, y: k.height * 0.45))
            ctx.closePath()
        }
        ctx.move(to: CGPoint(x: -k.width * 0.09, y: -k.height * 0.12))
        ctx.addLine(to: CGPoint(x: k.width * 0.09, y: -k.height * 0.12))
        ctx.addLine(to: CGPoint(x: 0, y: k.height * 0.05))
        ctx.closePath()
        let carve: [(CGFloat, CGFloat)] = [(-0.62, -0.25), (-0.4, -0.36), (-0.3, -0.25), (-0.15, -0.38),
                                           (0, -0.27), (0.15, -0.38), (0.3, -0.25), (0.4, -0.36), (0.62, -0.25),
                                           (0.35, -0.62), (0, -0.70), (-0.35, -0.62)]
        ctx.addLines(between: carve.map { CGPoint(x: $0.0 * k.width, y: $0.1 * k.height) })
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
        stroke(ctx, pumpkin, team.cgColor, width: w * 0.03)
    }

    // MARK: Candy Cane Classic: Christmas tree

    private static func drawTreeHead(_ ctx: CGContext, w: CGFloat, h: CGFloat, team: NSColor) {
        let cx = w / 2
        var ornaments: [CGPoint] = []
        for i in 0..<3 {
            let bottom = h * (0.46 + 0.12 * CGFloat(i))
            let top = bottom + h * 0.22
            let hw = w * (0.47 - 0.10 * CGFloat(i))
            let tier = CGMutablePath()
            tier.move(to: CGPoint(x: cx - hw, y: bottom))
            tier.addQuadCurve(to: CGPoint(x: cx + hw, y: bottom), control: CGPoint(x: cx, y: bottom - h * 0.025))
            tier.addLine(to: CGPoint(x: cx, y: top))
            tier.closeSubpath()
            fill(ctx, tier, [rgb(0.20, 0.66, 0.30), rgb(0.07, 0.45, 0.17), rgb(0.03, 0.30, 0.10)])
            stroke(ctx, tier, team.cgColor, width: w * 0.022)
            ornaments.append(CGPoint(x: cx - hw * 0.55, y: bottom + h * 0.035))
            ornaments.append(CGPoint(x: cx + hw * 0.55, y: bottom + h * 0.035))
            ornaments.append(CGPoint(x: cx + hw * 0.08 * (i == 1 ? -1 : 1), y: bottom + h * 0.095))
        }
        // Tinsel garland swags across the lower two tiers
        ctx.setStrokeColor(rgb(1, 0.85, 0.35, 0.85))
        ctx.setLineWidth(w * 0.016)
        for i in 0..<2 {
            let y = h * (0.52 + 0.12 * CGFloat(i))
            let hw = w * (0.40 - 0.10 * CGFloat(i))
            ctx.move(to: CGPoint(x: cx - hw, y: y + h * 0.02))
            ctx.addQuadCurve(to: CGPoint(x: cx + hw * 0.8, y: y + h * 0.05), control: CGPoint(x: cx, y: y - h * 0.03))
            ctx.strokePath()
        }
        let r = w * 0.04
        let palette = [team.cgColor, rgb(1, 0.82, 0.25), rgb(0.95, 0.15, 0.2)]
        for (i, o) in ornaments.enumerated() {
            ctx.setFillColor(palette[i % palette.count])
            ctx.fillEllipse(in: CGRect(x: o.x - r, y: o.y - r, width: r * 2, height: r * 2))
            ctx.setFillColor(rgb(1, 1, 1, 0.7))
            ctx.fillEllipse(in: CGRect(x: o.x - r * 0.5, y: o.y + r * 0.1, width: r * 0.5, height: r * 0.4))
        }
        // Gold star on top
        let star = HolidayEffects.starPath(center: CGPoint(x: cx, y: h * 0.925), radius: h * 0.055,
                                           points: 5, inner: 0.45)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: w * 0.05, color: rgb(1, 0.9, 0.4, 0.9))
        fill(ctx, star, [rgb(1, 0.95, 0.55), rgb(1, 0.75, 0.15)])
        ctx.restoreGState()
        stroke(ctx, star, rgb(0.85, 0.55, 0.05), width: w * 0.012)
    }

    // MARK: Star-Spangled Smash: stars-and-stripes star

    private static func drawStarHead(_ ctx: CGContext, w: CGFloat, h: CGFloat, center c: CGPoint, team: NSColor) {
        let star = HolidayEffects.starPath(center: c, radius: w * 0.49, points: 5, inner: 0.5)
        let b = star.boundingBoxOfPath
        ctx.saveGState()
        ctx.addPath(star)
        ctx.clip()
        let stripes = 9
        let sh = b.height / CGFloat(stripes)
        for i in 0..<stripes {
            ctx.setFillColor(i.isMultiple(of: 2) ? rgb(0.86, 0.12, 0.18) : rgb(1, 1, 1))
            ctx.fill(CGRect(x: b.minX, y: b.minY + CGFloat(i) * sh, width: b.width, height: sh + 0.5))
        }
        let canton = CGRect(x: b.minX, y: b.midY, width: b.width * 0.5, height: b.height * 0.5)
        ctx.setFillColor(rgb(0.12, 0.20, 0.55))
        ctx.fill(canton)
        ctx.setFillColor(rgb(1, 1, 1))
        for row in 0..<3 {
            for col in 0..<3 {
                let p = CGPoint(x: canton.minX + canton.width * (0.25 + 0.25 * CGFloat(col) + (row == 1 ? 0.12 : 0)),
                                y: canton.minY + canton.height * (0.2 + 0.25 * CGFloat(row)))
                ctx.addPath(HolidayEffects.starPath(center: p, radius: w * 0.03, points: 5, inner: 0.42))
            }
        }
        ctx.fillPath()
        // Soft shading so the star reads as a solid face
        if let g = CGGradient(colorsSpace: RenderCache.sRGB,
                              colors: [rgb(1, 1, 1, 0.25), rgb(0, 0, 0, 0.18)] as CFArray, locations: nil) {
            ctx.drawLinearGradient(g, start: CGPoint(x: b.minX, y: b.maxY), end: CGPoint(x: b.maxX, y: b.minY), options: [])
        }
        ctx.restoreGState()
        stroke(ctx, star, team.cgColor, width: w * 0.045)
        stroke(ctx, star, rgb(1, 1, 1, 0.8), width: w * 0.012)
    }
}
