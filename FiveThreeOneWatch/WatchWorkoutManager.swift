import Foundation
import HealthKit
import WatchKit

/// Manages rest timer, HR monitoring via HKWorkoutSession, and haptics on the watch.
@MainActor @Observable
final class WatchWorkoutManager {
    var workoutActive = false
    /// Phone's ID for the workout this watch session belongs to.
    var activeWorkoutID: String?
    var currentHR: Double = 0
    var timerRunning = false
    var timerRemaining: Int = 0
    var timerTotal: Int = 0
    var recovered = false
    var recoveryTargetHR: Int?
    var onTimerCompleted: (() -> Void)?

    // Callback for sending HR to the phone
    var onHeartRateUpdate: ((Double) -> Void)?
    /// Handler for messages the phone sends over the mirrored workout session.
    var onRemoteMessage: (@Sendable ([String: Any]) -> Void)?

    /// The running workout session, when it is mirrored to the phone (the live
    /// sync channel that works with the screen off).
    var mirrorChannel: WorkoutSessionHelper? {
        guard let sessionHelper, sessionHelper.isMirroring else { return nil }
        return sessionHelper
    }

    // Current exercise context
    var currentSetID: String = ""
    var currentExercise: String = ""
    var currentSetNumber: Int = 0
    var currentTotalSets: Int = 0
    var currentWeight: Double = 0
    var currentTargetReps: Int = 0
    var currentIsAMRAP = false
    var currentIsTimed = false
    var currentSetType: String = "main"
    var setsCompleted: Int = 0

    // Exercise timer (for timed exercises like planks)
    var exerciseTimerRunning = false
    var exerciseTimerRemaining: Int = 0
    private var exerciseTimerTask: Task<Void, Never>?

    private var sessionHelper: WorkoutSessionHelper?
    private var hrPollTask: Task<Void, Never>?
    private var restTimerTask: Task<Void, Never>?

    // MARK: - Heart Rate

