import Foundation
import HealthKit

/// Receives the watch's HKWorkoutSession when it starts mirroring to the iPhone
/// and carries the workout's live messages both ways over it (see MirrorMessage).
///
/// HealthKit keeps this channel alive while the watch app is in the background
/// (screen off), unlike WatchConnectivity messages, so heart rate, set changes
/// and timers stay in sync between sets. WatchConnectivity remains the fallback.
///
/// The start handler must be installed promptly at launch: HealthKit may launch
/// the app in the background just to hand it the mirrored session.
final class MirroredWorkoutReceiver: NSObject, HKWorkoutSessionDelegate, @unchecked Sendable {
    static let shared = MirroredWorkoutReceiver()

    private let healthStore = HKHealthStore()
    private let lock = NSLock()
    private var mirroredSession: HKWorkoutSession?

    func install() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        healthStore.workoutSessionMirroringStartHandler = { [weak self] session in
            self?.adopt(session)
        }
    }

    /// Launch the watch app in the background with a strength workout so it
    /// starts its session (heart rate, calories, mirroring) without the user
    /// opening it.
    func launchWatchApp() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        config.locationType = .indoor
        healthStore.startWatchApp(with: config) { _, error in
            if let error { print("[Mirror] couldn't launch watch app: \(error.localizedDescription)") }
        }
    }

    private func adopt(_ session: HKWorkoutSession) {
        session.delegate = self
        lock.lock()
        mirroredSession = session
        lock.unlock()
        print("[Mirror] received mirrored workout session")
        Self.reportMirroring(true)
    }

    private func release(_ session: HKWorkoutSession) {
        lock.lock()
        let isCurrent = mirroredSession === session
        if isCurrent { mirroredSession = nil }
        lock.unlock()
        if isCurrent { Self.reportMirroring(false) }
    }

    private static func reportMirroring(_ active: Bool) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                PhoneConnectivityManager.shared.setMirroring(active)
            }
        }
    }

    var isMirroring: Bool {
        lock.lock()
        defer { lock.unlock() }
        return mirroredSession != nil
    }

    /// Send an encoded MirrorMessage to the watch. `completion` gets false if
    /// there is no mirrored session or HealthKit rejected the send.
    func send(_ data: Data, completion: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        let session = mirroredSession
        lock.unlock()
        guard let session else {
            completion(false)
            return
        }
        session.sendToRemoteWorkoutSession(data: data) { success, error in
            if let error { print("[Mirror] send failed: \(error.localizedDescription)") }
            completion(success)
        }
    }

    // MARK: - HKWorkoutSessionDelegate

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {
        if toState == .ended || toState == .stopped {
            release(workoutSession)
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        print("[Mirror] mirrored session failed: \(error.localizedDescription)")
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: Error?) {
        print("[Mirror] watch disconnected: \(error?.localizedDescription ?? "no error")")
        release(workoutSession)
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        for item in data {
            guard let message = MirrorMessage.decode(item) else { continue }
            PhoneConnectivityManager.handleIncoming(message, viaMirror: true)
        }
    }
}
