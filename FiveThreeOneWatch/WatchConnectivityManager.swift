import Foundation
import WatchConnectivity
import WatchKit

/// Watch-side WatchConnectivity manager. Receives rest timer and workout state from the phone.
/// Separated from NSObject/WCSessionDelegate to avoid @MainActor @Observable + delegate dispatch crashes.
@MainActor @Observable
final class WatchConnectivityManager {
    var isPhoneReachable = false
    var workoutManager: WatchWorkoutManager?
    var repCountingManager: RepCountingManager?
    var repCountingEnabled = false
    private var currentExerciseName: String?

    /// Last snapshot received from the phone (applied or not).
    private(set) var lastState: WatchSyncState?
    /// Workout the user ended from the watch. The phone may still be running it;
    /// we stop following it until the user taps Resume.
    private(set) var dismissedWorkoutID: String?

    /// The phone has a workout running that this watch is not following.
    var phoneWorkoutAvailable: Bool {
        guard let lastState, lastState.isActive, !lastState.isStale() else { return false }
        return !(workoutManager?.workoutActive ?? false)
    }

    private var delegateHelper: WCSessionDelegateHelper?

    func activate() {
        guard delegateHelper == nil, WCSession.isSupported() else { return }
        let helper = WCSessionDelegateHelper(manager: self)
        self.delegateHelper = helper
        let session = WCSession.default
        session.delegate = helper
        session.activate()
    }

    /// Ask the phone for its current state (e.g. when the watch app comes back
    /// to the foreground). The reply arrives as a normal state snapshot.
    func requestState() {
        delegateHelper?.send(["type": "requestState", "build": BuildInfo.display])
    }

    func sendCompleteSet() {
        let sent = delegateHelper?.send([
            "type": "completeSet",
            "exerciseName": currentExerciseName ?? "",
            "setID": lastState?.setID ?? ""
        ]) ?? false
        if !sent {
            // Phone unreachable: tell the user it didn't go through rather than
            // silently showing the same set again.
            WKInterfaceDevice.current().play(.failure)
        }
    }

    func sendStopTimer() {
        delegateHelper?.send(["type": "stopTimer"])
    }

    func sendRepCount(_ count: Int) {
        delegateHelper?.send(["type": "repCount", "repCount": count])
    }

    func sendHeartRate(_ bpm: Double) {
        delegateHelper?.send(["type": "heartRate", "bpm": bpm])
    }

    func sendCalibrationData(profileKey: String, magnitudes: [Double], timestamps: [Double]) {
        delegateHelper?.send([
            "type": "calibrationData",
            "profileKey": profileKey,
            "magnitudes": magnitudes,
            "timestamps": timestamps
        ])
    }

    func handleCalibrate(profileKey: String) {
        print("[WC] Starting calibration for profile: \(profileKey)")
        repCountingManager?.onCalibrationSamples = { [weak self] magnitudes, timestamps in
            self?.sendCalibrationData(profileKey: profileKey, magnitudes: magnitudes, timestamps: timestamps)
        }
        repCountingManager?.startCalibration()
    }

    // MARK: - State sync

    /// Apply a snapshot from the phone. Snapshots are complete, so applying one
    /// fully replaces whatever the watch was showing; out-of-order or duplicate
    /// snapshots are ignored by sequence number.
    func apply(_ incoming: WatchSyncState) {
        guard WatchSyncState.shouldApply(incoming, over: lastState) else { return }
        lastState = incoming

        guard incoming.isActive, !incoming.isStale() else {
            if workoutManager?.workoutActive ?? false {
                stopWorkout(averageEffort: incoming.averageEffort)
            }
            return
        }
        if incoming.workoutID == dismissedWorkoutID { return }

        // A different workout than the one we're running (the phone's "finish"
        // for the old one never arrived): close the old session first.
        if let running = workoutManager?.activeWorkoutID, running != incoming.workoutID {
            stopWorkout()
        }
        startWorkout(id: incoming.workoutID)

        let setChanged = incoming.setID != workoutManager?.currentSetID
        currentExerciseName = incoming.exerciseName
        repCountingEnabled = incoming.repCountingEnabled
        workoutManager?.updateCurrentSet(
            setID: incoming.setID,
            exercise: incoming.exerciseName,
            setNumber: incoming.setNumber,
            totalSets: incoming.totalSets,
            setsCompleted: incoming.setsCompleted,
            weight: incoming.weight,
            targetReps: incoming.targetReps,
            isAMRAP: incoming.isAMRAP,
            setType: incoming.setType,
            isTimed: incoming.isTimed
        )

        let restWasRunning = workoutManager?.timerRunning ?? false
        workoutManager?.syncRestTimer(
            endsAt: incoming.restEndsAt,
            total: incoming.restTotalSeconds,
            recoveryHR: incoming.recoveryHR
        )
        workoutManager?.syncExerciseTimer(endsAt: incoming.exerciseTimerEndsAt)

        // Rep counting belongs to one set: stop it when the set changes, a rest
        // starts, or the phone turned it off.
        let restStarted = !restWasRunning && (workoutManager?.timerRunning ?? false)
        if setChanged || restStarted || !incoming.repCountingEnabled || incoming.isTimed {
            _ = repCountingManager?.stopCounting()
        }
    }

