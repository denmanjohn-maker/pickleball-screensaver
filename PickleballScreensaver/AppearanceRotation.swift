import Foundation

struct AppearanceRotationSchedule {
    let presets: [AppearancePreset]
    let interval: TimeInterval
    private(set) var index: Int
    private(set) var nextBoundary: TimeInterval

    init?(presets: [AppearancePreset], interval: TimeInterval, startingAt now: TimeInterval,
          initial: AppearancePreset? = nil) {
        guard !presets.isEmpty, interval > 0 else { return nil }
        self.presets = presets
        self.interval = interval
        if let initial, let initialIndex = presets.firstIndex(of: initial) {
            index = initialIndex
        } else {
            index = 0
        }
        nextBoundary = now + interval
    }

    var current: AppearancePreset { presets[index] }

    mutating func advanceIfNeeded(at now: TimeInterval) -> AppearancePreset? {
        guard now >= nextBoundary else { return nil }
        let elapsedIntervals = Int(floor((now - nextBoundary) / interval)) + 1
        index = (index + elapsedIntervals) % presets.count
        nextBoundary += TimeInterval(elapsedIntervals) * interval
        return current
    }
}
