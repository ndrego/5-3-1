import Foundation
import WatchConnectivity

/// "Done" tapped on the watch for the set it was showing.
struct WatchCompleteSetRequest: Equatable {
    let exerciseName: String
    let setID: UUID?
    /// Reps the user set with the Digital Crown; nil from older watch builds.
    var reps: Int? = nil
}

/// Phone-side WatchConnectivity manager. Owns the workout state shown on the
/// watch and pushes it as complete snapshots (see `WatchSyncState`).
@MainActor @Observable
final class PhoneConnectivityManager: NSObject {
    static let shared = PhoneConnectivityManager()

    var isWatchReachable = false

    /// Build of the watch app, as it last reported (see BuildInfo).
    var watchBuild: String? = UserDefaults.standard.string(forKey: PhoneConnectivityManager.watchBuildKey)
    private static let watchBuildKey = "watchSync.watchBuild"

    // Watch-initiated actions (observed by TemplateWorkoutView)
    var watchRequestedCompleteSet: WatchCompleteSetRequest? = nil
    var watchRequestedStopTimer = false
    var watchReportedRepCount: Int?
    var watchHeartRate: Double = 0
    var watchHeartRateUpdateCount: Int = 0
    /// True while the watch's workout is mirrored to this phone, so live sync
    /// goes over HealthKit's channel (see MirroredWorkoutReceiver).
    var isMirrored = false
    private var lastMirroredHeartRateAt: Date?
    /// Active energy (kcal) the watch's workout has measured so far — Apple's
    /// own estimate, the same number Fitness shows.
    private(set) var watchActiveEnergy: Double = 0

    /// The watch ran a HealthKit workout session for the current workout, so the
    /// watch saves it to Health and the phone must not save a second copy.
    var watchRecordedWorkout: Bool {
        guard let id = watchState?.workoutID else { return false }
        return UserDefaults.standard.string(forKey: Self.watchRecordedKey) == id
    }
    private static let watchRecordedKey = "watchSync.watchRecordedWorkoutID"

    private func markWatchRecording() {
        guard let id = watchState?.workoutID, watchState?.isActive == true else { return }
        UserDefaults.standard.set(id, forKey: Self.watchRecordedKey)
    }

    // Calibration data received from watch
    var calibrationProfileKey: String?
    var calibrationMagnitudes: [Double]?
    var calibrationTimestamps: [Double]?
    var calibrationDataReceivedCount: Int = 0

    private var session: WCSession?
    private var isActivated = false

    /// The full state the watch should be showing. Every `send…` method below
    /// edits this and pushes the whole snapshot (see `WatchSyncState`).
    private(set) var watchState: WatchSyncState?
    private var pushScheduled = false

    private static let workoutIDKey = "watchSync.workoutID"
    private static let sequenceKey = "watchSync.sequence"

    /// Heart rate from the watch, by either route. While mirroring is delivering
    /// readings, the WatchConnectivity copies are ignored so the two don't interleave.
    func receiveHeartRate(_ bpm: Double, viaMirror: Bool) {
        guard bpm > 0 else { return }
        markWatchRecording()
        if viaMirror {
            lastMirroredHeartRateAt = .now
        } else if let last = lastMirroredHeartRateAt, Date.now.timeIntervalSince(last) < 15 {
            return
        }
        watchHeartRate = bpm
        watchHeartRateUpdateCount += 1
    }

    func setMirroring(_ active: Bool) {
        isMirrored = active
        if active {
            markWatchRecording()
            // New channel: give the watch the full picture over it.
            pushNow()
        } else {
            lastMirroredHeartRateAt = nil
        }
    }

    func activate() {
        guard !isActivated, WCSession.isSupported() else { return }
        isActivated = true
        let session = WCSession.default
        session.delegate = self
        session.activate()
        self.session = session
    }

    // MARK: - Workout lifecycle

    /// Marks a workout as active on the watch. Idempotent: calling it again during
    /// the same workout keeps the same workout ID (persisted, so it survives the
    /// phone app being relaunched and the workout restored).
    func sendWorkoutStarted() {
        if watchState?.isActive == true { schedulePush(); return }
        let restored = UserDefaults.standard.string(forKey: Self.workoutIDKey)
        let id = restored ?? UUID().uuidString
        UserDefaults.standard.set(id, forKey: Self.workoutIDKey)
        watchState = WatchSyncState(workoutID: id, isActive: true)
        if restored == nil {
            // A new workout: open the watch app and start its session, even if
            // the app isn't running on the watch.
            watchActiveEnergy = 0
            MirroredWorkoutReceiver.shared.launchWatchApp()
        }
        schedulePush()
    }

    /// Called at app launch: if no workout is waiting to be restored, make sure
    /// the watch is not left showing a workout from a previous run of the app.
    func clearWorkoutState() {
        guard watchState?.isActive != true, !ActiveWorkoutStore.hasSavedWorkout else { return }
        endWorkout()
    }

