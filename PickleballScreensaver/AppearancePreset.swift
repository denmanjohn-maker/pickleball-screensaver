import AppKit

enum AppearancePreset: String, CaseIterable {
    case classic, blacklight
    case livingCourt = "living-court"
    case inkPaper = "ink-and-paper"
    case rallyPainting = "rally-painting"
    case sunFadedRecLeague = "sun-faded-rec-league"
    case saturdayBroadcast = "saturday-broadcast"
    case pictureReveal = "picture-reveal"
    case valentines
    case halloween
    case christmas
    case fourthOfJuly = "fourth-of-july"
    case holidayAuto = "holiday-auto"

    var title: String {
        switch self {
        case .classic: return "Classic"
        case .blacklight: return "Black Light"
        case .livingCourt: return "Living Court"
        case .inkPaper: return "Ink-and-paper"
        case .rallyPainting: return "Rally Painting"
        case .sunFadedRecLeague: return "Sun-Faded Rec League"
        case .saturdayBroadcast: return "Saturday Broadcast"
        case .pictureReveal: return "Picture Reveal"
        case .valentines: return "Love Match"
        case .halloween: return "Haunted Court"
        case .christmas: return "Candy Cane Classic"
        case .fourthOfJuly: return "Star-Spangled Smash"
        case .holidayAuto: return "Holiday Auto"
        }
    }

    /// The holiday look this preset draws, if any (Holiday Auto resolves first).
    var holiday: Holiday? {
        switch self {
        case .valentines: return .valentines
        case .halloween: return .halloween
        case .christmas: return .christmas
        case .fourthOfJuly: return .fourthOfJuly
        default: return nil
        }
    }

    /// The preset actually drawn on `date`. Holiday Auto wears each holiday for
    /// its whole month and is Classic the rest of the year; every other preset
    /// is itself.
    /// The months are Gregorian whatever the user's preferred calendar; only
    /// `calendar`'s time zone is used, so the switch happens at local midnight.
    func resolved(on date: Date, calendar: Calendar) -> AppearancePreset {
        guard self == .holidayAuto else { return self }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        switch gregorian.component(.month, from: date) {
        case 2: return .valentines
        case 7: return .fourthOfJuly
        case 10: return .halloween
        case 12: return .christmas
        default: return .classic
        }
    }

