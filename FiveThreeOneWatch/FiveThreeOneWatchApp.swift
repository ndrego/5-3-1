import HealthKit
import SwiftUI
import WatchKit

@main
struct FiveThreeOneWatchApp: App {
    @WKApplicationDelegateAdaptor private var appDelegate: WatchAppDelegate

    var body: some Scene {
        WindowGroup {
            WatchHomeView(
                connectivity: appDelegate.connectivity,
                workoutManager: appDelegate.workoutManager,
                repCountingManager: appDelegate.repCountingManager
            )
            .onAppear { appDelegate.wireUp() }
        }
    }
}

/// Owns the managers so they exist even when watchOS launches the app in the
/// background: the phone starting a workout (startWatchApp) or recovery of a
/// workout session after a crash. Neither of those shows the UI first.
@MainActor
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    let connectivity = WatchConnectivityManager()
    let workoutManager = WatchWorkoutManager()
    let repCountingManager = RepCountingManager()
    private var isWired = false

    /// Wire up managers before activating so the first state snapshot
    /// (delivered on activation) has somewhere to go.
    func wireUp() {
        guard !isWired else { return }
        isWired = true
        connectivity.workoutManager = workoutManager
        connectivity.repCountingManager = repCountingManager
        connectivity.activate()
        repCountingManager.requestMotionAuthorization()
    }

    func applicationDidFinishLaunching() {
        wireUp()
    }

    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        wireUp()
        connectivity.startSessionForPhoneWorkout()
    }

    func handleActiveWorkoutRecovery() {
        wireUp()
        Task { await connectivity.recoverSession() }
    }
}
