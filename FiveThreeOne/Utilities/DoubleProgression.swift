import Foundation

/// Double progression: pick a rep range (say 8–12). Keep the weight and add
/// reps each session until every set reaches the top of the range, then add
/// a small amount of weight and start again at the bottom.
enum DoubleProgression {

    struct PlannedSet: Equatable {
        var weight: Double
        var reps: Int
    }

    struct Plan: Equatable {
        var sets: [PlannedSet]
        /// Weight added since last time, when the top of the range was reached.
        var weightIncrease: Double?
    }

    static let defaultIncrement: Double = 5

    /// Next session's sets for one exercise.
    /// - Parameters:
    ///   - previous: the sets from the last time this exercise was done. Only
    ///     completed accessory sets count; 5/3/1 main/warmup sets (the same
    ///     exercise done as a main lift) are ignored.
    ///   - defaultWeight: starting weight when there's no usable history.
    static func plan(
        previous: [CompletedSet],
        setCount: Int,
        repRange: ClosedRange<Int>,
        increment: Double,
        defaultWeight: Double?
    ) -> Plan {
        let count = max(setCount, 1)
        let history = previous.filter { $0.isComplete && $0.setType == .accessory }

        guard let last = history.last else {
            let set = PlannedSet(weight: defaultWeight ?? 0, reps: repRange.lowerBound)
            return Plan(sets: Array(repeating: set, count: count), weightIncrease: nil)
        }

        func previousSet(_ i: Int) -> CompletedSet {
            i < history.count ? history[i] : last
        }

        let reachedTop = history.count >= count
            && history.prefix(count).allSatisfy { $0.actualReps >= repRange.upperBound }

        if reachedTop && increment > 0 {
            let sets = (0..<count).map { i in
                PlannedSet(weight: previousSet(i).weight + increment, reps: repRange.lowerBound)
            }
            return Plan(sets: sets, weightIncrease: increment)
        }

        let sets = (0..<count).map { i in
            let prev = previousSet(i)
            let target = i < history.count ? prev.actualReps + 1 : prev.actualReps
            return PlannedSet(weight: prev.weight, reps: min(max(target, repRange.lowerBound), repRange.upperBound))
        }
        return Plan(sets: sets, weightIncrease: nil)
    }

    // MARK: - Warm-ups

    /// Ramp for working sets in the 6–15 rep range: ~40% × 8, 60% × 5, 80% × 3.
    static let warmupScheme: [(fraction: Double, reps: Int)] = [(0.4, 8), (0.6, 5), (0.8, 3)]

    /// Warm-up sets leading to `workingWeight`. Never lighter than
    /// `minimumWeight` (the empty bar), never as heavy as the working weight,
    /// and no two at the same weight.
    static func warmupSets(workingWeight: Double, minimumWeight: Double, roundTo: Double) -> [PlannedSet] {
        guard workingWeight > minimumWeight, roundTo > 0 else { return [] }
        var result: [PlannedSet] = []
        for step in warmupScheme {
            let weight = max(((workingWeight * step.fraction) / roundTo).rounded() * roundTo, minimumWeight)
            guard weight < workingWeight, !result.contains(where: { $0.weight == weight }) else { continue }
            result.append(PlannedSet(weight: weight, reps: step.reps))
        }
        return result
    }
}
