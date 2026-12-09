import AppKit

enum AtmospherePeriod: Equatable {
    case dawn, day, dusk, night
}

enum AtmosphereCondition: Equatable {
    case clear, cloudy, fog, rain, snow, storm
}

struct AtmosphereState: Equatable {
    let period: AtmospherePeriod
    let condition: AtmosphereCondition

    static let neutral = AtmosphereState(period: .day, condition: .clear)

    init(period: AtmospherePeriod, condition: AtmosphereCondition) {
        self.period = period
        self.condition = condition
    }

    init(weatherCode: Int?, isDay: Bool?, localMinute: Int?, sunriseMinute: Int? = nil,
         sunsetMinute: Int? = nil, calendar: Calendar, date: Date) {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let minute = localMinute ?? ((components.hour ?? 12) * 60 + (components.minute ?? 0))
        if let sunriseMinute, let sunsetMinute {
            switch minute {
            case ..<(sunriseMinute - 45): self.period = .night
            case ..<(sunriseMinute + 45): self.period = .dawn
            case ..<(sunsetMinute - 45): self.period = .day
            case ..<(sunsetMinute + 45): self.period = .dusk
            default: self.period = .night
            }
        } else if let isDay {
            self.period = isDay ? .day : .night
        } else {
            switch minute {
            case 300..<420: self.period = .dawn
            case 420..<1020: self.period = .day
            case 1020..<1140: self.period = .dusk
            default: self.period = .night
            }
        }
        self.condition = Self.condition(for: weatherCode)
    }

    static func condition(for code: Int?) -> AtmosphereCondition {
        guard let code else { return .clear }
        switch code {
        case 0, 1: return .clear
        case 2, 3: return .cloudy
        case 45, 48: return .fog
        case 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82: return .rain
        case 71, 73, 75, 77, 85, 86: return .snow
        case 95, 96, 99: return .storm
        default: return .clear
        }
    }

    func draw(in context: CGContext, rect: CGRect, time: CGFloat, animate: Bool) {
        drawPeriod(in: context, rect: rect)
        drawTint(in: context, rect: rect)
        drawCondition(in: context, rect: rect, time: animate ? time : 0)
    }

    /// The full-screen haze of fog and the darkening of a storm. They never
    /// move, so the view bakes them into the cached background with the
    /// time-of-day wash: a translucent fill this size costs tens of
    /// milliseconds a frame at 4K.
    func drawTint(in context: CGContext, rect: CGRect) {
        switch condition {
        case .fog:
            context.setFillColor(red: 0.82, green: 0.88, blue: 0.90, alpha: 0.045)
            context.fill(rect)
        case .storm:
            context.setFillColor(red: 0.02, green: 0.03, blue: 0.07, alpha: 0.13)
            context.fill(rect)
        case .clear, .cloudy, .rain, .snow:
            break
        }
    }

    /// One time-of-day gradient per period, built once instead of every frame.
    private static let periodGradients: [AtmospherePeriod: CGGradient] = {
        var gradients: [AtmospherePeriod: CGGradient] = [:]
        let space = CGColorSpaceCreateDeviceRGB()
        for period in [AtmospherePeriod.dawn, .day, .dusk, .night] {
            let color: CGColor
            switch period {
            case .dawn:
                color = CGColor(red: 1.0, green: 0.48, blue: 0.20, alpha: 0.13)
            case .day:
                color = CGColor(red: 0.36, green: 0.76, blue: 1.0, alpha: 0.035)
            case .dusk:
                color = CGColor(red: 0.54, green: 0.22, blue: 0.60, alpha: 0.17)
            case .night:
                color = CGColor(red: 0.02, green: 0.05, blue: 0.18, alpha: 0.22)
            }
            let clear = color.copy(alpha: 0)!
            gradients[period] = CGGradient(colorsSpace: space, colors: [clear, color] as CFArray,
                                           locations: [0, 1])
        }
        return gradients
    }()

