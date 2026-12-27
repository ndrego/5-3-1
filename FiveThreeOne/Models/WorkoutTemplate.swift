import Foundation
import SwiftData

@Model
final class WorkoutTemplate {
    var id: UUID
    var name: String
    var sortOrder: Int
    var exerciseEntries: [TemplateExerciseEntry]

    init(
        name: String,
        sortOrder: Int = 0,
        exerciseEntries: [TemplateExerciseEntry] = []
    ) {
        self.id = UUID()
        self.name = name
        self.sortOrder = sortOrder
        self.exerciseEntries = exerciseEntries
    }

    /// The main 5/3/1 lifts in this template
    var mainLifts: [Lift] {
        exerciseEntries.compactMap { $0.lift }
    }

    enum Kind: CaseIterable {
        case fiveThreeOne, repRange, other

        var title: String {
            switch self {
            case .fiveThreeOne: "5/3/1"
            case .repRange: "Rep Ranges"
            case .other: "Other"
            }
        }
    }

    /// 5/3/1 if it has any main lift; rep-range if any exercise has a rep range.
    var kind: Kind {
        if !mainLifts.isEmpty { return .fiveThreeOne }
        if exerciseEntries.contains(where: { $0.repRange != nil }) { return .repRange }
        return .other
    }

    static func seedDefaults(in context: ModelContext) {
        let descriptor = FetchDescriptor<WorkoutTemplate>()
        let count = (try? context.fetchCount(descriptor)) ?? 0
        guard count == 0 else { return }

        let templates = [
            WorkoutTemplate(
                name: "Deadlift + Bench",
                sortOrder: 0,
                exerciseEntries: [
                    TemplateExerciseEntry(exerciseName: "Deadlift", mainLift: Lift.deadlift.rawValue, sortOrder: 0),
                    TemplateExerciseEntry(exerciseName: "Bench Press", mainLift: Lift.bench.rawValue, sortOrder: 1),
                    TemplateExerciseEntry(exerciseName: "Triceps Dip", sortOrder: 2),
                    TemplateExerciseEntry(exerciseName: "Bicep Curl (Dumbbell)", sortOrder: 3),
                    TemplateExerciseEntry(exerciseName: "Bent Over Row", sortOrder: 4),
                ]
            ),
            WorkoutTemplate(
                name: "Squat + OHP",
                sortOrder: 1,
                exerciseEntries: [
                    TemplateExerciseEntry(exerciseName: "Squat", mainLift: Lift.squat.rawValue, sortOrder: 0),
                    TemplateExerciseEntry(exerciseName: "Overhead Press", mainLift: Lift.overheadPress.rawValue, sortOrder: 1),
                    TemplateExerciseEntry(exerciseName: "Plank", sortOrder: 2),
                    TemplateExerciseEntry(exerciseName: "Side Plank", sortOrder: 3),
                    TemplateExerciseEntry(exerciseName: "Bicycle Crunch", sortOrder: 4),
                    TemplateExerciseEntry(exerciseName: "Sit Up", sortOrder: 5),
                    TemplateExerciseEntry(exerciseName: "Side Bend (Dumbbell)", sortOrder: 6),
                ]
            ),
            WorkoutTemplate(
                name: "RDL + Split Squats",
                sortOrder: 2,
                exerciseEntries: [
                    TemplateExerciseEntry(exerciseName: "Bulgarian Split Squat", sortOrder: 0),
                    TemplateExerciseEntry(exerciseName: "Romanian Deadlift", sortOrder: 1),
                    TemplateExerciseEntry(exerciseName: "Overhead Squat", sortOrder: 2),
                    TemplateExerciseEntry(exerciseName: "Pull Up", sortOrder: 3),
                    TemplateExerciseEntry(exerciseName: "Hanging Knee Raise", sortOrder: 4),
                    TemplateExerciseEntry(exerciseName: "Seated Row (Cable)", sortOrder: 5),
                ]
            ),
            WorkoutTemplate(
                name: "Power Cleaning Fun",
                sortOrder: 3,
                exerciseEntries: [
                    TemplateExerciseEntry(exerciseName: "Power Clean", sortOrder: 0),
                    TemplateExerciseEntry(exerciseName: "Clean and Jerk", sortOrder: 1),
                    TemplateExerciseEntry(exerciseName: "Chest Fly", sortOrder: 2),
                    TemplateExerciseEntry(exerciseName: "Reverse Fly (Cable)", sortOrder: 3),
                    TemplateExerciseEntry(exerciseName: "Standing Calf Raise", sortOrder: 4),
                    TemplateExerciseEntry(exerciseName: "Back Extension", sortOrder: 5),
                    TemplateExerciseEntry(exerciseName: "Front Squat", sortOrder: 6),
                ]
            ),
        ]

        for template in templates {
            context.insert(template)
        }
    }
}