    var theme: Theme {
        switch self {
        case .classic, .livingCourt, .holidayAuto: return .classic
        case .blacklight: return .blacklight
        case .inkPaper:
            var t = Theme.classic
            t.courtSurface = color(0.90, 0.87, 0.78)
            t.serviceBox = color(0.69, 0.78, 0.79, 0.62)
            t.courtLine = color(0.22, 0.23, 0.22, 0.85)
            t.grainRow = color(0, 0, 0, 0)
            t.grainCol = color(0, 0, 0, 0)
            t.netMesh = color(0.29, 0.28, 0.25, 0.18)
            t.netStrand = color(0.23, 0.24, 0.23, 0.38)
            t.netTape = color(0.27, 0.28, 0.26, 0.90)
            t.netPost = color(0.22, 0.24, 0.23)
            t.ballOutline = color(0.20, 0.23, 0.21)
            t.ballBody = color(0.75, 0.54, 0.16)
            t.ballHighlight = color(1, 0.95, 0.76, 0.55)
            t.ballTrail = NSColor(calibratedRed: 0.24, green: 0.30, blue: 0.28, alpha: 1)
            t.backgroundBase = color(0.96, 0.94, 0.88)
            t.usesBackgroundImage = false
            t.backgroundGlowInner = color(0, 0, 0, 0)
            t.backgroundGlowOuter = color(0, 0, 0, 0)
            t.glassFill = color(0.99, 0.98, 0.94, 0.94)
            t.glassStroke = color(0.24, 0.27, 0.25, 0.18)
            t.cardFill = color(0.99, 0.98, 0.94, 0.94)
            t.textPrimary = NSColor(calibratedRed: 0.15, green: 0.19, blue: 0.18, alpha: 1)
            t.accent = NSColor(calibratedRed: 0.44, green: 0.30, blue: 0.09, alpha: 1)
            t.teamA = NSColor(calibratedRed: 0.06, green: 0.40, blue: 0.49, alpha: 1)
            t.teamB = NSColor(calibratedRed: 0.65, green: 0.25, blue: 0.17, alpha: 1)
            // Ink teal → umber → rust; no glow on paper
            t.clockGradient = [
                color(0.06, 0.40, 0.49),
                color(0.44, 0.30, 0.09),
                color(0.65, 0.25, 0.17)]
            t.clockGlow = nil
            return t
        case .rallyPainting:
            var t = Theme.classic
            t.courtSurface = color(0.09, 0.13, 0.15)
            t.serviceBox = color(0.08, 0.11, 0.14)
            t.courtLine = color(0.66, 0.74, 0.76, 0.70)
            t.grainRow = color(0.75, 0.80, 0.82, 0.035)
            t.grainCol = color(0.75, 0.80, 0.82, 0.025)
            t.backgroundBase = color(0.025, 0.035, 0.05)
            t.usesBackgroundImage = false
            t.backgroundGlowInner = color(0.09, 0.14, 0.18, 0.28)
            t.backgroundGlowOuter = color(0.025, 0.035, 0.05, 0)
            // Watercolor teal → lavender → rose
            t.clockGradient = [
                color(0.45, 0.82, 0.86),
                color(0.72, 0.64, 0.96),
                color(0.98, 0.60, 0.66)]
            t.clockGlow = color(0.72, 0.64, 0.96, 0.40)
            return t
        case .sunFadedRecLeague:
            var t = Theme.classic
            t.courtSurface = color(0.55, 0.53, 0.32)
            t.serviceBox = color(0.34, 0.50, 0.52)
            t.courtLine = color(0.96, 0.88, 0.69, 0.94)
            t.grainRow = color(0.18, 0.15, 0.08, 0.09)
            t.grainCol = color(0.18, 0.15, 0.08, 0.035)
            t.netMesh = color(0.15, 0.15, 0.12, 0.34)
            t.netStrand = color(0.20, 0.20, 0.17, 0.55)
            t.netTape = color(0.93, 0.83, 0.61, 0.92)
            t.netPost = color(0.20, 0.19, 0.15)
            t.ballOutline = color(0.20, 0.18, 0.11)
            t.ballBody = color(0.95, 0.70, 0.20)
            t.ballHighlight = color(1, 0.90, 0.58, 0.48)
            t.ballTrail = NSColor(calibratedRed: 0.87, green: 0.48, blue: 0.19, alpha: 1)
            t.backgroundBase = color(0.22, 0.17, 0.12)
            t.usesBackgroundImage = false
            t.backgroundGlowInner = color(0.43, 0.27, 0.14, 0.34)
            t.backgroundGlowOuter = color(0.22, 0.17, 0.12, 0)
            t.glassFill = color(0.94, 0.87, 0.70, 0.94)
            t.glassStroke = color(0.24, 0.20, 0.13, 0.24)
            t.cardFill = color(0.91, 0.82, 0.62, 0.96)
            t.textPrimary = NSColor(calibratedRed: 0.20, green: 0.23, blue: 0.18, alpha: 1)
            t.accent = NSColor(calibratedRed: 0.73, green: 0.34, blue: 0.14, alpha: 1)
            t.teamA = NSColor(calibratedRed: 0.08, green: 0.39, blue: 0.43, alpha: 1)
            t.teamB = NSColor(calibratedRed: 0.72, green: 0.28, blue: 0.16, alpha: 1)
            // Faded cream → peach → dusty rose
            t.clockGradient = [
                color(0.97, 0.90, 0.72),
                color(0.98, 0.71, 0.46),
                color(0.91, 0.52, 0.46)]
            t.clockGlow = color(0.98, 0.71, 0.46, 0.30)
            return t
        case .saturdayBroadcast:
            var t = Theme.classic
            t.courtSurface = color(0.10, 0.39, 0.45)
            t.serviceBox = color(0.16, 0.28, 0.39)
            t.courtLine = color(0.98, 0.88, 0.64, 0.96)
            t.grainRow = color(0.96, 0.88, 0.64, 0.07)
            t.grainCol = color(0.96, 0.88, 0.64, 0.035)
            t.netMesh = color(0.02, 0.08, 0.12, 0.48)
            t.netStrand = color(0.80, 0.84, 0.78, 0.38)
            t.netTape = color(0.96, 0.56, 0.21, 0.96)
            t.netPost = color(0.04, 0.09, 0.13)
            t.ballOutline = color(0.05, 0.08, 0.10)
            t.ballBody = color(1, 0.72, 0.12)
            t.ballHighlight = color(1, 0.95, 0.66, 0.55)
            t.ballTrail = NSColor(calibratedRed: 1, green: 0.45, blue: 0.16, alpha: 1)
            t.backgroundBase = color(0.06, 0.12, 0.18)
            t.usesBackgroundImage = false
            t.backgroundGlowInner = color(0.13, 0.26, 0.34, 0.40)
            t.backgroundGlowOuter = color(0.06, 0.12, 0.18, 0)
            t.glassFill = color(0.03, 0.09, 0.14, 0.92)
            t.glassStroke = color(0.96, 0.62, 0.28, 0.42)
            t.cardFill = color(0.05, 0.15, 0.20, 0.94)
            t.textPrimary = NSColor(calibratedRed: 0.97, green: 0.91, blue: 0.75, alpha: 1)
            t.accent = NSColor(calibratedRed: 1, green: 0.57, blue: 0.22, alpha: 1)
            t.teamA = NSColor(calibratedRed: 0.23, green: 0.83, blue: 0.84, alpha: 1)
            t.teamB = NSColor(calibratedRed: 0.98, green: 0.38, blue: 0.30, alpha: 1)
            // Broadcast cream → orange → coral
            t.clockGradient = [
                color(0.99, 0.92, 0.72),
                color(1, 0.57, 0.22),
                color(0.98, 0.38, 0.30)]
            t.clockGlow = color(1, 0.57, 0.22, 0.45)
            return t
        case .pictureReveal:
            // Silver scratch-card cover; the ball erases it to show a photo.
            var t = Theme.classic
            t.courtSurface = color(0.56, 0.58, 0.61)
            t.serviceBox = color(0.50, 0.52, 0.56)
            t.courtLine = color(0.97, 0.97, 0.95, 0.92)
            t.grainRow = color(1, 1, 1, 0.06)
            t.grainCol = color(0.10, 0.11, 0.13, 0.05)
            t.netMesh = color(0.06, 0.07, 0.09, 0.42)
            t.netStrand = color(0.85, 0.86, 0.88, 0.40)
            t.netTape = color(0.97, 0.97, 0.95, 0.95)
            t.netPost = color(0.12, 0.13, 0.15)
            t.backgroundBase = color(0.07, 0.08, 0.10)
            t.usesBackgroundImage = false
            t.backgroundGlowInner = color(0.22, 0.24, 0.28, 0.45)
            t.backgroundGlowOuter = color(0.07, 0.08, 0.10, 0)
            t.accent = NSColor(calibratedRed: 0.98, green: 0.78, blue: 0.30, alpha: 1)
            // White → silver → gold
            t.clockGradient = [
                color(1, 1, 1),
                color(0.80, 0.82, 0.87),
                color(0.98, 0.78, 0.30)]
            t.clockGlow = color(1, 1, 1, 0.35)
            return t
        case .valentines:
            // Love Match: rose court, hot-pink heart ball, hearts on the breeze.
            var t = Theme.classic
            t.courtSurface = color(0.86, 0.42, 0.55)
            t.serviceBox = color(0.62, 0.11, 0.36)
            t.courtLine = color(1, 0.94, 0.96, 0.96)
            t.grainRow = color(0.40, 0.02, 0.14, 0.10)
            t.grainCol = color(0.40, 0.02, 0.14, 0.05)
            t.netMesh = color(0.24, 0.02, 0.10, 0.45)
            t.netStrand = color(0.42, 0.06, 0.18, 0.60)
            t.netTape = color(0.93, 0.10, 0.25, 0.98)
            t.netPost = color(0.30, 0.03, 0.12)
            t.ballOutline = color(0.45, 0.02, 0.18)
            t.ballBody = color(1, 0.16, 0.58)
            t.ballHighlight = color(1, 0.80, 0.90, 0.60)
            t.ballTrail = NSColor(calibratedRed: 1, green: 0.30, blue: 0.55, alpha: 1)
            t.backgroundBase = color(0.20, 0.03, 0.09)
            t.usesBackgroundImage = false
            t.backgroundGlowInner = color(0.72, 0.16, 0.36, 0.60)
            t.backgroundGlowOuter = color(0.20, 0.03, 0.09, 0)
            t.glassFill = color(0.26, 0.02, 0.10, 0.82)
            t.glassStroke = color(1, 0.55, 0.72, 0.40)
            t.cardFill = color(0.30, 0.04, 0.13, 0.90)
            t.accent = NSColor(calibratedRed: 1, green: 0.42, blue: 0.62, alpha: 1)
            t.teamA = NSColor(calibratedRed: 0.95, green: 0.08, blue: 0.20, alpha: 1)
            t.teamB = NSColor(calibratedRed: 1, green: 0.55, blue: 0.80, alpha: 1)
            // Blush → hot pink → crimson
            t.clockGradient = [
                color(1, 0.82, 0.89),
                color(1, 0.42, 0.62),
                color(0.95, 0.10, 0.30)]
            t.clockGlow = color(1, 0.30, 0.55, 0.50)
            return t
        case .halloween:
            // Haunted Court: moonlit slate, glowing orange lines, a jack-o'-lantern ball.
            var t = Theme.classic
            t.courtSurface = color(0.10, 0.13, 0.13)
            t.serviceBox = color(0.17, 0.10, 0.22)
            t.courtLine = color(1, 0.52, 0.08, 0.95)
            t.grainRow = color(0.45, 1, 0.35, 0.04)
            t.grainCol = color(0.45, 1, 0.35, 0.02)
            t.netMesh = color(0.01, 0.01, 0.02, 0.55)
            t.netStrand = color(0.82, 0.84, 0.88, 0.32)
            t.netTape = color(0.60, 1, 0.25, 0.95)
            t.netPost = color(0.05, 0.04, 0.07)
            t.ballOutline = color(0.30, 0.10, 0.01)
            t.ballBody = color(1, 0.48, 0.04)
            t.ballHighlight = color(1, 0.78, 0.45, 0.45)
            t.ballTrail = NSColor(calibratedRed: 0.55, green: 1, blue: 0.35, alpha: 1)
            t.backgroundBase = color(0.04, 0.02, 0.07)
            t.usesBackgroundImage = false
            t.backgroundGlowInner = color(0.22, 0.08, 0.30, 0.55)
            t.backgroundGlowOuter = color(0.04, 0.02, 0.07, 0)
            t.glassFill = color(0.05, 0.02, 0.08, 0.86)
            t.glassStroke = color(1, 0.52, 0.08, 0.40)
            t.cardFill = color(0.08, 0.03, 0.12, 0.90)
            t.accent = NSColor(calibratedRed: 1, green: 0.55, blue: 0.08, alpha: 1)
            t.ghostFill = color(0.20, 0.10, 0.25)
            t.teamA = NSColor(calibratedRed: 1, green: 0.50, blue: 0.05, alpha: 1)
            t.teamB = NSColor(calibratedRed: 0.55, green: 1, blue: 0.25, alpha: 1)
            t.glowStrength = 0.6
            // Slime lime → candy-corn yellow → pumpkin
            t.clockGradient = [
                color(0.62, 1, 0.30),
                color(1, 0.82, 0.20),
                color(1, 0.48, 0.04)]
            t.clockGlow = color(1, 0.50, 0.05, 0.50)
            return t
        case .christmas:
            // Candy Cane Classic: evergreen and crimson, tinsel net, ornament ball, snow.
            var t = Theme.classic
            t.courtSurface = color(0.08, 0.38, 0.22)
            t.serviceBox = color(0.62, 0.07, 0.12)
            t.courtLine = color(1, 1, 1, 0.97)
            t.grainRow = color(0, 0, 0, 0.12)
            t.grainCol = color(0, 0, 0, 0.05)
            t.netMesh = color(0.03, 0.10, 0.06, 0.50)
            t.netStrand = color(0.08, 0.20, 0.12, 0.65)
            t.netTape = color(1, 0.80, 0.22, 0.98)
            t.netPost = color(0.30, 0.18, 0.06)
            t.ballOutline = color(0.32, 0.02, 0.04)
            t.ballBody = color(0.86, 0.06, 0.12)
            t.ballHighlight = color(1, 0.88, 0.88, 0.65)
            t.ballTrail = NSColor(calibratedRed: 1, green: 0.86, blue: 0.35, alpha: 1)
            t.backgroundBase = color(0.02, 0.07, 0.10)
            t.usesBackgroundImage = false
            t.backgroundGlowInner = color(0.06, 0.24, 0.20, 0.60)
            t.backgroundGlowOuter = color(0.02, 0.07, 0.10, 0)
            t.glassFill = color(0.02, 0.10, 0.07, 0.84)
            t.glassStroke = color(1, 0.82, 0.30, 0.40)
            t.cardFill = color(0.04, 0.14, 0.10, 0.90)
            t.accent = NSColor(calibratedRed: 1, green: 0.82, blue: 0.25, alpha: 1)
            t.teamA = NSColor(calibratedRed: 1, green: 0.18, blue: 0.22, alpha: 1)
            t.teamB = NSColor(calibratedRed: 0.25, green: 0.90, blue: 0.40, alpha: 1)
            // Gold → snow → candy red
            t.clockGradient = [
                color(1, 0.82, 0.25),
                color(1, 0.97, 0.88),
                color(1, 0.22, 0.26)]
            t.clockGlow = color(1, 0.82, 0.30, 0.45)
            return t
        case .fourthOfJuly:
            // Star-Spangled Smash: striped kitchen, starry boxes, comet ball, fireworks.
            var t = Theme.classic
            t.courtSurface = color(0.80, 0.10, 0.16)
            t.serviceBox = color(0.07, 0.15, 0.42)
            t.courtLine = color(1, 1, 1, 0.97)
            t.grainRow = color(0, 0, 0, 0.08)
            t.grainCol = color(0, 0, 0, 0.04)
            t.netMesh = color(0.02, 0.04, 0.12, 0.55)
            t.netStrand = color(0.75, 0.80, 0.95, 0.35)
            t.netTape = color(1, 1, 1, 0.98)
            t.netPost = color(0.05, 0.07, 0.18)
            t.ballOutline = color(0.05, 0.08, 0.25)
            t.ballBody = color(0.98, 0.98, 1)
            t.ballHighlight = color(1, 1, 1, 0.70)
            t.ballTrail = NSColor(calibratedRed: 1, green: 0.30, blue: 0.20, alpha: 1)
            t.backgroundBase = color(0.01, 0.02, 0.08)
            t.usesBackgroundImage = false
            t.backgroundGlowInner = color(0.08, 0.12, 0.35, 0.55)
            t.backgroundGlowOuter = color(0.01, 0.02, 0.08, 0)
            t.glassFill = color(0.01, 0.03, 0.12, 0.86)
            t.glassStroke = color(1, 1, 1, 0.30)
            t.cardFill = color(0.03, 0.06, 0.18, 0.90)
            t.accent = NSColor(calibratedRed: 1, green: 0.30, blue: 0.25, alpha: 1)
            t.teamA = NSColor(calibratedRed: 1, green: 0.22, blue: 0.25, alpha: 1)
            t.teamB = NSColor(calibratedRed: 0.35, green: 0.60, blue: 1, alpha: 1)
            // Red → white → blue
            t.clockGradient = [
                color(1, 0.30, 0.30),
                color(1, 1, 1),
                color(0.40, 0.62, 1)]
            t.clockGlow = color(1, 1, 1, 0.40)
            return t
        }
    }

    private func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: r, green: g, blue: b, alpha: a)
    }
}
