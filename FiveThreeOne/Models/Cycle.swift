import Foundation
import SwiftData

@Model
final class Cycle {
    var number: Int
    var startDate: Date
    var trainingMaxes: [String: Double]  // Keyed by Lift.rawValue
    var variant: String  // ProgramVariant.rawValue
    var isComplete: Bool
    /// 1RMs the training maxes were computed from, when entered as 1RMs.
    /// Optional so existing stores migrate without a schema version bump.
    var oneRepMaxes: [String: Double]?

    init(
        number: Int = 1,
        startDate: Date = .now,
        trainingMaxes: [String: Double] = [:],
        variant: ProgramVariant = .standard,
        isComplete: Bool = false
    ) {
        self.number = number
        self.startDate = startDate
        self.trainingMaxes = trainingMaxes
        self.variant = variant.rawValue
        self.isComplete = isComplete
    }

    var programVariant: ProgramVariant {
        get { ProgramVariant(rawValue: variant) ?? .standard }
        set { variant = newValue.rawValue }
    }

    func trainingMax(for lift: Lift) -> Double {
        trainingMaxes[lift.rawValue] ?? 0
    }

    func setTrainingMax(_ value: Double, for lift: Lift) {
        trainingMaxes[lift.rawValue] = value
    }

    /// The 1RM behind this lift's training max: the one the user entered if
    /// still consistent with the TM, otherwise back-calculated as TM ÷ TM%.
    func oneRepMax(for lift: Lift, tmPercentage: Double, roundTo: Double = 5) -> Double {
        let tm = trainingMax(for: lift)
        guard tm > 0 else { return 0 }
        if let stored = oneRepMaxes?[lift.rawValue], stored > 0,
           roundTo > 0, abs((stored * tmPercentage / roundTo).rounded() * roundTo - tm) < 0.01 {
            return stored
        }
        guard tmPercentage > 0 else { return tm }
        return (tm / tmPercentage).rounded()
    }

    /// Create the next cycle with auto-progressed training maxes
    func nextCycle() -> Cycle {
        var newMaxes: [String: Double] = [:]
        for lift in Lift.allCases {
            let currentTM = trainingMax(for: lift)
            newMaxes[lift.rawValue] = currentTM + lift.progressionIncrement
        }
        return Cycle(
            number: number + 1,
            startDate: .now,
            trainingMaxes: newMaxes,
            variant: programVariant
        )
    }
}