    func requestHRAuthorization() async {
        #if DEBUG && targetEnvironment(simulator)
        startSimulation()
        return
        #else
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let healthStore = HKHealthStore()
        let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate)!
        let activeEnergy = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)!
        do {
            try await healthStore.requestAuthorization(
                toShare: [HKWorkoutType.workoutType(), activeEnergy],
                read: [hrType, activeEnergy]
            )
        } catch {
            print("Watch HR authorization failed: \(error)")
        }
        #endif
    }

    /// Start an HKWorkoutSession to enable continuous heart rate streaming.
    func startWorkoutSession() {
        #if DEBUG && targetEnvironment(simulator)
        startSimulation()
        #else
        // If there's already a session running, stop it first
        if let existing = sessionHelper {
            existing.stop()
            sessionHelper = nil
        }

        let helper = WorkoutSessionHelper()
        helper.onRemoteMessage = onRemoteMessage
        self.sessionHelper = helper
        helper.start()
        startHRPolling()
        #endif
    }

    /// Retry mirroring (e.g. the iPhone was out of range when the workout started).
    func ensureMirroring() {
        sessionHelper?.startMirroring()
    }

    /// Stop the HKWorkoutSession when the workout finishes.
    func stopWorkoutSession(averageEffort: Double? = nil) {
        #if DEBUG
        simulationTask?.cancel()
        simulationTask = nil
        #endif
        hrPollTask?.cancel()
        hrPollTask = nil
        let helper = sessionHelper
        sessionHelper = nil
        currentHR = 0
        helper?.stop(averageEffort: averageEffort)
    }

    /// Poll the workout builder for latest HR every 2 seconds.
    private func startHRPolling() {
        hrPollTask?.cancel()
        hrPollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                let bpm = sessionHelper?.latestHeartRate() ?? 0
                if bpm > 0 {
                    currentHR = bpm
                    onHeartRateUpdate?(bpm)
                    checkRecovery()
                }
            }
        }
    }

    // MARK: - Rest Timer

    /// Wall-clock end of the running rest timer (from the phone).
    private var restEndsAt: Date?

    /// Match the phone's rest timer. `endsAt == nil` means no timer is running.
    /// Counting down to a shared deadline keeps both devices in step even if
    /// this app was suspended or messages arrived late.
    func syncRestTimer(endsAt: Date?, total: Int, recoveryHR: Int?) {
        guard let endsAt, endsAt.timeIntervalSinceNow > 0 else {
            guard timerRunning else { return }
            // The phone's timer ended. If ours was about to finish anyway it's a
            // natural completion (buzz); otherwise the user skipped it (silent).
            let naturalEnd = (restEndsAt?.timeIntervalSinceNow ?? .infinity) < 2
            if naturalEnd { timerCompleted() } else { stopTimer() }
            return
        }
        timerTotal = max(total, 1)
        recoveryTargetHR = recoveryHR
        if timerRunning, let current = restEndsAt, abs(current.timeIntervalSince(endsAt)) < 0.5 {
            return  // same timer, nothing to do
        }
        let isNewTimer = !timerRunning
        restEndsAt = endsAt
        timerRemaining = Int(endsAt.timeIntervalSinceNow.rounded(.up))
        timerRunning = true
        if isNewTimer { recovered = false }

        restTimerTask?.cancel()
        restTimerTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let end = restEndsAt else { return }
                let remaining = Int(end.timeIntervalSinceNow.rounded(.up))
                if remaining != timerRemaining { timerRemaining = max(remaining, 0) }
                if remaining <= 0 {
                    timerCompleted()
                    return
                }
            }
        }
    }

    func stopTimer() {
        restTimerTask?.cancel()
        restTimerTask = nil
        restEndsAt = nil
        timerRunning = false
        timerRemaining = 0
        recovered = false
        recoveryTargetHR = nil
    }

    private func timerCompleted() {
        WKInterfaceDevice.current().play(.notification)
        stopTimer()
        onTimerCompleted?()
    }

    private func checkRecovery() {
        guard let target = recoveryTargetHR, !recovered, timerRunning else { return }
        if currentHR > 0 && currentHR <= Double(target) {
            recovered = true
            WKInterfaceDevice.current().play(.notification)
        }
    }

    // MARK: - Exercise Context

    func updateCurrentSet(setID: String, exercise: String, setNumber: Int, totalSets: Int, setsCompleted: Int, weight: Double, targetReps: Int, isAMRAP: Bool, setType: String, isTimed: Bool) {
        let completedMore = setsCompleted > self.setsCompleted && exercise == currentExercise
        currentSetID = setID
        currentExercise = exercise
        currentSetNumber = setNumber
        currentTotalSets = totalSets
        self.setsCompleted = setsCompleted
        currentWeight = weight
        currentTargetReps = targetReps
        currentIsAMRAP = isAMRAP
        currentIsTimed = isTimed
        currentSetType = setType
        if completedMore {
            WKInterfaceDevice.current().play(.click)
        }
    }

    func clearCurrentSet() {
        updateCurrentSet(setID: "", exercise: "", setNumber: 0, totalSets: 0, setsCompleted: 0,
                         weight: 0, targetReps: 0, isAMRAP: false, setType: "main", isTimed: false)
    }

    // MARK: - Exercise Timer

    private var exerciseTimerEndsAt: Date?

    func syncExerciseTimer(endsAt: Date?) {
        guard let endsAt, endsAt.timeIntervalSinceNow > 0 else {
            if exerciseTimerRunning { stopExerciseTimer() }
            return
        }
        if exerciseTimerRunning, let current = exerciseTimerEndsAt, abs(current.timeIntervalSince(endsAt)) < 0.5 {
            return
        }
        exerciseTimerTask?.cancel()
        exerciseTimerEndsAt = endsAt
        exerciseTimerRemaining = Int(endsAt.timeIntervalSinceNow.rounded(.up))
        exerciseTimerRunning = true
        exerciseTimerTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let end = exerciseTimerEndsAt else { return }
                let remaining = Int(end.timeIntervalSinceNow.rounded(.up))
                if remaining != exerciseTimerRemaining { exerciseTimerRemaining = max(remaining, 0) }
                if remaining <= 0 {
                    exerciseTimerRunning = false
                    exerciseTimerEndsAt = nil
                    WKInterfaceDevice.current().play(.notification)
                    return
                }
            }
        }
    }

    func stopExerciseTimer() {
        exerciseTimerTask?.cancel()
        exerciseTimerTask = nil
        exerciseTimerEndsAt = nil
        exerciseTimerRunning = false
        exerciseTimerRemaining = 0
    }

    // MARK: - Computed

    var timerProgress: Double {
        guard timerTotal > 0 else { return 0 }
        return Double(timerTotal - timerRemaining) / Double(timerTotal)
    }

    var formattedRemaining: String {
        let m = timerRemaining / 60
        let s = timerRemaining % 60
        return String(format: "%d:%02d", m, s)
    }

    var formattedWeight: String {
        if currentWeight == currentWeight.rounded() {
            return "\(Int(currentWeight))"
        }
        return String(format: "%.1f", currentWeight)
    }

    // MARK: - Simulation (DEBUG only)

    #if DEBUG
    private var simulationTask: Task<Void, Never>?

    private func startSimulation() {
        simulationTask?.cancel()
        simulationTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                let base: Double = timerRunning ? 130 : 85
                let noise = Double.random(in: -8...8)
                let bpm = base + noise
                currentHR = bpm
                onHeartRateUpdate?(bpm)
                checkRecovery()
            }
        }
    }
    #endif
}

// MARK: - Workout Session Helper (non-MainActor, handles HealthKit delegates)

/// Separate class to own the HKWorkoutSession and its delegates,
/// avoiding conflicts between @MainActor @Observable and HealthKit's threading.
final class WorkoutSessionHelper: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate, @unchecked Sendable {
    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?

    /// Latest HR value, updated from HealthKit delegate callbacks on their own queue.
    private var _latestHR: Double = 0
    private let hrLock = NSLock()

