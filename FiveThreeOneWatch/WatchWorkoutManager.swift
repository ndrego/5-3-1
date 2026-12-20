import Foundation
import HealthKit
import Synchronization
import WatchKit

/// Manages rest timer, HR monitoring via HKWorkoutSession, and haptics on the watch.
@MainActor @Observable
final class WatchWorkoutManager {
    var workoutActive = false
    /// Phone's ID for the workout this watch session belongs to.
    var activeWorkoutID: String?
    var currentHR: Double = 0
    var timerRunning = false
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
                toShare: [HKWorkoutType.workoutType(), activeEnergy, HKQuantityType(.workoutEffortScore)],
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
        // Already running: started early by the phone launching this app, or
        // recovered after a crash. Keep it rather than splitting the workout.
        if let existing = sessionHelper, existing.isRunning {
            existing.startMirroring()
            startHRPolling()
            return
        }
        sessionHelper?.stop(save: false)

        let helper = WorkoutSessionHelper()
        helper.onRemoteMessage = onRemoteMessage
        self.sessionHelper = helper
        helper.start()
        startHRPolling()
        #endif
    }

    /// True while an HKWorkoutSession is running (whether or not the phone's
    /// workout has claimed it yet).
    var hasRunningSession: Bool {
        sessionHelper?.isRunning ?? false
    }

    /// watchOS relaunched the app with a workout session still running (crash
    /// or system kill). Pick it back up so heart rate, calories and mirroring
    /// carry on; the phone's state then claims it as usual.
    func recoverWorkoutSession() async {
        #if !targetEnvironment(simulator)
        guard sessionHelper == nil else { return }
        do {
            guard let session = try await HKHealthStore().recoverActiveWorkoutSession() else { return }
            let helper = WorkoutSessionHelper()
            helper.onRemoteMessage = onRemoteMessage
            helper.adopt(session)
            sessionHelper = helper
            startHRPolling()
            print("[Workout] Recovered active session")
        } catch {
            print("[Workout] Recovery failed: \(error.localizedDescription)")
        }
        #endif
    }

    /// End a session nothing claimed: discard it if it was only started early
    /// (no workout happened), save it if it was a recovered real workout.
    func endUnclaimedSession(save: Bool) {
        guard !workoutActive else { return }
        hrPollTask?.cancel()
        hrPollTask = nil
        let helper = sessionHelper
        sessionHelper = nil
        currentHR = 0
        helper?.stop(save: save)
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
        helper?.stop(save: true, averageEffort: averageEffort)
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
    private(set) var restEndsAt: Date?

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
        timerRunning = true
        if isNewTimer { recovered = false }

        // The countdown itself is drawn by the system (Text(timerInterval:)),
        // so the app only needs to wake once, at the end, for the haptic.
        restTimerTask?.cancel()
        restTimerTask = Task {
            try? await Task.sleep(for: .seconds(max(endsAt.timeIntervalSinceNow, 0)))
            guard !Task.isCancelled, restEndsAt == endsAt else { return }
            timerCompleted()
        }
    }

    func stopTimer() {
        restTimerTask?.cancel()
        restTimerTask = nil
        restEndsAt = nil
        timerRunning = false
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

    private(set) var exerciseTimerEndsAt: Date?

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
        exerciseTimerRunning = true
        exerciseTimerTask = Task {
            try? await Task.sleep(for: .seconds(max(endsAt.timeIntervalSinceNow, 0)))
            guard !Task.isCancelled, exerciseTimerEndsAt == endsAt else { return }
            exerciseTimerRunning = false
            exerciseTimerEndsAt = nil
            WKInterfaceDevice.current().play(.notification)
        }
    }

    func stopExerciseTimer() {
        exerciseTimerTask?.cancel()
        exerciseTimerTask = nil
        exerciseTimerEndsAt = nil
        exerciseTimerRunning = false
    }

    // MARK: - Computed

    /// Fraction of the rest timer elapsed at `date` (for the progress ring).
    func timerProgress(at date: Date) -> Double {
        guard timerTotal > 0, let end = restEndsAt else { return 0 }
        let remaining = max(end.timeIntervalSince(date), 0)
        return min(max(1 - remaining / Double(timerTotal), 0), 1)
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


/// Owns the HKWorkoutSession and its delegates, kept apart from the
/// @MainActor @Observable manager because HealthKit calls back on its own queues.
final class WorkoutSessionHelper: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate, Sendable {
    private struct State {
        var session: HKWorkoutSession?
        var builder: HKLiveWorkoutBuilder?
        var latestHR: Double = 0
        var isMirroring = false
        var mirroringInFlight = false
        var onRemoteMessage: (@Sendable ([String: Any]) -> Void)?
    }

    private let healthStore = HKHealthStore()
    private let state = Mutex(State())

    /// Messages the phone sends over the mirror channel (decoded MirrorMessage
    /// dictionaries). Set before `start()`/`adopt(_:)`; called on a HealthKit queue.
    var onRemoteMessage: (@Sendable ([String: Any]) -> Void)? {
        get { state.withLock { $0.onRemoteMessage } }
        set { state.withLock { $0.onRemoteMessage = newValue } }
    }

    private var session: HKWorkoutSession? { state.withLock { $0.session } }

    var isRunning: Bool {
        guard let session else { return false }
        return session.state != .ended && session.state != .stopped
    }

    var isMirroring: Bool { state.withLock { $0.isMirroring } }

    func latestHeartRate() -> Double { state.withLock { $0.latestHR } }

    /// Start a new session. Call from the main thread.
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
            state.withLock {
                $0.session = session
                $0.builder = builder
            }

            session.startActivity(with: .now)
            builder.beginCollection(withStart: .now) { _, error in
                if let error { print("Builder begin collection error: \(error)") }
            }
            startMirroring()
        } catch {
            print("Failed to start workout session: \(error)")
        }
    }

    /// Take over a session recovered after the app was relaunched.
    func adopt(_ session: HKWorkoutSession) {
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: session.workoutConfiguration)
        session.delegate = self
        builder.delegate = self
        state.withLock {
            $0.session = session
            $0.builder = builder
        }
        startMirroring()
    }

    // MARK: - Mirroring to iPhone

    /// Mirror the session to the iPhone so live sync goes over HealthKit's own
    /// channel, which keeps running with the watch screen off. Safe to call
    /// repeatedly: it does nothing while mirroring is running or being started.
    func startMirroring() {
        guard let session, isRunning else { return }
        let skip = state.withLock { s -> Bool in
            if s.isMirroring || s.mirroringInFlight { return true }
            s.mirroringInFlight = true
            return false
        }
        guard !skip else { return }

        session.startMirroringToCompanionDevice { [weak self] success, error in
            self?.state.withLock {
                $0.mirroringInFlight = false
                $0.isMirroring = success
            }
            if let error {
                print("[Mirror] start failed: \(error.localizedDescription)")
            } else {
                print("[Mirror] mirroring to iPhone")
            }
        }
    }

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

    // MARK: - Ending

    /// End the session. `save: false` discards it (nothing worth keeping, e.g.
    /// started early but the phone's workout never arrived).
    func stop(save: Bool, averageEffort: Double? = nil) {
        let (session, builder) = state.withLock { s in
            defer { s.session = nil; s.builder = nil; s.isMirroring = false }
            return (s.session, s.builder)
        }
        guard let session, let builder else { return }
        session.end()

        guard save else {
            builder.discardWorkout()
            return
        }
        let healthStore = self.healthStore
        builder.endCollection(withEnd: .now) { _, _ in
            builder.finishWorkout { workout, error in
                if let error {
                    print("Finish workout error: \(error)")
                    return
                }
                if let workout, let effort = averageEffort {
                    Self.saveEffort(effort, for: workout, in: healthStore)
                }
            }
        }
    }

    /// Effort score (Apple's 1–10 scale), related to the saved workout so it
    /// shows in Fitness.
    private static func saveEffort(_ effort: Double, for workout: HKWorkout, in healthStore: HKHealthStore) {
        let sample = HKQuantitySample(
            type: HKQuantityType(.workoutEffortScore),
            quantity: HKQuantity(unit: .appleEffortScore(), doubleValue: min(max(effort, 1), 10)),
            start: workout.startDate,
            end: workout.endDate
        )
        healthStore.relateWorkoutEffortSample(sample, with: workout, activity: nil) { success, error in
            if let error {
                print("[Workout] Effort score not saved: \(error.localizedDescription)")
            } else if success {
                print("[Workout] Saved effort score \(String(format: "%.1f", effort))")
            }
        }
    }

    // MARK: - HKWorkoutSessionDelegate

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        print("Workout session failed: \(error.localizedDescription)")
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: Error?) {
        state.withLock { $0.isMirroring = false }
        print("[Mirror] iPhone disconnected: \(error?.localizedDescription ?? "no error")")
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        guard let handler = onRemoteMessage else { return }
        for item in data {
            if let message = MirrorMessage.decode(item) { handler(message) }
        }
    }

    // MARK: - HKLiveWorkoutBuilderDelegate

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let hrType = HKQuantityType(.heartRate)
        let energyType = HKQuantityType(.activeEnergyBurned)
        let session = workoutBuilder.workoutSession

        if collectedTypes.contains(hrType),
           let latest = workoutBuilder.statistics(for: hrType)?.mostRecentQuantity() {
            let bpm = latest.doubleValue(for: .count().unitDivided(by: .minute()))
            state.withLock { $0.latestHR = bpm }
            // Straight to the phone as soon as HealthKit delivers it (the 2 s
            // poll only feeds the watch UI and the WatchConnectivity fallback).
            if let data = MirrorMessage.encode(["type": "heartRate", "bpm": bpm]) {
                send(data, via: session) { _ in }
            }
        }

        // Apple's own active-energy estimate, so the phone shows the same
        // calories Fitness will.
        if collectedTypes.contains(energyType),
           let total = workoutBuilder.statistics(for: energyType)?.sumQuantity() {
            let kcal = total.doubleValue(for: .kilocalorie())
            if let data = MirrorMessage.encode(["type": "activeEnergy", "kcal": kcal]) {
                send(data, via: session) { _ in }
            }
        }
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
    }
}
