import SwiftUI

struct WatchHomeView: View {
    var connectivity: WatchConnectivityManager
    var workoutManager: WatchWorkoutManager
    var repCountingManager: RepCountingManager
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.scenePhase) private var scenePhase
    /// Reps to log with Done; the Digital Crown adjusts it from the target.
    @State private var repsToLog: Double = 0
    @FocusState private var repsFocused: Bool

    var body: some View {
        Group {
            if workoutManager.workoutActive {
                workoutView
            } else {
                waitingView
            }
        }
        .overlay {
            if repCountingManager.calibrationPhase != .idle {
                calibrationOverlay
            }
        }
        .opacity(isLuminanceReduced ? 0.6 : 1.0)
        .task {
            await workoutManager.requestHRAuthorization()
        }
        .onChange(of: scenePhase) { _, phase in
            // Coming back to the foreground: catch up with the phone.
            if phase == .active { connectivity.requestState() }
        }
    }

    // MARK: - Calibration Overlay

    private var calibrationOverlay: some View {
        ZStack {
            Color.black.opacity(0.9)
            VStack(spacing: 12) {
                switch repCountingManager.calibrationPhase {
                case .idle:
                    EmptyView()
                case .countdown(let n):
                    Text("\(n)")
                        .font(.system(size: 60, weight: .bold, design: .rounded))
                        .foregroundStyle(.yellow)
                    Text("Get ready...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .recording:
                    Image(systemName: "waveform")
                        .font(.title)
                        .foregroundStyle(.green)
                    Text("Do 3 reps now")
                        .font(.headline)
                        .foregroundStyle(.green)
                    Text("at normal pace")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button {
                        repCountingManager.finishCalibration()
                    } label: {
                        Text("Done")
                            .font(.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                case .sending:
                    ProgressView()
                    Text("Sending data...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - Waiting

    private var waitingView: some View {
        VStack(spacing: 12) {
            Image(systemName: "dumbbell.fill")
                .font(.system(size: 36))
                .foregroundStyle(.blue)

            Text("531")
                .font(.headline)

            if connectivity.phoneWorkoutAvailable {
                Text("Workout in progress on iPhone")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Resume") {
                    connectivity.resumePhoneWorkout()
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
            } else if connectivity.isPhoneReachable {
                Text("Connected")
                    .font(.caption2)
                    .foregroundStyle(.green)
            } else {
                Text("Waiting for phone…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Text(BuildInfo.display)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("watch-build")
        }
    }

    // MARK: - Workout

    private var workoutView: some View {
        TabView {
            // Tab 1: Current set info + timer
            mainTab
            // Tab 2: Heart rate
            heartRateTab
            // Tab 3: End workout
            endWorkoutTab
        }
        .tabViewStyle(.verticalPage)
    }

    private var mainTab: some View {
        VStack(spacing: 6) {
            if workoutManager.timerRunning {
                timerView
            } else if !workoutManager.currentExercise.isEmpty {
                currentSetView
            } else {
                // No exercise context yet — show HR prominently
                if workoutManager.currentHR > 0 {
                    VStack(spacing: 4) {
                        Text("Workout Active")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Image(systemName: "heart.fill")
                                .foregroundStyle(.red)
                            Text("\(Int(workoutManager.currentHR))")
                                .font(.title)
                                .fontWeight(.bold)
                                .monospacedDigit()
                            Text("BPM")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("Workout Active")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Current Set

    private var adjustedReps: Int { Int(repsToLog.rounded()) }

    /// Reps for this set. Turn the Digital Crown to log what you actually did
    /// before tapping Done (starts at the target, or the counted reps).
    private var repsAdjuster: some View {
        let target = workoutManager.currentTargetReps
        let changed = adjustedReps != target
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("\(adjustedReps)\(workoutManager.currentIsAMRAP && !changed ? "+" : "") reps")
                    .font(.title3)
                    .fontWeight(.bold)
                    .foregroundStyle(changed ? .yellow : .primary)
                    .monospacedDigit()
                if repsToLog > 0 {
                    Image(systemName: "digitalcrown.arrow.counterclockwise")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if changed {
                Text("target \(target)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .focusable()
        .focused($repsFocused)
        .digitalCrownRotation($repsToLog, from: 1, through: 100, by: 1, sensitivity: .low,
                              isContinuous: false, isHapticFeedbackEnabled: true)
        .onAppear { resetReps() }
        .onChange(of: workoutManager.currentSetID) { resetReps() }
        .onChange(of: workoutManager.currentTargetReps) { resetReps() }
        .onChange(of: repCountingManager.repCount) { _, count in
            // Counted reps fill it in; the crown can still correct them.
            if repCountingManager.isActive, count > 0 { repsToLog = Double(count) }
        }
        .accessibilityLabel("\(adjustedReps) reps")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: repsToLog += 1
            case .decrement: repsToLog = max(repsToLog - 1, 0)
            @unknown default: break
            }
        }
    }

    private func resetReps() {
        repsToLog = Double(workoutManager.currentTargetReps)
        repsFocused = true
    }

    private var currentSetView: some View {
        VStack(spacing: 6) {
            Text(workoutManager.currentExercise)
                .font(.caption)
                .fontWeight(.semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            if workoutManager.currentWeight > 0 {
                Text("\(workoutManager.formattedWeight) lbs")
                    .font(.title2)
                    .fontWeight(.bold)
            }

            if workoutManager.exerciseTimerRunning, let end = workoutManager.exerciseTimerEndsAt {
                // Drawn by the system, so it keeps counting in always-on mode
                // without waking the app.
                Text(timerInterval: Date.now...max(end, .now), countsDown: true)
                    .font(.title)
                    .fontWeight(.bold)
                    .foregroundStyle(.orange)
                    .monospacedDigit()
            } else if workoutManager.currentIsTimed {
                Text("\(workoutManager.currentTargetReps) sec")
                    .font(.body)
                    .fontWeight(.medium)
            } else {
                repsAdjuster
            }

            // Progress
            if workoutManager.currentTotalSets > 0 {
                Text("Set \(workoutManager.currentSetNumber) of \(workoutManager.currentTotalSets)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // Action buttons
            HStack(spacing: 12) {
                // Start rep counting (only if enabled and not already active)
                if connectivity.repCountingEnabled && !workoutManager.currentIsTimed && !repCountingManager.isActive {
                    Button {
                        connectivity.startRepCounting()
                    } label: {
                        Label("Start", systemImage: "figure.strengthtraining.traditional")
                            .font(.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                }

                // Complete set button
                Button {
                    connectivity.sendCompleteSet(reps: workoutManager.currentIsTimed ? nil : adjustedReps)
                } label: {
                    Label("Done", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                // Double tap (pinch) logs the set: one-handed with a dumbbell.
                .handGestureShortcut(.primaryAction)
            }

            // Inline HR
            if workoutManager.currentHR > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "heart.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                    Text("\(Int(workoutManager.currentHR))")
                        .font(.caption)
                        .monospacedDigit()
                }
                .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Timer

    private var timerView: some View {
        VStack(spacing: 4) {
            // Exercise context above timer
            if !workoutManager.currentExercise.isEmpty {
                Text(workoutManager.currentExercise)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            ZStack {
                Circle()
                    .stroke(Color.gray.opacity(0.3), lineWidth: 5)
                // Once a second normally, once a minute in always-on mode.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Circle()
                        .trim(from: 0, to: workoutManager.timerProgress(at: context.date))
                        .stroke(
                            workoutManager.recovered ? Color.green : Color.blue,
                            style: StrokeStyle(lineWidth: 5, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                }

                VStack(spacing: 1) {
                    Text(timerInterval: Date.now...max(workoutManager.restEndsAt ?? .now, .now), countsDown: true)
                        .font(.title3)
                        .fontWeight(.bold)
                        .monospacedDigit()
                        .foregroundStyle(workoutManager.recovered ? .green : .primary)

                    if workoutManager.recovered {
                        Text("Recovered")
                            .font(.system(size: 10))
                            .foregroundStyle(.green)
                    } else if let target = workoutManager.recoveryTargetHR {
                        Text("→ \(target) BPM")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }

                    // Show current HR inside ring
                    if workoutManager.currentHR > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 8))
                                .foregroundStyle(.red)
                            Text("\(Int(workoutManager.currentHR))")
                                .font(.caption2)
                                .monospacedDigit()
                        }
                    }
                }
            }
            .frame(width: 110, height: 110)

            HStack(spacing: 12) {
                // Stop timer
                Button {
                    connectivity.sendStopTimer()
                    workoutManager.stopTimer()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)

                // Progress
                if workoutManager.currentTotalSets > 0 {
                    Text("Set \(workoutManager.setsCompleted)/\(workoutManager.currentTotalSets)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Heart Rate Tab

    private var heartRateTab: some View {
        VStack(spacing: 8) {
            Image(systemName: "heart.fill")
                .font(.title)
                .foregroundStyle(.red)

            if workoutManager.currentHR > 0 {
                Text("\(Int(workoutManager.currentHR))")
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("BPM")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("--")
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                Text("No HR data")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let target = workoutManager.recoveryTargetHR {
                Divider()
                Text("Recovery: \(target) BPM")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - End Workout

    private var endWorkoutTab: some View {
        VStack(spacing: 12) {
            Text("End Workout?")
                .font(.headline)

            Button(role: .destructive) {
                connectivity.endWorkoutFromWatch()
            } label: {
                Label("End", systemImage: "xmark.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