// MARK: - Rep-range (double progression) templates

extension WorkoutTemplate {
    /// Lighter, higher-rep versions of the weekly split, using double
    /// progression. Starting weights are about 60–65% of recent estimated
    /// maxes; they're only used the first time (after that, history drives it).
    static func repRangeTemplates() -> [(name: String, entries: [TemplateExerciseEntry])] {
        typealias E = TemplateExerciseEntry
        func e(_ name: String, _ order: Int, sets: Int = 3, _ low: Int, _ high: Int, weight: Double?,
               add: Double? = nil, rest: Int? = nil, superset: Int? = nil, sub: Int? = nil,
               warmup: Bool = false) -> E {
            E(exerciseName: name, sortOrder: order, supersetGroup: superset, defaultSets: sets,
              defaultWeight: weight, defaultReps: low, supersetSubGroup: sub, defaultRestSeconds: rest,
              repRangeMax: high, weightIncrement: add, warmupSets: warmup ? true : nil)
        }
        func timed(_ name: String, _ order: Int, sets: Int, superset: Int, sub: Int? = nil, rest: Int? = nil) -> E {
            E(exerciseName: name, sortOrder: order, supersetGroup: superset, defaultSets: sets,
              supersetSubGroup: sub, defaultRestSeconds: rest)
        }
        return [
            ("Deadlift + Bench (Reps)", [
                e("Deadlift", 0, 6, 8, weight: 245, add: 10, rest: 150, warmup: true),
                e("Bench Press", 1, 8, 10, weight: 145, add: 5, rest: 120, warmup: true),
                e("Bent Over Row", 2, 8, 12, weight: 95, add: 5, rest: 90),
                e("Bicep Curl (Dumbbell)", 3, 10, 12, weight: 25, add: 5, superset: 1),
                e("Triceps Dip", 4, 8, 15, weight: 0, add: 0, rest: 90, superset: 1),
            ]),
            ("RDL + Split Squats (Reps)", [
                e("Romanian Deadlift", 0, 8, 10, weight: 155, add: 10, rest: 120, warmup: true),
                e("Bulgarian Split Squat", 1, 8, 10, weight: 115, add: 5, rest: 120, warmup: true),
                e("Pull Up", 2, 5, 10, weight: 0, add: 0, superset: 1),
                e("Hanging Knee Raise", 3, 10, 15, weight: 0, add: 0, rest: 90, superset: 1),
                e("Seated Row (Cable)", 4, 10, 12, weight: 70, add: 5, rest: 90),
            ]),
            ("Squat + OHP (Reps)", [
                e("Squat", 0, 6, 8, weight: 225, add: 10, rest: 150, warmup: true),
                e("Overhead Press", 1, 8, 10, weight: 85, add: 5, rest: 120, warmup: true),
                timed("Plank", 2, sets: 2, superset: 1, sub: 1),
                E(exerciseName: "Sit Up", sortOrder: 3, supersetGroup: 1, defaultSets: 1, supersetSubGroup: 2),
                timed("Side Plank", 4, sets: 1, superset: 1, sub: 2),
                e("Side Bend (Dumbbell)", 5, sets: 2, 10, 15, weight: 45, add: 5, superset: 1, sub: 1),
                E(exerciseName: "Bicycle Crunch", sortOrder: 6, supersetGroup: 1, defaultSets: 3, defaultRestSeconds: 60),
            ]),
            ("Friday Funday (Reps)", [
                // No squat pattern here: legs get Thursday's squats and Monday's
                // split squats; Friday stays a lighter day.
                e("Standing Calf Raise", 0, 10, 15, weight: 185, add: 10, rest: 90),
                e("Chest Fly", 1, 10, 15, weight: 30, add: 5, superset: 1),
                e("Reverse Fly (Cable)", 2, 12, 15, weight: 20, add: 5, rest: 90, superset: 1),
                e("Back Extension", 3, 10, 15, weight: 35, add: 10, rest: 90),
                e("Plank Pull-Through (Kettlebell)", 4, sets: 2, 10, 12, weight: 16, add: 4, superset: 2),
                e("Ab Rollout (Stability Ball)", 5, sets: 2, 10, 15, weight: 0, add: 0, rest: 90, superset: 2),
            ]),
        ]
    }

