import XCTest
@testable import FiveThreeOne

final class MirrorMessageTests: XCTestCase {

    func testStateSnapshotRoundTrips() throws {
        var state = WatchSyncState(workoutID: "W1", isActive: true)
        state.sequence = 7
        state.exerciseName = "Squat"
        state.restEndsAt = Date(timeIntervalSince1970: 2_000)
        let data = try XCTUnwrap(MirrorMessage.encode(state.toDictionary()))
        let decoded = try XCTUnwrap(MirrorMessage.decode(data).flatMap(WatchSyncState.init(dictionary:)))
        XCTAssertEqual(decoded.workoutID, "W1")
        XCTAssertEqual(decoded.sequence, 7)
        XCTAssertEqual(decoded.exerciseName, "Squat")
        XCTAssertEqual(decoded.restEndsAt, state.restEndsAt)
    }

    func testNestedDictionariesRoundTrip() throws {
        let message: [String: Any] = ["type": "repTuning", "sensitivity": ["Squat": 1.2], "tempo": ["Squat": 0.8]]
        let decoded = try XCTUnwrap(MirrorMessage.encode(message).flatMap(MirrorMessage.decode))
        XCTAssertEqual(decoded["type"] as? String, "repTuning")
        XCTAssertEqual(decoded["sensitivity"] as? [String: Double], ["Squat": 1.2])
    }

    func testOversizedMessageIsLeftForWatchConnectivity() {
        let samples = Array(repeating: 0.123456789, count: 5_000)
        XCTAssertNil(MirrorMessage.encode(["type": "calibrationData", "magnitudes": samples]))
    }

    func testGarbageDataIsRejected() {
        XCTAssertNil(MirrorMessage.decode(Data("nope".utf8)))
    }

    @MainActor
    func testMessageReadingsIgnoredWhileMirrorIsDelivering() {
        let manager = PhoneConnectivityManager()
        manager.receiveHeartRate(120, viaMirror: true)
        manager.receiveHeartRate(95, viaMirror: false)
        XCTAssertEqual(manager.watchHeartRate, 120)
        XCTAssertEqual(manager.watchHeartRateUpdateCount, 1)
    }

    @MainActor
    func testMessageReadingsUsedWithoutMirror() {
        let manager = PhoneConnectivityManager()
        manager.receiveHeartRate(95, viaMirror: false)
        XCTAssertEqual(manager.watchHeartRate, 95)

        manager.receiveHeartRate(120, viaMirror: true)
        manager.setMirroring(false)
        manager.receiveHeartRate(101, viaMirror: false)
        XCTAssertEqual(manager.watchHeartRate, 101)
    }
}
