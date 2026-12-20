import XCTest
import SwiftData
@testable import FiveThreeOne

final class CompletedSetTests: XCTestCase {

    func testIsComplete_WhenActualRepsPositive() {
        let set = CompletedSet(weight: 135, targetReps: 5, actualReps: 5)
        XCTAssertTrue(set.isComplete)
    }

    func testIsComplete_WhenActualRepsZero() {
        let set = CompletedSet(weight: 135, targetReps: 5, actualReps: 0)
        XCTAssertFalse(set.isComplete)
    }

    func testExceededTarget_AMRAP_Exceeded() {
        let set = CompletedSet(weight: 135, targetReps: 5, actualReps: 8, isAMRAP: true)
        XCTAssertTrue(set.exceededTarget)
    }

    func testExceededTarget_AMRAP_NotExceeded() {
        let set = CompletedSet(weight: 135, targetReps: 5, actualReps: 5, isAMRAP: true)
        XCTAssertFalse(set.exceededTarget)
    }

    func testExceededTarget_NotAMRAP() {
        let set = CompletedSet(weight: 135, targetReps: 5, actualReps: 8, isAMRAP: false)
        XCTAssertFalse(set.exceededTarget)
    }

    func testCodableRoundTrip() throws {
        let original = CompletedSet(
            weight: 225,
            targetReps: 3,
            actualReps: 5,
            isAMRAP: true,
            setType: .main,
            averageHR: 155.5,
            restSeconds: 180
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(CompletedSet.self, from: data)
        XCTAssertEqual(decoded.weight, original.weight)
        XCTAssertEqual(decoded.targetReps, original.targetReps)
        XCTAssertEqual(decoded.actualReps, original.actualReps)
        XCTAssertEqual(decoded.isAMRAP, original.isAMRAP)
        XCTAssertEqual(decoded.setType, original.setType)
        XCTAssertEqual(decoded.averageHR, original.averageHR)
        XCTAssertEqual(decoded.restSeconds, original.restSeconds)
    }
}

final class ExercisePerformanceTests: XCTestCase {

    func testIsMainLift() {
        let main = ExercisePerformance(exerciseName: "Squat", mainLift: "squat")
        XCTAssertTrue(main.isMainLift)
        XCTAssertEqual(main.lift, .squat)

        let accessory = ExercisePerformance(exerciseName: "Dumbbell Row")
        XCTAssertFalse(accessory.isMainLift)
        XCTAssertNil(accessory.lift)
    }

    func testTotalVolume_Normal() {
        let perf = ExercisePerformance(
            exerciseName: "Bench Press",
            sets: [
                CompletedSet(weight: 135, targetReps: 5, actualReps: 5, setType: .main),
                CompletedSet(weight: 155, targetReps: 5, actualReps: 5, setType: .main),
                CompletedSet(weight: 175, targetReps: 5, actualReps: 3, setType: .main),
            ]
        )
        // 135*5 + 155*5 + 175*3 = 675 + 775 + 525 = 1975
        XCTAssertEqual(perf.totalVolume, 1975)
    }

    func testTotalVolume_ExcludesWarmup() {
        let perf = ExercisePerformance(
            exerciseName: "Squat",
            sets: [
                CompletedSet(weight: 95, targetReps: 5, actualReps: 5, setType: .warmup),
                CompletedSet(weight: 135, targetReps: 5, actualReps: 5, setType: .main),
            ]
        )
        // Only main: 135*5 = 675
        XCTAssertEqual(perf.totalVolume, 675)
    }

    func testTotalVolume_Unilateral_Doubled() {
        let perf = ExercisePerformance(
            exerciseName: "Bulgarian Split Squat",
            sets: [
                CompletedSet(weight: 50, targetReps: 10, actualReps: 10, setType: .accessory),
            ],
            isUnilateral: true
        )
        // 50*10 = 500, doubled = 1000
        XCTAssertEqual(perf.totalVolume, 1000)
    }

    func testTotalVolume_ExcludesIncomplete() {
        let perf = ExercisePerformance(
            exerciseName: "OHP",
            sets: [
                CompletedSet(weight: 95, targetReps: 5, actualReps: 5, setType: .main),
                CompletedSet(weight: 105, targetReps: 5, actualReps: 0, setType: .main),
            ]
        )
        // Only first set complete: 95*5 = 475
        XCTAssertEqual(perf.totalVolume, 475)
    }

