import XCTest
import SwiftData
@testable import FiveThreeOne

final class DoubleProgressionTests: XCTestCase {

    private func done(_ weight: Double, _ reps: Int, _ type: SetType = .accessory) -> CompletedSet {
        CompletedSet(weight: weight, targetReps: reps, actualReps: reps, setType: type)
    }

    private func plan(_ previous: [CompletedSet], sets: Int = 3, range: ClosedRange<Int> = 8...12,
                      increment: Double = 5, defaultWeight: Double? = 100) -> DoubleProgression.Plan {
        DoubleProgression.plan(previous: previous, setCount: sets, repRange: range,
                               increment: increment, defaultWeight: defaultWeight)
    }

    func testNoHistoryStartsAtDefaultWeightBottomOfRange() {
        let p = plan([])
        XCTAssertEqual(p.sets.map(\.weight), [100, 100, 100])
        XCTAssertEqual(p.sets.map(\.reps), [8, 8, 8])
        XCTAssertNil(p.weightIncrease)
    }

    func testNoHistoryNoDefaultWeight() {
        let p = plan([], defaultWeight: nil)
        XCTAssertEqual(p.sets.map(\.weight), [0, 0, 0])
    }

    func testMainLiftHistoryIgnored() {
        // Last time this exercise was a 5/3/1 main lift: those weights don't apply.
        let p = plan([done(185, 5, .warmup), done(315, 3, .main), done(345, 1, .main)], defaultWeight: 225)
        XCTAssertEqual(p.sets.map(\.weight), [225, 225, 225])
        XCTAssertEqual(p.sets.map(\.reps), [8, 8, 8])
    }

    func testBelowTopOfRangeAddsARepSameWeight() {
        let p = plan([done(100, 10), done(100, 9), done(100, 8)])
        XCTAssertEqual(p.sets.map(\.weight), [100, 100, 100])
        XCTAssertEqual(p.sets.map(\.reps), [11, 10, 9])
        XCTAssertNil(p.weightIncrease)
    }

    func testRepTargetsStayInsideRange() {
        let p = plan([done(100, 12), done(100, 6), done(100, 11)])
        XCTAssertEqual(p.sets.map(\.reps), [12, 8, 12])
    }

    func testAllSetsAtTopOfRangeAddsWeightAndResetsReps() {
        let p = plan([done(100, 12), done(100, 12), done(100, 13)])
        XCTAssertEqual(p.sets.map(\.weight), [105, 105, 105])
        XCTAssertEqual(p.sets.map(\.reps), [8, 8, 8])
        XCTAssertEqual(p.weightIncrease, 5)
    }

    func testFewerSetsThanPlannedIsNotReady() {
        let p = plan([done(100, 12), done(100, 12)])
        XCTAssertEqual(p.sets.map(\.weight), [100, 100, 100])
        XCTAssertNil(p.weightIncrease)
        // The extra set copies the last one done.
        XCTAssertEqual(p.sets.map(\.reps), [12, 12, 12])
    }

    func testIncompleteSetsIgnored() {
        var skipped = done(100, 0)
        skipped.actualReps = 0
        let p = plan([done(100, 12), done(100, 12), done(100, 12), skipped])
        XCTAssertEqual(p.weightIncrease, 5)
    }

    func testBodyweightNeverAddsWeight() {
        let p = plan([done(0, 10), done(0, 10), done(0, 10)], range: 5...10, increment: 0, defaultWeight: nil)
        XCTAssertEqual(p.sets.map(\.weight), [0, 0, 0])
        XCTAssertEqual(p.sets.map(\.reps), [10, 10, 10])
        XCTAssertNil(p.weightIncrease)
    }

    func testMoreSetsPlannedUsesLastPreviousSet() {
        let p = plan([done(100, 9)], sets: 3)
        XCTAssertEqual(p.sets.map(\.weight), [100, 100, 100])
        // Set 1 adds a rep; the new sets repeat what the last set achieved.
        XCTAssertEqual(p.sets.map(\.reps), [10, 9, 9])
    }