    func sendWorkoutFinished(averageEffort: Double? = nil) {
        endWorkout(averageEffort: averageEffort)
    }

    private func endWorkout(averageEffort: Double? = nil) {
        let id = watchState?.workoutID
            ?? UserDefaults.standard.string(forKey: Self.workoutIDKey)
            ?? UUID().uuidString
        UserDefaults.standard.removeObject(forKey: Self.workoutIDKey)
        var state = WatchSyncState(workoutID: id, isActive: false)
        state.averageEffort = averageEffort
        watchState = state
        schedulePush()
    }

    // MARK: - Current set

    func sendCurrentExercise(name: String, setID: UUID? = nil, setNumber: Int, totalSets: Int, weight: Double, targetReps: Int, isAMRAP: Bool, setType: String, isTimed: Bool = false, repCountingEnabled: Bool = false) {
        update {
            $0.exerciseName = name
            $0.setID = setID?.uuidString ?? ""
            $0.setNumber = setNumber
            $0.totalSets = totalSets
            $0.weight = weight
            $0.targetReps = targetReps
            $0.isAMRAP = isAMRAP
            $0.setType = setType
            $0.isTimed = isTimed
            $0.repCountingEnabled = repCountingEnabled
        }
    }

    func sendNoCurrentSet() {
        update {
            $0.exerciseName = ""
            $0.setID = ""
            $0.setNumber = 0
            $0.totalSets = 0
            $0.setsCompleted = 0
            $0.weight = 0
            $0.targetReps = 0
        }
    }

    func sendSetCompleted(exerciseName: String, setNumber: Int, totalSets: Int, weight: Double, reps: Int, setType: String) {
        update {
            $0.setsCompleted = setNumber
            $0.totalSets = totalSets
        }
    }

    func sendRepCountingEnabled(_ enabled: Bool) {
        update { $0.repCountingEnabled = enabled }
    }

    // MARK: - Timers

    func sendTimerStarted(totalSeconds: Int, recoveryHR: Int?) {
        update {
            $0.restEndsAt = Date.now.addingTimeInterval(TimeInterval(totalSeconds))
            $0.restTotalSeconds = totalSeconds
            $0.recoveryHR = (recoveryHR ?? 0) > 0 ? recoveryHR : nil
        }
    }

    func sendTimerStopped() {
        update { $0.restEndsAt = nil }
    }

    func sendTimerCompleted() {
        update { $0.restEndsAt = nil }
    }

    func sendTimerAdjusted(remainingSeconds: Int, totalSeconds: Int) {
        update {
            $0.restEndsAt = Date.now.addingTimeInterval(TimeInterval(remainingSeconds))
            $0.restTotalSeconds = totalSeconds
        }
    }

    func sendExerciseTimerStarted(seconds: Int) {
        update { $0.exerciseTimerEndsAt = Date.now.addingTimeInterval(TimeInterval(seconds)) }
    }

    func sendExerciseTimerStopped() {
        update { $0.exerciseTimerEndsAt = nil }
    }

    // MARK: - One-off commands (not part of the state snapshot)

    func sendRepTuning(sensitivity: [String: Double], tempo: [String: Double]) {
        sendMessage(["type": "repTuning", "sensitivity": sensitivity, "tempo": tempo])
    }

    private var calibrationRetryTask: Task<Void, Never>?

    func sendCalibrate(profileKey: String) {
        calibrationRetryTask?.cancel()
        let message: [String: Any] = ["type": "calibrate", "profileKey": profileKey]

        // If reachable now, send immediately
        if session?.isReachable == true {
            sendMessage(message)
            return
        }

        // Otherwise retry every 2 seconds until reachable or 30 second timeout
        calibrationRetryTask = Task {
            for _ in 0..<15 {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                if self.session?.isReachable == true {
                    self.sendMessage(message)
                    return
                }
            }
            print("WC calibrate: gave up after 30s — watch never became reachable")
        }
    }

    func cancelCalibrationRetry() {
        calibrationRetryTask?.cancel()
        calibrationRetryTask = nil
    }

    // MARK: - Pushing state

    /// Edit the active workout's state. Ignored when no workout is active, so a
    /// stray call after the workout ended can't resurrect it on the watch.
    private func update(_ change: (inout WatchSyncState) -> Void) {
        guard var state = watchState, state.isActive else { return }
        change(&state)
        watchState = state
        schedulePush()
    }

    /// Several edits usually happen together (current set + sets completed +
    /// timer); coalesce them into one snapshot sent on the next main-loop turn.
    private func schedulePush() {
        guard !pushScheduled else { return }
        pushScheduled = true
        Task { @MainActor in
            self.pushScheduled = false
            self.pushNow()
        }
    }