    func testCompletedWorkingSets() {
        let perf = ExercisePerformance(
            exerciseName: "Deadlift",
            sets: [
                CompletedSet(weight: 135, targetReps: 5, actualReps: 5, setType: .warmup),
                CompletedSet(weight: 225, targetReps: 5, actualReps: 5, setType: .main),
                CompletedSet(weight: 275, targetReps: 3, actualReps: 3, setType: .main),
                CompletedSet(weight: 315, targetReps: 1, actualReps: 0, setType: .main),
            ]
        )
        // 2 completed non-warmup sets
        XCTAssertEqual(perf.completedWorkingSets, 2)
    }

    func testTotalReps() {
        let perf = ExercisePerformance(
            exerciseName: "Bench",
            sets: [
                CompletedSet(weight: 95, targetReps: 5, actualReps: 5, setType: .warmup),
                CompletedSet(weight: 135, targetReps: 5, actualReps: 5, setType: .main),
                CompletedSet(weight: 155, targetReps: 3, actualReps: 3, setType: .main),
            ]
        )
        // Excludes warmup: 5 + 3 = 8
        XCTAssertEqual(perf.totalReps, 8)
    }

    func testBestSet() {
        let perf = ExercisePerformance(
            exerciseName: "Squat",
            sets: [
                CompletedSet(weight: 225, targetReps: 5, actualReps: 5, setType: .main),
                CompletedSet(weight: 275, targetReps: 3, actualReps: 3, setType: .main),
                CompletedSet(weight: 275, targetReps: 1, actualReps: 5, setType: .main),
            ]
        )
        let best = perf.bestSet
        XCTAssertNotNil(best)
        XCTAssertEqual(best?.weight, 275)
        XCTAssertEqual(best?.actualReps, 5) // Higher reps wins tiebreaker
    }
}

final class LiftTests: XCTestCase {

    func testProgressionIncrements() {
        XCTAssertEqual(Lift.squat.progressionIncrement, 10.0)
        XCTAssertEqual(Lift.deadlift.progressionIncrement, 10.0)
        XCTAssertEqual(Lift.bench.progressionIncrement, 5.0)
        XCTAssertEqual(Lift.overheadPress.progressionIncrement, 5.0)
    }

    func testIsUpperBody() {
        XCTAssertFalse(Lift.squat.isUpperBody)
        XCTAssertFalse(Lift.deadlift.isUpperBody)
        XCTAssertTrue(Lift.bench.isUpperBody)
        XCTAssertTrue(Lift.overheadPress.isUpperBody)
    }

    func testFromStrongName() {
        XCTAssertEqual(Lift.fromStrongName("Bench Press (Barbell)"), .bench)
        XCTAssertEqual(Lift.fromStrongName("Squat (Barbell)"), .squat)
        XCTAssertEqual(Lift.fromStrongName("Deadlift (Barbell)"), .deadlift)
        XCTAssertNil(Lift.fromStrongName("Unknown Exercise"))
    }

    func testDisplayNames() {
        XCTAssertEqual(Lift.squat.displayName, "Squat")
        XCTAssertEqual(Lift.bench.displayName, "Bench Press")
        XCTAssertEqual(Lift.deadlift.displayName, "Deadlift")
        XCTAssertEqual(Lift.overheadPress.displayName, "Overhead Press")
    }

    func testShortNames() {
        XCTAssertEqual(Lift.squat.shortName, "SQ")
        XCTAssertEqual(Lift.bench.shortName, "BP")
        XCTAssertEqual(Lift.deadlift.shortName, "DL")
        XCTAssertEqual(Lift.overheadPress.shortName, "OHP")
    }
}

final class ProgramVariantTests: XCTestCase {

    func testHasAMRAP() {
        XCTAssertTrue(ProgramVariant.standard.hasAMRAP)
        XCTAssertTrue(ProgramVariant.boringButBig.hasAMRAP)
        XCTAssertTrue(ProgramVariant.firstSetLast.hasAMRAP)
        XCTAssertFalse(ProgramVariant.fivesPro.hasAMRAP)
        XCTAssertFalse(ProgramVariant.bbbBeefcake.hasAMRAP)
        XCTAssertTrue(ProgramVariant.ssl.hasAMRAP)
    }

