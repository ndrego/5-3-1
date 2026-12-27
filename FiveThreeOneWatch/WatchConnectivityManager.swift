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
        // Workout callbacks don't depend on which workout runs, so wire them
        // once — before any session can start or be recovered.
        workoutManager?.onHeartRateUpdate = { [weak self] bpm in
            self?.sendHeartRate(bpm)
        }
        workoutManager?.onRemoteMessage = { message in helper.route(message) }
        let session = WCSession.default
        session.delegate = helper
        session.activate()
    }

    // MARK: - Sessions started before the phone's state arrives

    private var unclaimedSessionTask: Task<Void, Never>?

    /// The phone launched this app to start its workout (HKHealthStore
    /// startWatchApp): start the session right away so heart rate and
    /// mirroring are running before the phone's state arrives and claims it.
    func startSessionForPhoneWorkout() {
        guard let workoutManager, !workoutManager.workoutActive else { return }
        workoutManager.startWorkoutSession()
        requestState()
        expireUnclaimedSession(save: false)
    }

    /// watchOS relaunched the app with a workout still running.
    func recoverSession() async {
        await workoutManager?.recoverWorkoutSession()
        guard workoutManager?.hasRunningSession == true else { return }
        // The phone's last state (application context) normally arrives with
        // activation and claims it; ask in case it changed.
        if let lastState { self.lastState = nil; apply(lastState) }
        requestState()
        expireUnclaimedSession(save: true)
    }

    /// If no active workout from the phone claims the session within two
    /// minutes, end it so it doesn't run (and drain the battery) forever.
    private func expireUnclaimedSession(save: Bool) {
        unclaimedSessionTask?.cancel()
        unclaimedSessionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled, let self, let workoutManager = self.workoutManager,
                  !workoutManager.workoutActive else { return }
            print("[WC] No phone workout claimed the session; ending it")
            workoutManager.endUnclaimedSession(save: save)
        }
    }

    /// Ask the phone for its current state (e.g. when the watch app comes back
    /// to the foreground). The reply arrives as a normal state snapshot.
    func requestState() {
        send(["type": "requestState", "build": BuildInfo.display])
    }

    /// `reps`: what the user actually did (Digital Crown); nil logs the target.
    func sendCompleteSet(reps: Int? = nil) {
        var message: [String: Any] = [
            "type": "completeSet",
            "exerciseName": currentExerciseName ?? "",
            "setID": lastState?.setID ?? ""
        ]
        if let reps { message["reps"] = reps }
        let sent = send(message, hapticIfUndelivered: true)
        if !sent {
            // Phone unreachable: tell the user it didn't go through rather than
            // silently showing the same set again.
            WKInterfaceDevice.current().play(.failure)
        }
    }

    func sendStopTimer() {
        send(["type": "stopTimer"])
    }

    func sendRepCount(_ count: Int) {
        send(["type": "repCount", "repCount": count])
    }

    /// Fallback route only: while mirrored, the session helper sends each
    /// reading itself as soon as HealthKit delivers it.
    func sendHeartRate(_ bpm: Double) {
        guard workoutManager?.mirrorChannel == nil else { return }
        delegateHelper?.send(["type": "heartRate", "bpm": bpm])
    }

    func sendCalibrationData(profileKey: String, magnitudes: [Double], timestamps: [Double]) {
        send([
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

    /// Send a live message to the phone: over the mirrored workout session when
    /// there is one (works with the screen off), otherwise, or if that send
    /// fails, as a WatchConnectivity message. Returns false only when there was
    /// no route at all.
    @discardableResult
    private func send(_ message: [String: Any], hapticIfUndelivered: Bool = false) -> Bool {
        if let mirror = workoutManager?.mirrorChannel, let data = MirrorMessage.encode(message) {
            Self.sendViaMirror(data, on: mirror, hapticIfUndelivered: hapticIfUndelivered)
            return true
        }
        return delegateHelper?.send(message) ?? false
    }

    /// `nonisolated` so the completion closure isn't main-actor isolated
    /// (HealthKit calls it on a background queue).
    nonisolated private static func sendViaMirror(_ data: Data, on mirror: WorkoutSessionHelper, hapticIfUndelivered: Bool) {
        mirror.send(data) { success in
            guard !success else { return }
            let session = WCSession.default
            if session.activationState == .activated, session.isReachable, let message = MirrorMessage.decode(data) {
                session.sendMessage(message, replyHandler: nil) { error in
                    print("WC send error: \(error.localizedDescription)")
                }
            } else if hapticIfUndelivered {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { WKInterfaceDevice.current().play(.failure) }
                }
            }
        }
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
        unclaimedSessionTask?.cancel()
        workoutManager.workoutActive = true
        workoutManager.activeWorkoutID = id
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
        if becameReachable {
            requestState()
            if workoutManager?.workoutActive == true { workoutManager?.ensureMirroring() }
        }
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
        route(message)
    }

    /// A message from the phone, over WatchConnectivity or the mirrored workout session.
    func route(_ message: [String: Any]) {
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