    /// The static time-of-day wash. It never moves, so the view bakes it into
    /// the cached background.
    func drawPeriod(in context: CGContext, rect: CGRect) {
        guard let gradient = Self.periodGradients[period] else { return }
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: rect.midX, y: rect.maxY),
            end: CGPoint(x: rect.midX, y: rect.minY),
            options: []
        )
    }

    /// True when `drawCondition` draws anything (clouds, rain, snow). The fog
    /// and storm tints are part of the background (`drawTint`).
    var hasCondition: Bool { condition != .clear }

    /// The moving weather: clouds, rain and snow.
    func drawCondition(in context: CGContext, rect: CGRect, time: CGFloat) {
        switch condition {
        case .clear:
            break
        case .cloudy:
            drawClouds(context, rect: rect, alpha: 0.045, phase: time * 0.025)
        case .fog:
            drawClouds(context, rect: rect, alpha: 0.10, phase: time * 0.012)
        case .rain:
            drawClouds(context, rect: rect, alpha: 0.07, phase: time * 0.02)
            drawRain(context, rect: rect, time: time)
        case .snow:
            drawSnow(context, rect: rect, time: time)
        case .storm:
            drawClouds(context, rect: rect, alpha: 0.09, phase: time * 0.018)
            drawRain(context, rect: rect, time: time)
        }
    }

    // Each cloud is a translucent ellipse up to a quarter of the screen wide.
    // Drawn once into a sprite and copied onto whole device pixels, it costs a
    // blit instead of a large antialiased fill every frame.
    private struct CloudKey: Hashable {
        let width: CGFloat, height: CGFloat, alpha: CGFloat, scale: CGFloat
    }
    private static var cloudSprites: [CloudKey: CachedImage] = [:]

    private static func cloudSprite(width: CGFloat, height: CGFloat, alpha: CGFloat,
                                    scale: CGFloat) -> CachedImage? {
        let key = CloudKey(width: width, height: height, alpha: alpha, scale: scale)
        if let sprite = cloudSprites[key] { return sprite }
        if cloudSprites.count >= 24 { cloudSprites.removeAll() }   // after resizes
        let sprite = RenderCache.render(CGRect(x: 0, y: 0, width: width, height: height), scale: scale) {
            $0.setFillColor(red: 0.78, green: 0.84, blue: 0.88, alpha: alpha)
            $0.fillEllipse(in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        cloudSprites[key] = sprite
        return sprite
    }

    private func drawClouds(_ context: CGContext, rect: CGRect, alpha: CGFloat, phase: CGFloat) {
        context.saveGState()
        context.setFillColor(red: 0.78, green: 0.84, blue: 0.88, alpha: alpha)
        context.interpolationQuality = .none
        let scale = RenderCache.deviceScale(of: context)
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        for index in 0..<5 {
            let width = rect.width * (0.18 + CGFloat(index % 3) * 0.05)
            let height = rect.height * 0.055
            let travel = rect.width * (CGFloat(index) / 6 + phase).truncatingRemainder(dividingBy: 1.25) - width
            let cloud = CGRect(x: travel, y: rect.maxY - rect.height * (0.08 + CGFloat(index) * 0.045),
                               width: width, height: height)
            if let sprite = Self.cloudSprite(width: width, height: height, alpha: alpha, scale: scale) {
                context.draw(sprite.image, in: CGRect(x: snap(cloud.minX), y: snap(cloud.minY),
                                                      width: sprite.rect.width, height: sprite.rect.height))
            } else {
                context.fillEllipse(in: cloud)
            }
        }
        context.restoreGState()
    }

    // Each streak is stroked on its own: one path holding all 22 spans most of
    // the screen, and CoreGraphics rasterizes a path over its whole bounding
    // box, which cost about 1.6 ms a frame at 4K for a few hundred pixels.
    private func drawRain(_ context: CGContext, rect: CGRect, time: CGFloat) {
        context.saveGState()
        context.setStrokeColor(red: 0.70, green: 0.83, blue: 0.92, alpha: 0.10)
        context.setLineWidth(max(1, rect.height / 1000))
        for index in 0..<22 {
            let seed = CGFloat(index * 73 % 101) / 101
            let x = seed * rect.width
            let band = rect.height * 0.55
            let travel = CGFloat(index * 37) - time * rect.height * 0.08
            let wrapped = (travel.truncatingRemainder(dividingBy: band) + band)
                .truncatingRemainder(dividingBy: band)
            let y = wrapped + rect.height * 0.40
            context.move(to: CGPoint(x: x, y: y))
            context.addLine(to: CGPoint(x: x - 7, y: y - rect.height * 0.045))
            context.strokePath()
        }
        context.restoreGState()
    }

    private func drawSnow(_ context: CGContext, rect: CGRect, time: CGFloat) {
        context.saveGState()
        context.setFillColor(red: 0.95, green: 0.98, blue: 1.0, alpha: 0.18)
        for index in 0..<18 {
            let seed = CGFloat(index * 67 % 97) / 97
            let x = seed * rect.width + sin(time * 0.35 + CGFloat(index)) * 8
            let y = (CGFloat(index * 53) - time * 8)
                .truncatingRemainder(dividingBy: rect.height)
            let normalizedY = y < 0 ? y + rect.height : y
            let radius = 1.0 + CGFloat(index % 3)
            context.fillEllipse(in: CGRect(x: x - radius, y: normalizedY - radius,
                                           width: radius * 2, height: radius * 2))
        }
        context.restoreGState()
    }
}
