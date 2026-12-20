import Foundation
import SwiftData

/// Handles export and import of all app data as JSON for backup/restore.
struct BackupManager {

    // MARK: - Backup Data Structure

    struct BackupData: Codable {
        let version: Int
        let exportDate: Date
        let cycles: [CycleBackup]
        let workouts: [WorkoutBackup]
        let exercises: [ExerciseBackup]
        let templates: [TemplateBackup]
        let settings: SettingsBackup?

        static let currentVersion = 1
    }

    struct CycleBackup: Codable {
        let number: Int
        let startDate: Date
        let trainingMaxes: [String: Double]
        let variant: String
        let isComplete: Bool
        var oneRepMaxes: [String: Double]? = nil
    }

    struct WorkoutBackup: Codable {
        let date: Date
        let lift: String
        let cycleNumber: Int
        let weekNumber: Int
        let notes: String
        let durationSeconds: Int
        let variant: String
        let templateName: String
        let exercisePerformances: [ExercisePerformance]
        let averageHeartRate: Double?
        let estimatedCalories: Double?
    }

    struct ExerciseBackup: Codable {
        let name: String
        let category: String
        let isCustom: Bool
        let equipmentType: String
        let isUnilateral: Bool?
    }

    struct TemplateBackup: Codable {
        let name: String
        let sortOrder: Int
        let exerciseEntries: [TemplateExerciseEntry]
    }

    struct SettingsBackup: Codable {
        let barWeight: Double
        let trainingMaxPercentages: [String: Double]
        let availablePlates: [Double]
        let roundTo: Double
        let defaultRestSeconds: Int
        let supplementalRestSeconds: Int
        let accessoryRestSeconds: Int
        let warmupPercentages: [Double]?
        let warmupReps: [Int]?
        let recoveryHR: Int?
        let userAge: Int?
        let bodyWeightLbs: Double?
        let isMale: Bool?
        let appearanceMode: String?
        let repCountingEnabled: Bool?
        let repSensitivity: [String: Double]?
        let repTempo: [String: Double]?
        var fiveThreeOneEnabled: Bool? = nil
    }

    // MARK: - Export

    static func exportData(from context: ModelContext) throws -> Data {
        let cycles = try context.fetch(FetchDescriptor<Cycle>(sortBy: [SortDescriptor(\.number)]))
        let workouts = try context.fetch(FetchDescriptor<CompletedWorkout>(sortBy: [SortDescriptor(\.date)]))
        let exercises = try context.fetch(FetchDescriptor<Exercise>())
        let templates = try context.fetch(FetchDescriptor<WorkoutTemplate>())
        let settings = try context.fetch(FetchDescriptor<UserSettings>())

        let backup = BackupData(
            version: BackupData.currentVersion,
            exportDate: .now,
            cycles: cycles.map { c in
                CycleBackup(
                    number: c.number,
                    startDate: c.startDate,
                    trainingMaxes: c.trainingMaxes,
                    variant: c.variant,
                    isComplete: c.isComplete,
                    oneRepMaxes: c.oneRepMaxes
                )
            },
            workouts: workouts.map { w in
                WorkoutBackup(
                    date: w.date,
                    lift: w.lift,
                    cycleNumber: w.cycleNumber,
                    weekNumber: w.weekNumber,
                    notes: w.notes,
                    durationSeconds: w.durationSeconds,
                    variant: w.variant,
                    templateName: w.templateName,
                    exercisePerformances: w.allExercisePerformances,
                    averageHeartRate: w.averageHeartRate,
                    estimatedCalories: w.estimatedCalories
                )
            },
            exercises: exercises.map { e in
                ExerciseBackup(
                    name: e.name,
                    category: e.category,
                    isCustom: e.isCustom,
                    equipmentType: e.equipmentType,
                    isUnilateral: e.isUnilateral
                )
            },
            templates: templates.map { t in
                TemplateBackup(
                    name: t.name,
                    sortOrder: t.sortOrder,
                    exerciseEntries: t.exerciseEntries
                )
            },
            settings: settings.first.map { s in
                SettingsBackup(
                    barWeight: s.barWeight,
                    trainingMaxPercentages: s.trainingMaxPercentages,
                    availablePlates: s.availablePlates,
                    roundTo: s.roundTo,
                    defaultRestSeconds: s.defaultRestSeconds,
                    supplementalRestSeconds: s.supplementalRestSeconds,
                    accessoryRestSeconds: s.accessoryRestSeconds,
                    warmupPercentages: s.warmupPercentages,
                    warmupReps: s.warmupReps,
                    recoveryHR: s.recoveryHR,
                    userAge: s.userAge,
                    bodyWeightLbs: s.bodyWeightLbs,
                    isMale: s.isMale,
                    appearanceMode: s.appearanceMode,
                    repCountingEnabled: s.repCountingEnabled,
                    repSensitivity: s.repSensitivity,
                    repTempo: s.repTempo,
                    fiveThreeOneEnabled: s.fiveThreeOneEnabled
                )
            }
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(backup)
    }

    /// Generate a filename with the current date
    static func backupFilename() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return "531-backup-\(formatter.string(from: .now)).json"
    }

