import Foundation
import SwiftData

/// Finds the most recent performance for a given exercise across all completed workouts.
struct PreviousPerformanceLookup {

    /// Returns the most recent ExercisePerformance for the given exercise name.
    static func lastPerformance(
        exerciseName: String,
        in context: ModelContext
    ) -> ExercisePerformance? {
        let descriptor = FetchDescriptor<CompletedWorkout>(
            sortBy: [SortDescriptor(\CompletedWorkout.date, order: .reverse)]
        )
        guard let workouts = try? context.fetch(descriptor) else { return nil }

        for workout in workouts {
            if let match = workout.allExercisePerformances.first(where: {
                $0.exerciseName == exerciseName
            }) {
                return match
            }
        }
        return nil
    }

    /// Returns the most recent performance for a main lift by Lift enum.
    static func lastPerformance(
        lift: Lift,
        in context: ModelContext
    ) -> ExercisePerformance? {
        lastPerformance(exerciseName: lift.displayName, in: context)
    }

    /// Returns recent top-set weights for a given exercise (for sparkline charts).
    static func recentTopSets(
        exerciseName: String,
        limit: Int = 8,
        in context: ModelContext
    ) -> [(date: Date, weight: Double)] {
        let descriptor = FetchDescriptor<CompletedWorkout>(
            sortBy: [SortDescriptor(\CompletedWorkout.date, order: .reverse)]
        )
        guard let workouts = try? context.fetch(descriptor) else { return [] }

        var results: [(date: Date, weight: Double)] = []

        for workout in workouts {
            guard results.count < limit else { break }
            if let perf = workout.allExercisePerformances.first(where: { $0.exerciseName == exerciseName }),
               let best = perf.bestSet {
                results.append((date: workout.date, weight: best.weight))
            }
        }

        return results.reversed()
    }

    struct History {
        var last: ExercisePerformance?
        var recentTopSets: [(date: Date, weight: Double)] = []
    }

    /// `lastPerformance` and `recentTopSets` for several exercises with a single
    /// fetch and one pass over history (newest first), stopping as soon as every
    /// exercise is satisfied. Opening a workout used to fetch and decode the
    /// whole history twice per exercise, which froze the UI with imported data.
    static func history(
        for exerciseNames: Set<String>,
        recentLimit: Int = 8,
        onlyTemplate templateName: String? = nil,
        in context: ModelContext
    ) -> [String: History] {
        guard !exerciseNames.isEmpty else { return [:] }
        let descriptor = FetchDescriptor<CompletedWorkout>(
            sortBy: [SortDescriptor(\CompletedWorkout.date, order: .reverse)]
        )
        guard let workouts = try? context.fetch(descriptor) else { return [:] }

        var result: [String: History] = [:]
        var remaining = exerciseNames
        for workout in workouts {
            guard !remaining.isEmpty else { break }
            if let templateName, workout.templateName != templateName { continue }
            var seenInWorkout: Set<String> = []
            for perf in workout.allExercisePerformances where remaining.contains(perf.exerciseName) {
                // Same rule as the single-exercise lookups: first match per workout.
                guard seenInWorkout.insert(perf.exerciseName).inserted else { continue }
                var h = result[perf.exerciseName] ?? History()
                if h.last == nil { h.last = perf }
                if let best = perf.bestSet, h.recentTopSets.count < recentLimit {
                    h.recentTopSets.append((date: workout.date, weight: best.weight))
                }
                if h.recentTopSets.count >= recentLimit { remaining.remove(perf.exerciseName) }
                result[perf.exerciseName] = h
            }
        }
        for name in result.keys { result[name]?.recentTopSets.reverse() }
        return result
    }
}
