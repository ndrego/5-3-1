import XCTest
@testable import FiveThreeOne

final class WatchSyncStateTests: XCTestCase {

    private func state(_ id: String = "A", active: Bool = true, seq: Int, sentAt: Date = .now) -> WatchSyncState {
        var s = WatchSyncState(workoutID: id, isActive: active)
        s.sequence = seq
        s.sentAt = sentAt
        return s
    }

    func testDictionaryRoundTrip() {
        var s = state(seq: 7)
        s.exerciseName = "Squat"
        s.setID = UUID().uuidString
        s.setNumber = 4
        s.totalSets = 9
        s.setsCompleted = 3
        s.weight = 227.5
        s.targetReps = 5
        s.isAMRAP = true
        s.restEndsAt = Date(timeIntervalSince1970: 1_800_000_000)
        s.restTotalSeconds = 180
        s.recoveryHR = 110
        s.exerciseTimerEndsAt = Date(timeIntervalSince1970: 1_800_000_100)
        s.averageEffort = 7.5
        s.sentAt = Date(timeIntervalSince1970: 1_799_999_999)

        XCTAssertEqual(WatchSyncState(dictionary: s.toDictionary()), s)
    }

    func testOptionalFieldsAbsentRoundTrip() {
        let s = state(active: false, seq: 1, sentAt: Date(timeIntervalSince1970: 1_000))
        let decoded = WatchSyncState(dictionary: s.toDictionary())
        XCTAssertEqual(decoded, s)
        XCTAssertNil(decoded?.restEndsAt)
        XCTAssertNil(decoded?.recoveryHR)
    }

    func testRejectsOtherMessageTypes() {
        XCTAssertNil(WatchSyncState(dictionary: ["type": "repTuning"]))
        XCTAssertNil(WatchSyncState(dictionary: [:]))
    }

    func testOlderOrDuplicateSequenceIgnored() {
        let current = state(seq: 5)
        XCTAssertFalse(WatchSyncState.shouldApply(state(seq: 4), over: current))
        XCTAssertFalse(WatchSyncState.shouldApply(state(seq: 5), over: current))
        XCTAssertTrue(WatchSyncState.shouldApply(state(seq: 6), over: current))
        XCTAssertTrue(WatchSyncState.shouldApply(state(seq: 1), over: nil))
    }

    func testNewWorkoutWinsUnlessOlder() {
        let now = Date.now
        let current = state("A", seq: 50, sentAt: now)
        XCTAssertTrue(WatchSyncState.shouldApply(state("B", seq: 1, sentAt: now.addingTimeInterval(1)), over: current))
        XCTAssertFalse(WatchSyncState.shouldApply(state("B", seq: 1, sentAt: now.addingTimeInterval(-60)), over: current))
    }

    func testStaleActiveWorkout() {
        let old = state(seq: 1, sentAt: Date.now.addingTimeInterval(-5 * 3600))
        XCTAssertTrue(old.isStale())
        XCTAssertFalse(state(seq: 1).isStale())
        XCTAssertFalse(state(active: false, seq: 1, sentAt: .distantPast).isStale())
    }
}