    func testUsesEachSetsOwnWeight() {
        // Ramped sets keep their own weights.
        let p = plan([done(90, 10), done(100, 9), done(110, 8)])
        XCTAssertEqual(p.sets.map(\.weight), [90, 100, 110])
    }
}

final class RepRangeWarmupTests: XCTestCase {
    private func warmups(_ working: Double, bar: Double = 45) -> [DoubleProgression.PlannedSet] {
        DoubleProgression.warmupSets(workingWeight: working, minimumWeight: bar, roundTo: 5)
    }

    func testRampsUpBelowWorkingWeight() {
        let w = warmups(225)
        XCTAssertEqual(w.map(\.weight), [90, 135, 180])
        XCTAssertEqual(w.map(\.reps), [8, 5, 3])
    }

    func testLightLiftStartsAtBarAndSkipsDuplicates() {
        // OHP 85: 34 → bar, 51 → 50, 68 → 70
        XCTAssertEqual(warmups(85).map(\.weight), [45, 50, 70])
        // 60 lbs: bar, then 35/50 → bar (dup), 50 — all below 60
        XCTAssertEqual(warmups(60).map(\.weight), [45, 50])
    }

    func testNoWarmupsForBodyweightOrBarOnly() {
        XCTAssertTrue(warmups(0).isEmpty)
        XCTAssertTrue(warmups(45).isEmpty)
    }
}

@MainActor
final class RepRangeTemplateTests: XCTestCase {
    func testTemplatesAreWellFormed() {
        let templates = WorkoutTemplate.repRangeTemplates()
        XCTAssertEqual(templates.count, 4)
        for t in templates {
            for entry in t.entries {
                XCTAssertFalse(entry.isMainLift, "\(t.name): \(entry.exerciseName) must not be a 5/3/1 main lift")
                if let range = entry.repRange {
                    XCTAssertLessThan(range.lowerBound, range.upperBound, "\(t.name): \(entry.exerciseName)")
                }
            }
            let groups = Dictionary(grouping: t.entries.compactMap(\.supersetGroup), by: { $0 })
            for (group, members) in groups {
                XCTAssertGreaterThanOrEqual(members.count, 2, "\(t.name): superset \(group) needs 2+ exercises")
            }
            XCTAssertEqual(t.entries.map(\.sortOrder), Array(0..<t.entries.count), t.name)
        }
    }