    /// Insert any rep-range templates not already present (matched by name).
    /// For ones already present, switch on warm-ups where the built-in version
    /// has them and the user hasn't decided either way (templates added before
    /// warm-ups existed). Returns how many templates were added.
    @discardableResult
    static func addRepRangeTemplates(in context: ModelContext) -> Int {
        let existing = (try? context.fetch(FetchDescriptor<WorkoutTemplate>())) ?? []
        let byName = Dictionary(existing.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var nextOrder = (existing.map(\.sortOrder).max() ?? -1) + 1
        var added = 0
        for t in repRangeTemplates() {
            if let template = byName[t.name] {
                var entries = template.exerciseEntries
                var changed = false
                for i in entries.indices where entries[i].warmupSets == nil && entries[i].supersetGroup == nil {
                    let builtIn = t.entries.first { $0.exerciseName == entries[i].exerciseName }
                    if builtIn?.warmupSets == true {
                        entries[i].warmupSets = true
                        changed = true
                    }
                }
                if changed { template.exerciseEntries = entries }
                continue
            }
            context.insert(WorkoutTemplate(name: t.name, sortOrder: nextOrder, exerciseEntries: t.entries))
            nextOrder += 1
            added += 1
        }
        try? context.save()
        return added
    }

    /// One-time repair (Dec 2026): saving template changes after a workout used
    /// to count warm-up sets as working sets, so exercises with warm-ups went
    /// from 3 working sets to 6. Resets built-in rep-range exercises whose set
    /// count grew by exactly their warm-ups (1–3) back to the built-in count.
    static func repairWarmupInflatedSetCounts(in context: ModelContext) {
        let key = "repair.warmupInflatedSetCounts.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let builtIns = Dictionary(uniqueKeysWithValues: repRangeTemplates().map { ($0.name, $0.entries) })
        for template in (try? context.fetch(FetchDescriptor<WorkoutTemplate>())) ?? [] {
            guard let originals = builtIns[template.name] else { continue }
            var entries = template.exerciseEntries
            var changed = false
            for i in entries.indices where entries[i].warmupSets == true {
                guard let original = originals.first(where: { $0.exerciseName == entries[i].exerciseName }),
                      let builtInSets = original.defaultSets,
                      let current = entries[i].defaultSets,
                      (1...3).contains(current - builtInSets) else { continue }
                entries[i].defaultSets = builtInSets
                changed = true
            }
            if changed { template.exerciseEntries = entries }
        }
        try? context.save()
        UserDefaults.standard.set(true, forKey: key)
    }
}

struct TemplateExerciseEntry: Codable, Identifiable, Hashable {
    var id: UUID
    var exerciseName: String
    var mainLift: String?  // Lift.rawValue if this is a 5/3/1 lift, nil for accessories
    var sortOrder: Int
    var supersetGroup: Int?     // Exercises with same non-nil value are supersetted
    var defaultSets: Int?        // nil = use previous history or 3
    var defaultWeight: Double?   // nil = use previous history
    var defaultReps: Int?        // nil = use previous history
    var supersetSubGroup: Int?   // nil = every round, 1/2/... = alternating sub-group
    var defaultRestSeconds: Int? // nil = use global default from UserSettings
    /// Top of the rep range for double progression. When set, `defaultReps` is
    /// the bottom of the range: work up from `defaultReps` to `repRangeMax` at a
    /// weight, then add `weightIncrement` and start again at the bottom.
    var repRangeMax: Int?
    var weightIncrement: Double?  // nil = 5 lbs
    /// Generate warm-up sets ramping up to the first working weight
    /// (rep-range exercises outside supersets). nil = off.
    var warmupSets: Bool?

    init(exerciseName: String, mainLift: String? = nil, sortOrder: Int = 0, supersetGroup: Int? = nil, defaultSets: Int? = nil, defaultWeight: Double? = nil, defaultReps: Int? = nil, supersetSubGroup: Int? = nil, defaultRestSeconds: Int? = nil, repRangeMax: Int? = nil, weightIncrement: Double? = nil, warmupSets: Bool? = nil) {
        self.id = UUID()
        self.exerciseName = exerciseName
        self.mainLift = mainLift
        self.sortOrder = sortOrder
        self.supersetGroup = supersetGroup
        self.defaultSets = defaultSets
        self.defaultWeight = defaultWeight
        self.defaultReps = defaultReps
        self.supersetSubGroup = supersetSubGroup
        self.defaultRestSeconds = defaultRestSeconds
        self.repRangeMax = repRangeMax
        self.weightIncrement = weightIncrement
        self.warmupSets = warmupSets
    }

    /// Rep range for double progression, if this exercise uses one.
    var repRange: ClosedRange<Int>? {
        guard !isMainLift, let max = repRangeMax else { return nil }
        let min = Swift.min(defaultReps ?? max, max)
        return min...max
    }

    var isMainLift: Bool { mainLift != nil }

    var lift: Lift? { mainLift.flatMap { Lift(rawValue: $0) } }
}