    // MARK: - Import

    struct RestoreResult {
        let cycles: Int
        let workouts: Int
        let exercises: Int
        let templates: Int
        let settingsRestored: Bool
    }

    /// Restore data from a backup JSON file. Clears existing data first.
    enum RestoreError: LocalizedError {
        case newerVersion(Int)

        var errorDescription: String? {
            switch self {
            case .newerVersion(let v):
                "This backup was made by a newer version of the app (format \(v)). Update the app, then restore."
            }
        }
    }

    /// Reject backups we can't understand and clamp values that would break the
    /// app (NaN or infinite weights, a zero rounding step or plate — which make
    /// the plate calculator loop forever — negative counts). Runs before any
    /// existing data is touched.
    static func sanitized(_ backup: BackupData) throws -> BackupData {
        guard backup.version <= BackupData.currentVersion else {
            throw RestoreError.newerVersion(backup.version)
        }
        func finite(_ v: Double, _ range: ClosedRange<Double>, else fallback: Double) -> Double {
            v.isFinite && range.contains(v) ? v : fallback
        }
        func finite(_ v: Double?, _ range: ClosedRange<Double>) -> Double? {
            guard let v, v.isFinite, range.contains(v) else { return nil }
            return v
        }
        func maxes(_ d: [String: Double]) -> [String: Double] {
            d.filter { $0.value.isFinite && (0...2_000).contains($0.value) }
        }
        func sets(_ performances: [ExercisePerformance]) -> [ExercisePerformance] {
            performances.map { p in
                var p = p
                p.sets = p.sets.map { set in
                    var set = set
                    set.weight = finite(set.weight, 0...5_000, else: 0)
                    set.targetReps = min(max(set.targetReps, 0), 10_000)
                    set.actualReps = min(max(set.actualReps, 0), 10_000)
                    set.averageHR = finite(set.averageHR, 0...300)
                    set.hrSamples = set.hrSamples?.filter { $0.isFinite && (0...300).contains($0) }
                    set.estimatedRPE = finite(set.estimatedRPE, 0...10)
                    set.restSeconds = set.restSeconds.map { min(max($0, 0), 3_600) }
                    return set
                }
                return p
            }
        }

        let cycles = backup.cycles.map { c in
            var c = c
            c = CycleBackup(number: c.number, startDate: c.startDate, trainingMaxes: maxes(c.trainingMaxes),
                            variant: c.variant, isComplete: c.isComplete, oneRepMaxes: c.oneRepMaxes.map(maxes))
            return c
        }
        let workouts = backup.workouts.map { w in
            WorkoutBackup(date: w.date, lift: w.lift, cycleNumber: w.cycleNumber, weekNumber: w.weekNumber,
                          notes: w.notes, durationSeconds: min(max(w.durationSeconds, 0), 86_400),
                          variant: w.variant, templateName: w.templateName,
                          exercisePerformances: sets(w.exercisePerformances),
                          averageHeartRate: finite(w.averageHeartRate, 0...300),
                          estimatedCalories: finite(w.estimatedCalories, 0...10_000))
        }
        let settings = backup.settings.map { s in
            var plates = s.availablePlates.filter { $0.isFinite && $0 > 0 && $0 <= 200 }
            if plates.isEmpty { plates = [45, 35, 25, 10, 5, 2.5] }
            var out = SettingsBackup(
                barWeight: finite(s.barWeight, 0...200, else: 45),
                trainingMaxPercentages: s.trainingMaxPercentages.filter { $0.value.isFinite && (0.5...1).contains($0.value) },
                availablePlates: plates,
                roundTo: finite(s.roundTo, 0.5...50, else: 5),
                defaultRestSeconds: min(max(s.defaultRestSeconds, 0), 3_600),
                supplementalRestSeconds: min(max(s.supplementalRestSeconds, 0), 3_600),
                accessoryRestSeconds: min(max(s.accessoryRestSeconds, 0), 3_600),
                warmupPercentages: s.warmupPercentages?.filter { $0.isFinite && (0...1.5).contains($0) },
                warmupReps: s.warmupReps?.map { min(max($0, 0), 100) },
                recoveryHR: s.recoveryHR.map { min(max($0, 0), 250) },
                userAge: s.userAge.map { min(max($0, 0), 120) },
                bodyWeightLbs: finite(s.bodyWeightLbs, 0...1_000),
                isMale: s.isMale,
                appearanceMode: s.appearanceMode,
                repCountingEnabled: s.repCountingEnabled,
                repSensitivity: s.repSensitivity,
                repTempo: s.repTempo
            )
            out.fiveThreeOneEnabled = s.fiveThreeOneEnabled
            return out
        }
        return BackupData(version: backup.version, exportDate: backup.exportDate, cycles: cycles,
                          workouts: workouts, exercises: backup.exercises, templates: backup.templates,
                          settings: settings)
    }