    /// Send the current snapshot: as application context (latest value is kept
    /// and delivered whenever the watch app next runs) and, if the watch is
    /// reachable right now, as a live message too.
    func pushNow() {
        // The Lock Screen Live Activity shows the same state, watch or not.
        WorkoutLiveActivity.sync(watchState)
        guard var state = watchState, let session, session.activationState == .activated else { return }
        let sequence = UserDefaults.standard.integer(forKey: Self.sequenceKey) + 1
        UserDefaults.standard.set(sequence, forKey: Self.sequenceKey)
        state.sequence = sequence
        state.sentAt = .now
        watchState = state
        let dict = state.toDictionary()
        do {
            try session.updateApplicationContext(dict)
        } catch {
            print("WC context update error: \(error.localizedDescription)")
        }
        sendMessage(dict)
    }

    /// Send a live message to the watch: over the mirrored workout session when
    /// there is one (works with the watch screen off), otherwise, or if that
    /// send fails, as a WatchConnectivity message.
    private func sendMessage(_ message: [String: Any]) {
        if isMirrored, let data = MirrorMessage.encode(message) {
            Self.sendViaMirror(data)
            return
        }
        guard let session, session.isReachable else {
            print("WC not reachable, message dropped: \(message["type"] as? String ?? "unknown")")
            return
        }
        Self.send(message, on: session)
    }

    /// `nonisolated` so the completion closure isn't main-actor isolated (HealthKit
    /// calls it on a background queue).
    nonisolated private static func sendViaMirror(_ data: Data) {
        MirroredWorkoutReceiver.shared.send(data) { success in
            guard !success else { return }
            let session = WCSession.default
            guard session.activationState == .activated, session.isReachable,
                  let message = MirrorMessage.decode(data) else { return }
            send(message, on: session)
        }
    }

    /// `nonisolated` on purpose: WCSession calls the error handler on a background
    /// queue and the SDK does not mark it `@Sendable`. A closure written inside
    /// this `@MainActor` class would inherit main-actor isolation and trap with a
    /// Swift 6 runtime isolation check the first time a send failed (e.g. the
    /// watch dropping out of range mid-workout).
    nonisolated private static func send(_ message: [String: Any], on session: WCSession) {
        session.sendMessage(message, replyHandler: nil, errorHandler: { error in
            print("WC send error: \(error.localizedDescription)")
        })
    }
}

extension PhoneConnectivityManager: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let reachable = session.isReachable
        Task { @MainActor in
            isWatchReachable = reachable
            pushNow()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            isWatchReachable = reachable
            // Whatever the watch missed while out of reach, give it the full picture.
            if reachable { pushNow() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Self.handleIncoming(message, viaMirror: false)
    }
}

extension PhoneConnectivityManager {
    /// A message from the watch, over WatchConnectivity or the mirrored workout session.
    nonisolated static func handleIncoming(_ message: [String: Any], viaMirror: Bool) {
        let type = message["type"] as? String
        let repCount = message["repCount"] as? Int
        let bpm = message["bpm"] as? Double
        let profileKey = message["profileKey"] as? String
        let magnitudes = message["magnitudes"] as? [Double]
        let timestamps = message["timestamps"] as? [Double]
        let completeSetExercise = message["exerciseName"] as? String
        let completeSetID = message["setID"] as? String
        let completedReps = (message["reps"] as? Int).flatMap { (0...100).contains($0) ? $0 : nil }
        let build = message["build"] as? String
        let kcal = message["kcal"] as? Double
        Task { @MainActor in
            let manager = PhoneConnectivityManager.shared
            if type == "activeEnergy", let kcal, kcal.isFinite, kcal >= 0 {
                manager.watchActiveEnergy = kcal
                manager.markWatchRecording()
                return
            }
            manager.handle(type: type, repCount: repCount, bpm: bpm, viaMirror: viaMirror,
                           profileKey: profileKey, magnitudes: magnitudes, timestamps: timestamps,
                           completeSetExercise: completeSetExercise, completeSetID: completeSetID,
                           completedReps: completedReps, build: build)
        }
    }

    private func handle(type: String?, repCount: Int?, bpm: Double?, viaMirror: Bool,
                        profileKey: String?, magnitudes: [Double]?, timestamps: [Double]?,
                        completeSetExercise: String?, completeSetID: String?,
                        completedReps: Int?, build: String?) {
        switch type {
        case "requestState":
            if let build, build != self.watchBuild {
                self.watchBuild = build
                UserDefaults.standard.set(build, forKey: Self.watchBuildKey)
            }
            self.pushNow()
        case "completeSet":
            self.watchRequestedCompleteSet = WatchCompleteSetRequest(
                exerciseName: completeSetExercise ?? "",
                setID: completeSetID.flatMap(UUID.init(uuidString:)),
                reps: completedReps
            )
        case "stopTimer":
            self.watchRequestedStopTimer = true
        case "repCount":
            self.watchReportedRepCount = repCount
        case "heartRate":
            if let bpm { self.receiveHeartRate(bpm, viaMirror: viaMirror) }
        case "calibrationData":
            self.calibrationProfileKey = profileKey
            self.calibrationMagnitudes = magnitudes
            self.calibrationTimestamps = timestamps
            self.calibrationDataReceivedCount += 1
        default:
            break
        }
    }
}
