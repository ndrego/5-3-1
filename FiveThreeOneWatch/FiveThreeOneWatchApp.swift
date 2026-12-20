import SwiftUI

@main
struct FiveThreeOneWatchApp: App {
    @State private var connectivityManager = WatchConnectivityManager()
    @State private var workoutManager = WatchWorkoutManager()
    @State private var repCountingManager = RepCountingManager()

    var body: some Scene {
        WindowGroup {
            WatchHomeView(
                connectivity: connectivityManager,
                workoutManager: workoutManager,
                repCountingManager: repCountingManager
            )
            .onAppear {
                // Wire up managers before activating so the first state
                // snapshot (delivered on activation) has somewhere to go.
                connectivityManager.workoutManager = workoutManager
                connectivityManager.repCountingManager = repCountingManager
                connectivityManager.activate()
                repCountingManager.requestMotionAuthorization()
            }
        }
    }
}
