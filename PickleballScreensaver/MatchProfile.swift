import Foundation

enum MatchProfile: String, CaseIterable {
    case casual
    case dinkBattle = "dink-battle"
    case fastHands = "fast-hands"
    case powerGame = "power-game"

    var title: String {
        switch self {
        case .casual: return "Casual"
        case .dinkBattle: return "Dink Battle"
        case .fastHands: return "Fast Hands"
        case .powerGame: return "Power Game"
        }
    }

    var summary: String {
        switch self {
        case .casual:
            return "Balanced rallies with a mix of dinks, drives, and speed-ups."
        case .dinkBattle:
            return "Patient kitchen exchanges with fewer attacks and more cross-court placement."
        case .fastHands:
            return "Short kitchen patterns that escalate quickly into hands battles."
        case .powerGame:
            return "More third-shot drives, decisive attacks, lobs, and quick points."
        }
    }

    var tuning: RallyTuning {
        switch self {
        case .casual:
            return RallyTuning(
                thirdDriveFrac: 0.50, dinkCrossFrac: 0.80, endingErrorFrac: 0.66,
                speedupProbPerDink: 0.07, lobProb: 0.03, runAroundProb: 0.30
            )
        case .dinkBattle:
            return RallyTuning(
                thirdDriveFrac: 0.20, dinkCrossFrac: 0.92, endingErrorFrac: 0.72,
                speedupProbPerDink: 0.025, lobProb: 0.06, runAroundProb: 0.38
            )
        case .fastHands:
            return RallyTuning(
                thirdDriveFrac: 0.45, dinkCrossFrac: 0.68, endingErrorFrac: 0.55,
                speedupProbPerDink: 0.18, lobProb: 0.02, runAroundProb: 0.24
            )
        case .powerGame:
            return RallyTuning(
                thirdDriveFrac: 0.82, dinkCrossFrac: 0.60, endingErrorFrac: 0.60,
                speedupProbPerDink: 0.12, lobProb: 0.09, runAroundProb: 0.45
            )
        }
    }

    func apply(to engine: RallyEngine) {
        let tuning = tuning
        engine.thirdDriveFrac = tuning.thirdDriveFrac
        engine.dinkCrossFrac = tuning.dinkCrossFrac
        engine.endingErrorFrac = tuning.endingErrorFrac
        engine.speedupProbPerDink = tuning.speedupProbPerDink
        engine.lobProb = tuning.lobProb
        engine.runAroundProb = tuning.runAroundProb
    }
}

struct RallyTuning: Equatable {
    let thirdDriveFrac: CGFloat
    let dinkCrossFrac: CGFloat
    let endingErrorFrac: CGFloat
    let speedupProbPerDink: CGFloat
    let lobProb: CGFloat
    let runAroundProb: CGFloat
}