    func testAddingTemplatesIsIdempotent() throws {
        let container = try ModelContainer(
            for: WorkoutTemplate.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        context.insert(WorkoutTemplate(name: "Friday Funday", sortOrder: 0))
        XCTAssertEqual(WorkoutTemplate.addRepRangeTemplates(in: context), 4)
        XCTAssertEqual(WorkoutTemplate.addRepRangeTemplates(in: context), 0)
        let all = try context.fetch(FetchDescriptor<WorkoutTemplate>())
        XCTAssertEqual(all.count, 5)
        XCTAssertEqual(Set(all.map(\.sortOrder)).count, 5, "new templates go after existing ones")
    }

    func testBigLiftsGetWarmupsAndSupersetsDont() {
        for t in WorkoutTemplate.repRangeTemplates() {
            for entry in t.entries where entry.warmupSets == true {
                XCTAssertNil(entry.supersetGroup, "\(t.name): \(entry.exerciseName) warm-ups in a superset")
            }
        }
        let squat = WorkoutTemplate.repRangeTemplates().flatMap(\.entries).first { $0.exerciseName == "Squat" }
        XCTAssertEqual(squat?.warmupSets, true)
    }

    func testReAddingEnablesWarmupsOnOlderCopiesOnly() throws {
        let container = try ModelContainer(
            for: WorkoutTemplate.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        // A copy added before warm-ups existed, plus one where the user turned them off.
        let t = WorkoutTemplate.repRangeTemplates()
        var old = t[2].entries
        for i in old.indices { old[i].warmupSets = nil }
        var declined = t[0].entries
        for i in declined.indices where declined[i].warmupSets == true { declined[i].warmupSets = false }
        context.insert(WorkoutTemplate(name: t[2].name, sortOrder: 0, exerciseEntries: old))
        context.insert(WorkoutTemplate(name: t[0].name, sortOrder: 1, exerciseEntries: declined))

        XCTAssertEqual(WorkoutTemplate.addRepRangeTemplates(in: context), 2)

        let all = try context.fetch(FetchDescriptor<WorkoutTemplate>())
        let squatDay = all.first { $0.name == t[2].name }!
        XCTAssertEqual(squatDay.exerciseEntries.first { $0.exerciseName == "Squat" }?.warmupSets, true)
        XCTAssertNil(squatDay.exerciseEntries.first { $0.exerciseName == "Plank" }?.warmupSets)
        let deadliftDay = all.first { $0.name == t[0].name }!
        XCTAssertEqual(deadliftDay.exerciseEntries.first { $0.exerciseName == "Deadlift" }?.warmupSets, false)
    }

    func testTemplateKind() {
        let fiveThreeOne = WorkoutTemplate(name: "A", exerciseEntries: [
            TemplateExerciseEntry(exerciseName: "Squat", mainLift: "squat"),
            TemplateExerciseEntry(exerciseName: "Curl", defaultReps: 8, repRangeMax: 12),
        ])
        let reps = WorkoutTemplate(name: "B", exerciseEntries: [
            TemplateExerciseEntry(exerciseName: "Squat", defaultReps: 6, repRangeMax: 8),
        ])
        let other = WorkoutTemplate(name: "C", exerciseEntries: [
            TemplateExerciseEntry(exerciseName: "Curl", defaultReps: 10),
        ])
        XCTAssertEqual(fiveThreeOne.kind, .fiveThreeOne)
        XCTAssertEqual(reps.kind, .repRange)
        XCTAssertEqual(other.kind, .other)
        XCTAssertTrue(WorkoutTemplate.repRangeTemplates().allSatisfy {
            WorkoutTemplate(name: $0.name, exerciseEntries: $0.entries).kind == .repRange
        })
    }

    func testEntryWithoutMaxHasNoRange() {
        XCTAssertNil(TemplateExerciseEntry(exerciseName: "Curl", defaultReps: 10).repRange)
        XCTAssertNil(TemplateExerciseEntry(exerciseName: "Squat", mainLift: "squat", defaultReps: 8, repRangeMax: 12).repRange)
        XCTAssertEqual(TemplateExerciseEntry(exerciseName: "Curl", repRangeMax: 12).repRange, 12...12)
    }
}

@MainActor
final class WarmupSetCountRepairTests: XCTestCase {
    func testInflatedCountsResetButUserChoicesKept() throws {
        UserDefaults.standard.removeObject(forKey: "repair.warmupInflatedSetCounts.v1")
        let container = try ModelContainer(
            for: WorkoutTemplate.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        WorkoutTemplate.addRepRangeTemplates(in: context)
        let template = try XCTUnwrap(context.fetch(FetchDescriptor<WorkoutTemplate>())
            .first { $0.name == "Deadlift + Bench (Reps)" })
        var entries = template.exerciseEntries
        entries[0].defaultSets = 6   // Deadlift: 3 working + 3 warm-ups saved by the old bug
        entries[1].defaultSets = 4   // Bench: +1, also inflated by one warm-up
        entries[2].defaultSets = 5   // Row: no warm-ups, so 5 is a real choice
        template.exerciseEntries = entries

        WorkoutTemplate.repairWarmupInflatedSetCounts(in: context)

        XCTAssertEqual(template.exerciseEntries.map(\.defaultSets).prefix(3), [3, 3, 5])
        UserDefaults.standard.removeObject(forKey: "repair.warmupInflatedSetCounts.v1")
    }
}