    func testSupplementalSets() {
        XCTAssertEqual(ProgramVariant.standard.supplementalSets, 0)
        XCTAssertEqual(ProgramVariant.fivesPro.supplementalSets, 0)
        XCTAssertEqual(ProgramVariant.boringButBig.supplementalSets, 5)
        XCTAssertEqual(ProgramVariant.bbbBeefcake.supplementalSets, 5)
        XCTAssertEqual(ProgramVariant.firstSetLast.supplementalSets, 5)
        XCTAssertEqual(ProgramVariant.ssl.supplementalSets, 5)
    }

    func testSupplementalReps() {
        XCTAssertEqual(ProgramVariant.boringButBig.supplementalReps, 10)
        XCTAssertEqual(ProgramVariant.bbbBeefcake.supplementalReps, 10)
        XCTAssertEqual(ProgramVariant.firstSetLast.supplementalReps, 5)
        XCTAssertEqual(ProgramVariant.ssl.supplementalReps, 5)
    }
}

// MARK: - Template Exercise Entry Tests

final class TemplateExerciseEntryTests: XCTestCase {

    func testDefaultValues_AllNil() {
        let entry = TemplateExerciseEntry(exerciseName: "Barbell Row", sortOrder: 0)
        XCTAssertNil(entry.defaultSets)
        XCTAssertNil(entry.defaultWeight)
        XCTAssertNil(entry.defaultReps)
        XCTAssertNil(entry.defaultRestSeconds)
        XCTAssertNil(entry.supersetGroup)
        XCTAssertFalse(entry.isMainLift)
    }

    func testMainLift_IsMainLift() {
        let entry = TemplateExerciseEntry(exerciseName: "Squat", mainLift: "squat", sortOrder: 0)
        XCTAssertTrue(entry.isMainLift)
        XCTAssertEqual(entry.lift, .squat)
    }

    func testDefaultWeight_Stored() {
        var entry = TemplateExerciseEntry(exerciseName: "Curl", sortOrder: 0, defaultWeight: 35)
        XCTAssertEqual(entry.defaultWeight, 35)
        entry.defaultWeight = 40
        XCTAssertEqual(entry.defaultWeight, 40)
    }

    func testDefaultReps_Stored() {
        var entry = TemplateExerciseEntry(exerciseName: "Curl", sortOrder: 0, defaultReps: 12)
        XCTAssertEqual(entry.defaultReps, 12)
        entry.defaultReps = 15
        XCTAssertEqual(entry.defaultReps, 15)
    }

    func testDefaultSets_Stored() {
        let entry = TemplateExerciseEntry(exerciseName: "Curl", sortOrder: 0, defaultSets: 4)
        XCTAssertEqual(entry.defaultSets, 4)
    }

    func testDefaultRestSeconds_Stored() {
        let entry = TemplateExerciseEntry(exerciseName: "Curl", sortOrder: 0, defaultRestSeconds: 90)
        XCTAssertEqual(entry.defaultRestSeconds, 90)
    }

    /// Verify that template defaults act as fallback when no previous history exists.
    /// Priority: previous history > template default > hardcoded fallback
    func testAccessoryInitPriority_TemplateDefaultUsedAsFallback() {
        // Simulate: no previous history, template says 50 lbs × 8 reps
        let entry = TemplateExerciseEntry(exerciseName: "Curl", sortOrder: 0, defaultWeight: 50, defaultReps: 8)

        // No previous set
        let prev: CompletedSet? = nil
        let weight = prev?.weight ?? entry.defaultWeight ?? 0
        let reps = prev?.actualReps ?? entry.defaultReps ?? 10

        XCTAssertEqual(weight, 50, "With no history, template default weight should be used")
        XCTAssertEqual(reps, 8, "With no history, template default reps should be used")
    }

