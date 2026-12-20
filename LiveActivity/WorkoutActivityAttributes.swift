import ActivityKit
import Foundation

/// Live Activity for a workout in progress: current set and rest countdown on
/// the Lock Screen and in the Dynamic Island (and the watch's Smart Stack).
/// Shared by the app (which starts and updates it) and the widget extension
/// (which draws it).
struct WorkoutActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var exerciseName: String = ""
        var setNumber: Int = 0
        var totalSets: Int = 0
        var weight: Double = 0
        var targetReps: Int = 0
        var isAMRAP = false
        var isTimed = false
        var restEndsAt: Date?
        var restTotalSeconds: Int = 0
        var exerciseTimerEndsAt: Date?

        var isResting: Bool { (restEndsAt ?? .distantPast) > .now }

        var setSummary: String {
            guard !exerciseName.isEmpty else { return "" }
            var parts: [String] = []
            if totalSets > 0 { parts.append("Set \(setNumber) of \(totalSets)") }
            var load = ""
            if weight > 0 { load = weight == weight.rounded() ? "\(Int(weight)) lbs" : String(format: "%.1f lbs", weight) }
            if targetReps > 0 {
                let reps = "\(targetReps)\(isAMRAP ? "+" : "") \(isTimed ? "sec" : "reps")"
                load = load.isEmpty ? reps : "\(load) × \(reps)"
            }
            if !load.isEmpty { parts.append(load) }
            return parts.joined(separator: " · ")
        }
    }

    var workoutID: String
    var title: String
    var startedAt: Date
}
