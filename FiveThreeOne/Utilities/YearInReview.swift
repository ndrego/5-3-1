import Foundation

/// A year of training summarized for the Year in Review cards: totals,
/// consistency, monthly volume, best lifts and most-trained exercises.
/// Volume and sets count working sets only (no warm-ups), as elsewhere in
/// the app; unilateral work counts twice.
struct YearInReview: Equatable {
    struct Month: Equatable, Identifiable {
        let month: Int          // 1...12
        let volume: Double
        let sessions: Int
        var id: Int { month }
    }

    struct BestLift: Equatable, Identifiable {
        let lift: Lift
        let estimatedMax: Double  // Epley
        let weight: Double
        let reps: Int
        let date: Date
        var id: Lift { lift }
    }

    struct ExerciseCount: Equatable, Identifiable {
        let name: String
        let sessions: Int
        let sets: Int
        var id: String { name }
    }

    let year: Int
    let workouts: Int
    let firstDate: Date?
    let lastDate: Date?
    let seconds: Int
    let calories: Double
    let sets: Int
    let reps: Int
    let volume: Double
    /// ISO week numbers (1...53) with at least one workout.
    let weeksTrained: Set<Int>
    let longestStreak: Int
    /// Workouts per weekday, Monday first.
    let weekdays: [Int]
    let months: [Month]
    let bestLifts: [BestLift]
    let topExercises: [ExerciseCount]
    /// First workout from a rep-range template this year, if any.
    let firstRepRangeDate: Date?
    let repRangeSessions: Int

    static let blueWhaleLbs = 330_000.0

    var hasEnoughData: Bool { workouts >= 5 }

    var bestMonth: Month? { months.max { $0.volume < $1.volume } }

    /// Weekday names (Mon...Sun) with the most workouts; several on a tie.
    var favoriteDays: [String] {
        guard let top = weekdays.max(), top > 0 else { return [] }
        let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        return weekdays.indices.filter { weekdays[$0] == top }.map { names[$0] }
    }

    init(workouts all: [CompletedWorkout], year: Int, calendar: Calendar = .current) {
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = calendar.timeZone
        let list = all.filter { calendar.component(.year, from: $0.date) == year }.sorted { $0.date < $1.date }

        self.year = year
        workouts = list.count
        firstDate = list.first?.date
        lastDate = list.last?.date
        seconds = list.reduce(0) { $0 + $1.durationSeconds }
        calories = list.reduce(0) { $0 + ($1.estimatedCalories ?? 0) }

        var sets = 0, reps = 0, volume = 0.0
        var monthVolume = [Double](repeating: 0, count: 12)
        var monthSessions = [Int](repeating: 0, count: 12)
        var weekdays = [Int](repeating: 0, count: 7)
        var weeks = Set<Int>()
        var exSets: [String: Int] = [:]
        var exSessions: [String: Int] = [:]
        var best: [Lift: BestLift] = [:]
        var repRange: [Date] = []

        for workout in list {
            let month = calendar.component(.month, from: workout.date)
            monthSessions[month - 1] += 1
            // Calendar weekday: 1 = Sunday ... 7 = Saturday -> Monday-first index.
            weekdays[(calendar.component(.weekday, from: workout.date) + 5) % 7] += 1
            if iso.component(.yearForWeekOfYear, from: workout.date) == year {
                weeks.insert(iso.component(.weekOfYear, from: workout.date))
            }
            if workout.templateName.contains("(Reps)") { repRange.append(workout.date) }

            for perf in workout.exercisePerformances {
                let working = perf.sets.filter { $0.isComplete && $0.setType != .warmup }
                guard !working.isEmpty else { continue }
                let factor = perf.isUnilateral == true ? 2.0 : 1.0
                exSessions[perf.exerciseName, default: 0] += 1
                exSets[perf.exerciseName, default: 0] += working.count
                let lift = perf.mainLift.flatMap(Lift.init(rawValue:)) ?? Lift.allCases.first { $0.displayName == perf.exerciseName }
                for set in working {
                    sets += 1
                    reps += set.actualReps
                    let v = set.weight * Double(set.actualReps) * factor
                    volume += v
                    monthVolume[month - 1] += v
                    if let lift, set.weight > 0 {
                        let e1rm = set.weight * (1 + Double(set.actualReps) / 30)
                        if e1rm > best[lift]?.estimatedMax ?? 0 {
                            best[lift] = BestLift(lift: lift, estimatedMax: e1rm, weight: set.weight,
                                                  reps: set.actualReps, date: workout.date)
                        }
                    }
                }
            }
        }

        self.sets = sets
        self.reps = reps
        self.volume = volume
        self.weekdays = weekdays
        weeksTrained = weeks
        months = (1...12).map { Month(month: $0, volume: monthVolume[$0 - 1], sessions: monthSessions[$0 - 1]) }
        bestLifts = Lift.allCases.compactMap { best[$0] }
        topExercises = exSets.map { ExerciseCount(name: $0.key, sessions: exSessions[$0.key] ?? 0, sets: $0.value) }
            .sorted { $0.sets != $1.sets ? $0.sets > $1.sets : $0.name < $1.name }
            .prefix(8).map { $0 }
        firstRepRangeDate = repRange.first
        repRangeSessions = repRange.count

        var longest = 0, run = 0, previous: Int?
        for week in weeks.sorted() {
            run = (previous.map { week == $0 + 1 } ?? false) ? run + 1 : 1
            longest = max(longest, run)
            previous = week
        }
        longestStreak = longest
    }

    /// Years that have workouts, newest first.
    static func years(in workouts: [CompletedWorkout], calendar: Calendar = .current) -> [Int] {
        Set(workouts.map { calendar.component(.year, from: $0.date) }).sorted(by: >)
    }
}