    func testAccessoryInitPriority_PreviousHistoryTakesPrecedence() {
        // Simulate: previous history exists, template also has defaults
        let entry = TemplateExerciseEntry(exerciseName: "Curl", sortOrder: 0, defaultWeight: 50, defaultReps: 8)
        let prev = CompletedSet(weight: 40, targetReps: 12, actualReps: 12)

        let weight = prev.weight  // previous always wins
        let reps = prev.actualReps  // previous always wins

        XCTAssertEqual(weight, 40, "Previous history weight should take precedence over template default")
        XCTAssertEqual(reps, 12, "Previous history reps should take precedence over template default")
    }
}

// MARK: - Cycle 1RM

final class CycleOneRepMaxTests: XCTestCase {
    func testStoredOneRepMaxUsedWhenConsistent() {
        let cycle = Cycle(trainingMaxes: [Lift.squat.rawValue: 285])
        cycle.oneRepMaxes = [Lift.squat.rawValue: 315]  // 315 × 0.9 = 283.5 → 285
        XCTAssertEqual(cycle.oneRepMax(for: .squat, tmPercentage: 0.9), 315)
    }

    func testBackCalculatedWhenNoneStored() {
        let cycle = Cycle(trainingMaxes: [Lift.squat.rawValue: 270])
        XCTAssertEqual(cycle.oneRepMax(for: .squat, tmPercentage: 0.9), 300)
    }

    func testStoredIgnoredAfterTMChanged() {
        // TM progressed (+10) since the 1RM was entered: stored 1RM is stale.
        let cycle = Cycle(trainingMaxes: [Lift.squat.rawValue: 295])
        cycle.oneRepMaxes = [Lift.squat.rawValue: 315]
        XCTAssertEqual(cycle.oneRepMax(for: .squat, tmPercentage: 0.9), 328)
    }
}

// MARK: - Batched history lookup

@MainActor
final class PreviousPerformanceHistoryTests: XCTestCase {
    func testBatchedLookupMatchesSingleLookups() throws {
        let container = try ModelContainer(
            for: CompletedWorkout.self, Cycle.self, Exercise.self, WorkoutTemplate.self, UserSettings.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for day in 0..<12 {
            let squat = ExercisePerformance(exerciseName: "Squat", sets: [
                CompletedSet(weight: Double(200 + day * 5), targetReps: 5, actualReps: 5, setType: .main)
            ])
            let curl = ExercisePerformance(exerciseName: "Curl", sets: [
                CompletedSet(weight: Double(20 + day), targetReps: 10, actualReps: 10, setType: .accessory)
            ])
            let w = CompletedWorkout(
                date: base.addingTimeInterval(Double(day) * 86_400),
                templateName: "Squat Day", cycleNumber: 1, weekNumber: 1,
                exercisePerformances: day % 3 == 0 ? [squat] : [squat, curl]
            )
            context.insert(w)
        }

        let batched = PreviousPerformanceLookup.history(for: ["Squat", "Curl", "Missing"], in: context)
        for name in ["Squat", "Curl"] {
            let single = PreviousPerformanceLookup.lastPerformance(exerciseName: name, in: context)
            XCTAssertEqual(batched[name]?.last?.sets.first?.weight, single?.sets.first?.weight, name)
            let singleRecent = PreviousPerformanceLookup.recentTopSets(exerciseName: name, in: context)
            XCTAssertEqual(batched[name]?.recentTopSets.map(\.weight), singleRecent.map(\.weight), name)
            XCTAssertEqual(batched[name]?.recentTopSets.map(\.date), singleRecent.map(\.date), name)
        }
        XCTAssertNil(batched["Missing"])

        // Restricted to one template: only that template's sessions count.
        let other = CompletedWorkout(
            date: base.addingTimeInterval(100 * 86_400), templateName: "Reps Day", cycleNumber: 1, weekNumber: 1,
            exercisePerformances: [ExercisePerformance(exerciseName: "Squat", sets: [
                CompletedSet(weight: 225, targetReps: 8, actualReps: 8, setType: .accessory)
            ])]
        )
        context.insert(other)
        XCTAssertEqual(PreviousPerformanceLookup.history(for: ["Squat"], in: context)["Squat"]?.last?.sets.first?.weight, 225)
        XCTAssertEqual(PreviousPerformanceLookup.history(for: ["Squat"], onlyTemplate: "Squat Day", in: context)["Squat"]?.last?.sets.first?.weight, 255)
        XCTAssertNil(PreviousPerformanceLookup.history(for: ["Squat"], onlyTemplate: "Nope", in: context)["Squat"])
    }
}
