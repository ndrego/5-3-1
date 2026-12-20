import ActivityKit
import Foundation

/// Keeps the workout Live Activity in step with the workout state the phone
/// already publishes to the watch (`WatchSyncState`), so the Lock Screen, the
/// Dynamic Island and the watch's Smart Stack show the same set and rest timer.
@MainActor
enum WorkoutLiveActivity {
    /// Shown as the activity's title (the template name).
    static var title = "Workout"

    /// Updates run one after another so a quick start-then-update can't race.
    private static var lastUpdate: Task<Void, Never>?

    static func sync(_ state: WatchSyncState?) {
        guard !ProcessInfo.processInfo.arguments.contains("-UITests") else { return }
        let title = self.title
        let previous = lastUpdate
        lastUpdate = Task {
            await previous?.value
            await apply(state, title: title)
        }
    }

    /// `nonisolated` so the (non-Sendable) Activity values stay in this task.
    nonisolated private static func apply(_ state: WatchSyncState?, title: String) async {
        let activities = Activity<WorkoutActivityAttributes>.activities

        guard let state, state.isActive, !state.isStale() else {
            for activity in activities { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }

        var content = WorkoutActivityAttributes.ContentState()
        content.exerciseName = state.exerciseName
        content.setNumber = state.setNumber
        content.totalSets = state.totalSets
        content.weight = state.weight
        content.targetReps = state.targetReps
        content.isAMRAP = state.isAMRAP
        content.isTimed = state.isTimed
        content.restEndsAt = state.restEndsAt
        content.restTotalSeconds = state.restTotalSeconds
        content.exerciseTimerEndsAt = state.exerciseTimerEndsAt
        // Stale once rest ends, so the Lock Screen flips to "Rest's over" even
        // if the app is suspended and can't send an update.
        let activityContent = ActivityContent(state: content, staleDate: state.restEndsAt)

        var updated = false
        for activity in activities {
            if !updated, activity.attributes.workoutID == state.workoutID {
                await activity.update(activityContent)
                updated = true
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        guard !updated, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = WorkoutActivityAttributes(workoutID: state.workoutID, title: title, startedAt: .now)
        do {
            _ = try Activity.request(attributes: attributes, content: activityContent)
        } catch {
            print("[LiveActivity] couldn't start: \(error.localizedDescription)")
        }
    }
}