    static func restoreData(from data: Data, context: ModelContext) throws -> RestoreResult {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try sanitized(decoder.decode(BackupData.self, from: data))

        // Clear existing data
        try context.delete(model: CompletedWorkout.self)
        try context.delete(model: Cycle.self)
        try context.delete(model: Exercise.self)
        try context.delete(model: WorkoutTemplate.self)
        try context.delete(model: UserSettings.self)

        // Restore cycles
        for c in backup.cycles {
            let cycle = Cycle(
                number: c.number,
                startDate: c.startDate,
                trainingMaxes: c.trainingMaxes,
                variant: ProgramVariant(rawValue: c.variant) ?? .standard,
                isComplete: c.isComplete
            )
            cycle.oneRepMaxes = c.oneRepMaxes
            context.insert(cycle)
        }

        // Restore workouts
        for w in backup.workouts {
            let workout = CompletedWorkout(
                date: w.date,
                templateName: w.templateName,
                cycleNumber: w.cycleNumber,
                weekNumber: w.weekNumber,
                exercisePerformances: w.exercisePerformances,
                notes: w.notes,
                durationSeconds: w.durationSeconds,
                variant: ProgramVariant(rawValue: w.variant) ?? .standard,
                averageHeartRate: w.averageHeartRate,
                estimatedCalories: w.estimatedCalories
            )
            context.insert(workout)
        }

        // Restore exercises
        for e in backup.exercises {
            let exercise = Exercise(
                name: e.name,
                category: ExerciseCategory(rawValue: e.category) ?? .push,
                equipmentType: e.equipmentType,
                isCustom: e.isCustom,
                isUnilateral: e.isUnilateral ?? false
            )
            context.insert(exercise)
        }

        // Restore templates
        for t in backup.templates {
            let template = WorkoutTemplate(
                name: t.name,
                sortOrder: t.sortOrder,
                exerciseEntries: t.exerciseEntries
            )
            context.insert(template)
        }

        // Restore settings
        var settingsRestored = false
        if let s = backup.settings {
            let settings = UserSettings(
                barWeight: s.barWeight,
                trainingMaxPercentages: s.trainingMaxPercentages,
                availablePlates: s.availablePlates,
                roundTo: s.roundTo,
                defaultRestSeconds: s.defaultRestSeconds,
                supplementalRestSeconds: s.supplementalRestSeconds,
                accessoryRestSeconds: s.accessoryRestSeconds,
                warmupPercentages: s.warmupPercentages ?? UserSettings.defaultWarmupPercentages,
                warmupReps: s.warmupReps ?? UserSettings.defaultWarmupReps
            )
            settings.recoveryHR = s.recoveryHR
            settings.userAge = s.userAge
            settings.bodyWeightLbs = s.bodyWeightLbs
            settings.isMale = s.isMale
            settings.appearanceMode = s.appearanceMode
            settings.repCountingEnabled = s.repCountingEnabled
            settings.repSensitivity = s.repSensitivity
            settings.repTempo = s.repTempo
            settings.fiveThreeOneEnabled = s.fiveThreeOneEnabled
            context.insert(settings)
            settingsRestored = true
        }

        return RestoreResult(
            cycles: backup.cycles.count,
            workouts: backup.workouts.count,
            exercises: backup.exercises.count,
            templates: backup.templates.count,
            settingsRestored: settingsRestored
        )
    }
}
