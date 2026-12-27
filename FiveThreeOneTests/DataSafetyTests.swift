import XCTest
import SwiftData
@testable import FiveThreeOne

@MainActor
final class DataSafetyTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: CompletedWorkout.self, Cycle.self, Exercise.self, WorkoutTemplate.self, UserSettings.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return ModelContext(container)
    }

    private let header = "Date,Workout Name,Duration,Exercise Name,Set Order,Weight,Reps,Distance,Seconds,Notes,Workout Notes,RPE"

    // MARK: Strong import

    func testWrongFileDeletesNothing() throws {
        let context = try makeContext()
        context.insert(CompletedWorkout(templateName: "Old import", cycleNumber: 0, weekNumber: 0, exercisePerformances: []))
        try context.save()

        let result = StrongImporter.importCSV("this is not a csv\nat all", context: context)

        XCTAssertEqual(result.workoutsImported, 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CompletedWorkout>()), 1)
    }

    func testReimportReplacesOnlySessionsInTheFile() throws {
        let context = try makeContext()
        let csv = header + "\n2024-01-05 10:00:00,Day,1h,Squat (Barbell),1,225,5,,,,,"
        _ = StrongImporter.importCSV(csv, context: context)
        // A workout recorded in the app with no cycle (same cycle/week markers as imports).
        context.insert(CompletedWorkout(date: Date(timeIntervalSince1970: 1_000), templateName: "Mine", cycleNumber: 0, weekNumber: 0, exercisePerformances: []))
        try context.save()

        _ = StrongImporter.importCSV(csv, context: context)
        try context.save()

        let names = try context.fetch(FetchDescriptor<CompletedWorkout>()).map(\.templateName).sorted()
        XCTAssertEqual(names, ["Mine", "Squat"])
    }

    func testNonFiniteAndHugeNumbersDontTrap() {
        let csv = header + "\n2024-01-05 10:00:00,Day,999999999999999999h,Curl,inf,nan,1e300,,1e30,,,nan"
        let (rows, _) = StrongImporter.parseCSV(csv)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].weight, 0)
        XCTAssertEqual(rows[0].reps, 0)
        XCTAssertEqual(rows[0].setOrder, 1)
        XCTAssertNil(rows[0].rpe)
        XCTAssertEqual(StrongImporter.parseDuration(rows[0].duration), 48 * 3600)
    }

    func testQuotedNotesWithLineBreaksStayInOneRow() {
        let csv = header + "\n2024-01-05 10:00:00,Day,1h,Curl,1,30,10,,,\"felt good\nlast set \"\"easy\"\"\",,"
        let (rows, errors) = StrongImporter.parseCSV(csv)
        XCTAssertEqual(errors, [])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].notes, "felt good\nlast set \"easy\"")
    }

    // MARK: Backup restore

    private func backup(version: Int = 1, roundTo: Double = 5, plates: [Double] = [45, 25],
                        setWeight: Double = 100) -> BackupManager.BackupData {
        let set = CompletedSet(weight: setWeight, targetReps: 5, actualReps: 5, isAMRAP: false, setType: .main)
        let perf = ExercisePerformance(exerciseName: "Squat", mainLift: "squat", sets: [set], sortOrder: 0)
        let workout = BackupManager.WorkoutBackup(
            date: .now, lift: "squat", cycleNumber: 1, weekNumber: 1, notes: "", durationSeconds: 60,
            variant: "standard", templateName: "T", exercisePerformances: [perf],
            averageHeartRate: .nan, estimatedCalories: nil)
        let settings = BackupManager.SettingsBackup(
            barWeight: 45, trainingMaxPercentages: ["squat": 0.9], availablePlates: plates, roundTo: roundTo,
            defaultRestSeconds: 180, supplementalRestSeconds: 90, accessoryRestSeconds: 60,
            warmupPercentages: nil, warmupReps: nil, recoveryHR: nil, userAge: nil, bodyWeightLbs: nil,
            isMale: nil, appearanceMode: nil, repCountingEnabled: nil, repSensitivity: nil, repTempo: nil)
        return BackupManager.BackupData(version: version, exportDate: .now, cycles: [], workouts: [workout],
                                        exercises: [], templates: [], settings: settings)
    }

    func testNewerBackupIsRejected() {
        XCTAssertThrowsError(try BackupManager.sanitized(backup(version: BackupManager.BackupData.currentVersion + 1)))
    }

    func testBadValuesAreRepaired() throws {
        let clean = try BackupManager.sanitized(backup(roundTo: 0, plates: [0, -5, .nan, 45], setWeight: .infinity))
        XCTAssertEqual(clean.settings?.roundTo, 5)
        XCTAssertEqual(clean.settings?.availablePlates, [45])
        XCTAssertEqual(clean.workouts[0].exercisePerformances[0].sets[0].weight, 0)
        XCTAssertNil(clean.workouts[0].averageHeartRate)
    }

    func testFailedRestoreLeavesDataUntouched() throws {
        let context = try makeContext()
        context.insert(CompletedWorkout(templateName: "Keep me", cycleNumber: 1, weekNumber: 1, exercisePerformances: []))
        try context.save()

        XCTAssertThrowsError(try BackupManager.restoreData(from: Data("{}".utf8), context: context))
        context.rollback()
        XCTAssertEqual(try context.fetch(FetchDescriptor<CompletedWorkout>()).map(\.templateName), ["Keep me"])
    }

    // MARK: Math guards

    func testZeroPlateDoesNotHang() {
        let result = PlateCalculator.calculate(totalWeight: 135, barWeight: 45, availablePlates: [0, 45])
        XCTAssertEqual(result.plates, [45])
    }

    func testZeroRoundingStepGivesFiniteWeight() {
        let settings = UserSettings()
        settings.roundTo = 0
        XCTAssertTrue(settings.roundWeight(137.4).isFinite)
    }
}

@MainActor
final class WorkoutDetailLabelTests: XCTestCase {
    private func set(_ type: SetType) -> CompletedSet {
        CompletedSet(weight: 100, targetReps: 5, actualReps: 5, isAMRAP: false, setType: type)
    }

    func testWarmupsShowWAndWorkingSetsCountFromOne() {
        let sets = [set(.warmup), set(.warmup), set(.warmup), set(.accessory), set(.accessory), set(.accessory)]
        XCTAssertEqual(sets.indices.map { WorkoutDetailView.setLabel(index: $0, in: sets) },
                       ["W", "W", "W", "Set 1", "Set 2", "Set 3"])
    }

    func testCycleWeekOnlyFor531Work() {
        let repDay = CompletedWorkout(templateName: "Deadlift + Bench (Reps)", cycleNumber: 14, weekNumber: 4,
            exercisePerformances: [ExercisePerformance(exerciseName: "Deadlift", sets: [set(.warmup), set(.accessory)], sortOrder: 0)])
        let fiveThreeOne = CompletedWorkout(templateName: "Deadlift + Bench", cycleNumber: 14, weekNumber: 1,
            exercisePerformances: [ExercisePerformance(exerciseName: "Deadlift", mainLift: "deadlift", sets: [set(.main)], sortOrder: 0)])
        XCTAssertFalse(WorkoutDetailView.hasFiveThreeOneWork(repDay))
        XCTAssertTrue(WorkoutDetailView.hasFiveThreeOneWork(fiveThreeOne))
    }
}
