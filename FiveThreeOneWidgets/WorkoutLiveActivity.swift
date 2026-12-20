import ActivityKit
import SwiftUI
import WidgetKit

@main
struct FiveThreeOneWidgets: WidgetBundle {
    var body: some Widget {
        WorkoutLiveActivity()
    }
}

struct WorkoutLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkoutActivityAttributes.self) { context in
            LockScreenView(attributes: context.attributes, state: context.state, isStale: context.isStale)
                .activityBackgroundTint(Color.black.opacity(0.75))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let resting = state.isResting && !context.isStale
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.title, systemImage: "figure.strengthtraining.traditional")
                        .font(.caption)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if resting, let end = state.restEndsAt {
                        Text(timerInterval: Date.now...end, countsDown: true)
                            .font(.title2.monospacedDigit().bold())
                            .foregroundStyle(.blue)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 80)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.exerciseName.isEmpty ? "Workout in progress" : state.exerciseName)
                            .font(.headline)
                        if !state.setSummary.isEmpty {
                            Text(state.setSummary).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: resting ? "timer" : "figure.strengthtraining.traditional")
                    .foregroundStyle(resting ? .blue : .green)
            } compactTrailing: {
                if resting, let end = state.restEndsAt {
                    Text(timerInterval: Date.now...end, countsDown: true)
                        .monospacedDigit()
                        .frame(maxWidth: 44)
                } else if state.totalSets > 0 {
                    Text("\(state.setNumber)/\(state.totalSets)")
                }
            } minimal: {
                if resting, let end = state.restEndsAt {
                    Text(timerInterval: Date.now...end, countsDown: true)
                        .monospacedDigit()
                        .frame(maxWidth: 36)
                } else {
                    Image(systemName: "figure.strengthtraining.traditional")
                }
            }
        }
    }
}

private struct LockScreenView: View {
    let attributes: WorkoutActivityAttributes
    let state: WorkoutActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(attributes.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(state.exerciseName.isEmpty ? "Workout in progress" : state.exerciseName)
                    .font(.headline)
                    .lineLimit(1)
                if !state.setSummary.isEmpty {
                    Text(state.setSummary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            restView
        }
        .padding()
    }

    @ViewBuilder
    private var restView: some View {
        if let end = state.restEndsAt, !isStale, end > .now {
            VStack(alignment: .trailing, spacing: 2) {
                Text("Rest")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(timerInterval: Date.now...end, countsDown: true)
                    .font(.title.monospacedDigit().bold())
                    .foregroundStyle(.blue)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 110)
            }
        } else if state.restEndsAt != nil {
            Text("Rest's over")
                .font(.headline)
                .foregroundStyle(.green)
        } else if let end = state.exerciseTimerEndsAt, end > .now {
            Text(timerInterval: Date.now...end, countsDown: true)
                .font(.title.monospacedDigit().bold())
                .foregroundStyle(.orange)
                .frame(maxWidth: 110)
        }
    }
}