    /// Synchronous start — call from main thread. HealthKit on watchOS expects main thread.
    func start() {
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        config.locationType = .indoor

        do {
            let session = try HKWorkoutSession(healthStore: healthStore, configuration: config)
            let builder = session.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: config)

            session.delegate = self
            builder.delegate = self

            self.session = session
            self.builder = builder

            session.startActivity(with: .now)
            builder.beginCollection(withStart: .now) { success, error in
                if let error {
                    print("Builder begin collection error: \(error)")
                }
            }
            startMirroring()
        } catch {
            print("Failed to start workout session: \(error)")
        }
    }

    // MARK: - Mirroring to iPhone

    private var _isMirroring = false
    private var mirroringInFlight = false
    private let mirrorLock = NSLock()

    /// Mirror the session to the iPhone so heart rate reaches it through
    /// HealthKit's own channel, which keeps running with the watch screen off
    /// (WatchConnectivity messages stall then). Safe to call repeatedly: it does
    /// nothing while mirroring is running or being started.
    func startMirroring() {
        guard let session, session.state != .ended, session.state != .stopped else { return }
        mirrorLock.lock()
        let skip = _isMirroring || mirroringInFlight
        if !skip { mirroringInFlight = true }
        mirrorLock.unlock()
        guard !skip else { return }

        session.startMirroringToCompanionDevice { [weak self] success, error in
            guard let self else { return }
            self.mirrorLock.lock()
            self.mirroringInFlight = false
            self._isMirroring = success
            self.mirrorLock.unlock()
            if let error {
                print("[Mirror] start failed: \(error.localizedDescription)")
            } else {
                print("[Mirror] mirroring to iPhone")
            }
        }
    }

    var isMirroring: Bool {
        mirrorLock.lock()
        defer { mirrorLock.unlock() }
        return _isMirroring
    }

    /// Messages the phone sends over the mirror channel (decoded MirrorMessage
    /// dictionaries). Set before `start()`; called on a HealthKit queue.
    var onRemoteMessage: (@Sendable ([String: Any]) -> Void)?

    /// Send an encoded MirrorMessage to the phone. `completion` gets false if
    /// mirroring isn't running or HealthKit rejected the send.
    func send(_ data: Data, via session: HKWorkoutSession? = nil, completion: @escaping @Sendable (Bool) -> Void) {
        guard isMirroring, let session = session ?? self.session else {
            completion(false)
            return
        }
        session.sendToRemoteWorkoutSession(data: data) { success, error in
            if let error { print("[Mirror] send failed: \(error.localizedDescription)") }
            completion(success)
        }
    }

    /// Stop the workout, optionally saving an effort score (1-10 RPE mapped to Apple's 1-10 scale).
    func stop(averageEffort: Double? = nil) {
        guard let session, let builder else { return }
        session.end()

        // Save effort sample before finishing if available
        if let effort = averageEffort {
            addEffortSample(effort: effort, builder: builder)
        }

        // Capture the builder itself (not self.builder, which is cleared just
        // below) so finishWorkout actually runs and the workout is saved.
        builder.endCollection(withEnd: .now) { _, _ in
            builder.finishWorkout { _, error in
                if let error {
                    print("Finish workout error: \(error)")
                }
            }
        }
        self.session = nil
        self.builder = nil
    }

    private func addEffortSample(effort: Double, builder: HKLiveWorkoutBuilder) {
        if #available(watchOS 11.0, *) {
            let type = HKQuantityType(.workoutEffortScore)
            let quantity = HKQuantity(unit: .appleEffortScore(), doubleValue: effort)
            let sample = HKQuantitySample(
                type: type,
                quantity: quantity,
                start: builder.startDate ?? .now,
                end: .now
            )
            builder.add([sample]) { success, error in
                if let error {
                    print("Failed to add effort sample: \(error)")
                } else {
                    print("[Workout] Saved effort score: \(String(format: "%.1f", effort))")
                }
            }
        } else {
            print("[Workout] Effort score requires watchOS 11+, skipping")
        }
    }

    /// Thread-safe read of the latest HR.
    func latestHeartRate() -> Double {
        hrLock.lock()
        let val = _latestHR
        hrLock.unlock()
        return val
    }

    // MARK: - HKWorkoutSessionDelegate

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        print("Workout session failed: \(error.localizedDescription)")
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: Error?) {
        mirrorLock.lock()
        _isMirroring = false
        mirrorLock.unlock()
        print("[Mirror] iPhone disconnected: \(error?.localizedDescription ?? "no error")")
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        guard let handler = onRemoteMessage else { return }
        for item in data {
            if let message = MirrorMessage.decode(item) { handler(message) }
        }
    }

    // MARK: - HKLiveWorkoutBuilderDelegate

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate)!
        guard collectedTypes.contains(hrType) else { return }

        if let stats = workoutBuilder.statistics(for: hrType),
           let latest = stats.mostRecentQuantity() {
            let bpm = latest.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
            hrLock.lock()
            _latestHR = bpm
            hrLock.unlock()
            // Straight to the phone as soon as HealthKit delivers it (the 2 s
            // poll only feeds the watch UI and the WatchConnectivity fallback).
            if isMirroring, let session = workoutBuilder.workoutSession,
               let data = MirrorMessage.encode(["type": "heartRate", "bpm": bpm]) {
                send(data, via: session) { _ in }
            }
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
    }
}