    /// User ended the workout from the watch. Stops the watch side only.
    func endWorkoutFromWatch() {
        dismissedWorkoutID = workoutManager?.activeWorkoutID ?? lastState?.workoutID
        sendStopTimer()
        stopWorkout()
    }

    /// Start following the phone's workout again after ending it on the watch.
    func resumePhoneWorkout() {
        dismissedWorkoutID = nil
        guard let state = lastState else { return }
        lastState = nil  // force re-apply
        apply(state)
        requestState()
    }

    // MARK: - One-off commands

    func handleMessage(type: String, sensitivity: [String: Double]?, tempo: [String: Double]?) {
        switch type {
        case "repTuning":
            if let sensitivity {
                repCountingManager?.sensitivityOverrides = sensitivity
            }
            if let tempo {
                repCountingManager?.tempoOverrides = tempo
            }
        default:
            break
        }
    }

    func startRepCounting() {
        guard repCountingEnabled, let name = currentExerciseName, !name.isEmpty else { return }
        repCountingManager?.onRepCounted = { [weak self] count in
            self?.sendRepCount(count)
        }
        repCountingManager?.startCounting(exerciseName: name)
    }

    private func startWorkout(id: String) {
        guard let workoutManager, !workoutManager.workoutActive else { return }
        print("[WC] startWorkout \(id)")
        workoutManager.workoutActive = true
        workoutManager.activeWorkoutID = id
        workoutManager.onHeartRateUpdate = { [weak self] bpm in
            self?.sendHeartRate(bpm)
        }
        workoutManager.startWorkoutSession()
    }

    func stopWorkout(averageEffort: Double? = nil) {
        workoutManager?.workoutActive = false
        workoutManager?.activeWorkoutID = nil
        workoutManager?.stopTimer()
        workoutManager?.stopExerciseTimer()
        workoutManager?.clearCurrentSet()
        workoutManager?.stopWorkoutSession(averageEffort: averageEffort)
        repCountingManager?.stopAccelerometer()
    }

    func handleReachabilityChanged(_ reachable: Bool) {
        let becameReachable = reachable && !isPhoneReachable
        isPhoneReachable = reachable
        if becameReachable { requestState() }
    }
}

// MARK: - WCSession Delegate Helper (non-MainActor, handles WCSession delegates)

/// Separate class to own WCSessionDelegate conformance,
/// avoiding conflicts between @MainActor @Observable and WCSession's background queue callbacks.
final class WCSessionDelegateHelper: NSObject, WCSessionDelegate, @unchecked Sendable {
    private weak var manager: WatchConnectivityManager?

    init(manager: WatchConnectivityManager) {
        self.manager = manager
    }

    /// Returns false if the phone isn't reachable and nothing was sent.
    @discardableResult
    func send(_ message: [String: Any]) -> Bool {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return false }
        session.sendMessage(message, replyHandler: nil) { error in
            print("WC send error: \(error.localizedDescription)")
        }
        return true
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let reachable = session.isReachable
        // Latest state the phone published, even if we weren't running at the time.
        let state = WatchSyncState(dictionary: session.receivedApplicationContext)
        Task { @MainActor [weak self] in
            if let state { self?.manager?.apply(state) }
            self?.manager?.handleReachabilityChanged(reachable)
            if reachable { self?.manager?.requestState() }
        }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor [weak self] in
            self?.manager?.handleReachabilityChanged(reachable)
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let state = WatchSyncState(dictionary: applicationContext) else { return }
        Task { @MainActor [weak self] in
            self?.manager?.apply(state)
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let type = message["type"] as? String else { return }

        if let state = WatchSyncState(dictionary: message) {
            Task { @MainActor [weak self] in
                self?.manager?.apply(state)
            }
            return
        }

        if type == "calibrate" {
            let profileKey = message["profileKey"] as? String ?? ""
            Task { @MainActor [weak self] in
                self?.manager?.handleCalibrate(profileKey: profileKey)
            }
            return
        }

        let sensitivity = message["sensitivity"] as? [String: Double]
        let tempo = message["tempo"] as? [String: Double]
        Task { @MainActor [weak self] in
            self?.manager?.handleMessage(type: type, sensitivity: sensitivity, tempo: tempo)
        }
    }
}
