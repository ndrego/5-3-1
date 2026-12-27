import SwiftUI
import SwiftData
import UIKit

struct TemplateWorkoutView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var settings: [UserSettings]

    let template: WorkoutTemplate
    let cycle: Cycle?
    let week: Int
    var recoverySnapshot: WorkoutSnapshot? = nil

    @State private var exerciseStates: [ExerciseState] = []
    @State private var workoutStartTime: Date?
    @State private var workoutStarted = false
    @State private var notes = ""
    @State private var restTimer = RestTimerState()
    @State private var initialized = false
    @State private var isReordering = false
    @State private var showingSaveTemplateSheet = false
    @State private var templateChanges = TemplateChanges()
    @State private var supersetSource: SupersetSource?
    @State private var heartRateManager = HeartRateManager()
    private var phoneConnectivity: PhoneConnectivityManager { .shared }
    @State private var showPlatesForSet: Set<UUID> = []
    @State private var showRepTuning = false
    @State private var selectedExerciseForDetail: String?
    @State private var showDiscardConfirmation = false
    @State private var showRemoveExerciseConfirmation = false
    @State private var exerciseToRemoveIndex: Int?
    @State private var detectedRepCounts: [UUID: Int] = [:]
    /// The exercise being worked on right now (last set completed or edited).
    /// The watch shows its next set, so doing exercises out of order (machine
    /// taken) doesn't leave the watch pointing at the skipped one.
    @State private var focusExerciseID: UUID?
    @State private var activeTimerSetID: UUID?
    @State private var timerSecondsRemaining: Int = 0
    @State private var exerciseTimerTask: Task<Void, Never>?

    private var userSettings: UserSettings? { settings.first }
    private var roundTo: Double { userSettings?.roundTo ?? 5.0 }
    private var barWeight: Double { userSettings?.barWeight ?? 45.0 }
    private var plates: [Double] { userSettings?.availablePlates ?? [45, 35, 25, 10, 5, 2.5] }

    var body: some View {
        workoutListView
            #if DEBUG
            // UI tests can't see the watch: expose which exercise the phone is
            // telling it to show.
            .overlay(alignment: .topLeading) {
                if ProcessInfo.processInfo.arguments.contains("-UITests") {
                    Text(phoneConnectivity.watchState?.exerciseName ?? "")
                        .font(.system(size: 1))
                        .opacity(0.02)
                        .accessibilityIdentifier("watch-current-exercise")
                }
            }
            #endif
            .onAppear {
                if workoutStarted {
                    UIApplication.shared.isIdleTimerDisabled = true
                }
                // Sync timer sound from settings
                if let soundName = userSettings?.timerSound,
                   let sound = TimerSound(rawValue: soundName) {
                    restTimer.selectedSound = sound
                }
                guard !initialized else { return }
                initialized = true
                if let snapshot = recoverySnapshot {
                    restoreFromSnapshot(snapshot)
                } else {
                    initializeExercises()
                }
            }
            .task {
                WorkoutLiveActivity.title = template.name
                // UI tests can't answer the Health or notification permission prompts.
                if !ProcessInfo.processInfo.arguments.contains("-UITests") {
                    if heartRateManager.isAvailable {
                        await heartRateManager.requestAuthorization()
                    }
                    await RestEndNotification.requestAuthorization()
                }
                #if DEBUG && targetEnvironment(simulator)
                heartRateManager.isSimulating = true
                heartRateManager.startMonitoring()
                #else
                if heartRateManager.isAuthorized {
                    heartRateManager.startMonitoring()
                }
                #endif
                heartRateManager.markSetStart()
            }
            .onChange(of: phoneConnectivity.watchHeartRateUpdateCount) {
                let bpm = phoneConnectivity.watchHeartRate
                if bpm > 0 { heartRateManager.recordBPM(bpm) }
            }
            .onChange(of: phoneConnectivity.isWatchReachable) { _, reachable in
                if reachable && workoutStarted {
                    phoneConnectivity.sendWorkoutStarted()
                    sendWatchContext()
                }
            }
            .onChange(of: restTimer.isRunning) { _, isRunning in
                if !isRunning {
                    if restTimer.completedNaturally {
                        restTimer.completedNaturally = false
                        phoneConnectivity.sendTimerCompleted()
                    } else {
                        phoneConnectivity.sendTimerStopped()
                    }
                    heartRateManager.ensureSetTracking()
                }
            }
            .onChange(of: phoneConnectivity.watchRequestedStopTimer) {
                guard phoneConnectivity.watchRequestedStopTimer else { return }
                phoneConnectivity.watchRequestedStopTimer = false
                restTimer.stop()
            }
            .onChange(of: phoneConnectivity.watchRequestedCompleteSet) {
                guard let request = phoneConnectivity.watchRequestedCompleteSet else { return }
                phoneConnectivity.watchRequestedCompleteSet = nil
                completeSetFromWatch(request)
            }
            .onChange(of: phoneConnectivity.watchReportedRepCount) {
                guard let count = phoneConnectivity.watchReportedRepCount else { return }
                phoneConnectivity.watchReportedRepCount = nil
                updateCurrentSetReps(count)
            }
            .onDisappear {
                exerciseTimerTask?.cancel()
                exerciseTimerTask = nil
                heartRateManager.stopMonitoring()
                UIApplication.shared.isIdleTimerDisabled = false
            }
            .sheet(isPresented: Binding(
                get: { selectedExerciseForDetail != nil },
                set: { if !$0 { selectedExerciseForDetail = nil } }
            )) {
                if let name = selectedExerciseForDetail {
                    NavigationStack {
                        ExerciseDetailView(exerciseName: name)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Done") { selectedExerciseForDetail = nil }
                                }
                            }
                    }
                }
            }
            .sheet(isPresented: $showRepTuning) {
                RepCountingTuningView { sensitivity, tempo in
                    phoneConnectivity.sendRepTuning(sensitivity: sensitivity, tempo: tempo)
                }
            }
            .sheet(item: $supersetSource) { source in
                supersetPickerSheet(sourceIndex: source.index)
                    .presentationDetents([.medium])
            }
            .sheet(isPresented: $showingSaveTemplateSheet) {
                SaveTemplateChangesView(
                    changes: templateChanges,
                    onSave: { selections in
                        applyTemplateChanges(selections)
                        dismiss()
                    },
                    onSkip: {
                        dismiss()
                    }
                )
                .presentationDetents([.medium])
            }
    }

    private var workoutListView: some View {
        List {
            listContent
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom) {
            if workoutStarted {
                WorkoutBottomBar(
                    restTimer: restTimer,
                    heartRateManager: heartRateManager,
                    workoutStartTime: $workoutStartTime
                )
            }
        }
        .environment(\.editMode, isReordering ? .constant(.active) : .constant(.inactive))
        .navigationTitle(template.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(workoutStarted)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
        .confirmationDialog("Workout in Progress", isPresented: $showDiscardConfirmation) {
            Button("Discard Workout", role: .destructive) {
                exerciseTimerTask?.cancel()
                exerciseTimerTask = nil
                ActiveWorkoutStore.delete()
                UIApplication.shared.isIdleTimerDisabled = false
                phoneConnectivity.sendWorkoutFinished()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You have a workout in progress. Are you sure you want to leave? Your progress will be lost.")
        }
        .confirmationDialog("Remove Exercise", isPresented: $showRemoveExerciseConfirmation) {
            Button("Remove", role: .destructive) {
                if let idx = exerciseToRemoveIndex, idx < exerciseStates.count {
                    _ = withAnimation {
                        exerciseStates.remove(at: idx)
                    }
                }
                exerciseToRemoveIndex = nil
            }
            Button("Cancel", role: .cancel) {
                exerciseToRemoveIndex = nil
            }
        } message: {
            if let idx = exerciseToRemoveIndex, idx < exerciseStates.count {
                Text("Remove \(exerciseStates[idx].exerciseName) from this workout?")
            }
        }
        .toolbar {
            if workoutStarted {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showDiscardConfirmation = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .fontWeight(.semibold)
                                .font(.callout)
                            Text("Back")
                        }
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    if workoutStarted && (userSettings?.repCountingEnabled ?? false) {
                        Button {
                            showRepTuning = true
                        } label: {
                            Image(systemName: "waveform.badge.magnifyingglass")
                        }
                    }
                    Button(isReordering ? "Done" : "Reorder") {
                        withAnimation {
                            isReordering.toggle()
                        }
                    }
                }
            }
        }
    }

    // MARK: - List Content

    @ViewBuilder
    private var listContent: some View {
        if isReordering {
            Section("Drag to Reorder") {
                ForEach($exerciseStates) { $state in
                    HStack {
                        if state.supersetGroup != nil {
                            Image(systemName: "link")
                                .font(.caption2)
                                .foregroundStyle(.purple)
                            Text("\(supersetLabel(offset: supersetGroupOffset(for: state)))")
                                .font(.caption)
                                .fontWeight(.bold)
                                .foregroundStyle(.purple)
                        }
                        VStack(alignment: .leading) {
                            Text(state.exerciseName)
                                .font(.body)
                                .fontWeight(.medium)
                            if state.isMainLift {
                                Text("5/3/1")
                                    .font(.caption2)
                                    .foregroundStyle(.blue)
                            }
                        }
                        Spacer()
                    }
                }
                .onMove { from, to in
                    exerciseStates.move(fromOffsets: from, toOffset: to)
                }
            }
        } else {
            Section {
                header
                    .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)

            // Hidden element for UI test verification
            Text("")
                .frame(height: 0)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("exercise-count-\(exerciseStates.count)")
                .accessibilityHidden(false)

            if !workoutStarted {
                Section {
                    Button {
                        workoutStartTime = .now
                        workoutStarted = true
                        UIApplication.shared.isIdleTimerDisabled = true
                        phoneConnectivity.sendWorkoutStarted()
                        heartRateManager.markSetStart()
                        let repEnabled = userSettings?.repCountingEnabled ?? false
                        phoneConnectivity.sendRepCountingEnabled(repEnabled)
                        if repEnabled {
                            phoneConnectivity.sendRepTuning(
                                sensitivity: userSettings?.repSensitivity ?? [:],
                                tempo: userSettings?.repTempo ?? [:]
                            )
                        }
                        sendWatchContext()
                    } label: {
                        Label("Start Workout", systemImage: "play.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .listRowBackground(Color.clear)
                }
            }

            ForEach(exerciseSectionGroups, id: \.id) { group in
                if group.indices.count > 1 {
                    supersetSection(for: group)
                        .accessibilityIdentifier("superset-group-\(group.supersetGroup ?? 0)")
                } else if let idx = group.indices.first {
                    exerciseSection(for: exerciseBinding(at: idx), index: idx)
                        .accessibilityIdentifier("exercise-section-\(idx)")
                }
            }

            Section("Notes") {
                TextField("Workout notes...", text: $notes, axis: .vertical)
                    .lineLimit(3...6)
            }

            if workoutStarted {
                Section {
                    Button {
                        saveWorkout()
                    } label: {
                        Label("Finish Workout", systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .listRowBackground(Color.clear)

                    Button(role: .destructive) {
                        showDiscardConfirmation = true
                    } label: {
                        Label("Cancel Workout", systemImage: "xmark.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 4) {
            if template.mainLifts.isEmpty {
                // No 5/3/1 lifts: the cycle/week has no bearing on this workout.
                if exerciseStates.contains(where: { $0.repRange != nil }) {
                    Text("Rep ranges")
                        .font(.title2)
                        .fontWeight(.bold)
                    Text("Add reps each session; add weight once every set hits the top")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            } else if let cycle {
                Text("Cycle \(cycle.number) — Week \(week)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(ProgramEngine.weekLabel(week))
                    .font(.title2)
                    .fontWeight(.bold)
                Text(cycle.programVariant.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Week \(week)")
                    .font(.title2)
                    .fontWeight(.bold)
            }
        }
    }

    // MARK: - Section Grouping

    /// Groups exercises into superset groups or standalone entries.
    private var exerciseSectionGroups: [ExerciseSectionGroup] {
        var groups: [ExerciseSectionGroup] = []
        var usedIndices = Set<Int>()

        for (index, state) in exerciseStates.enumerated() {
            guard !usedIndices.contains(index) else { continue }

            if let group = state.supersetGroup {
                // Collect all exercises in this superset group
                let indices = exerciseStates.indices.filter {
                    exerciseStates[$0].supersetGroup == group && !usedIndices.contains($0)
                }
                for i in indices { usedIndices.insert(i) }
                groups.append(ExerciseSectionGroup(indices: indices, supersetGroup: group, anchorID: nil))
            } else {
                usedIndices.insert(index)
                groups.append(ExerciseSectionGroup(indices: [index], supersetGroup: nil, anchorID: exerciseStates[index].id))
            }
        }
        return groups
    }

    private var nextSupersetGroupNumber: Int {
        let existing = exerciseStates.compactMap { $0.supersetGroup }
        return (existing.max() ?? 0) + 1
    }

    // MARK: - Exercise Section (standalone)

    private func exerciseSection(for exerciseState: Binding<ExerciseState>, index: Int) -> some View {
        let state = exerciseState.wrappedValue
        return Section {
            if state.isMainLift {
                mainLiftRows(for: exerciseState)
            } else {
                accessoryRows(for: exerciseState)
            }

            // Action row: Add Set | Superset | Remove
            HStack(spacing: 16) {
                Button {
                    addSet(for: exerciseState)
                } label: {
                    Label("Add Set", systemImage: "plus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("add-set-\(index)")

                Spacer()

                Button {
                    supersetSource = SupersetSource(index: index)
                } label: {
                    Label("Superset", systemImage: "link")
                        .foregroundStyle(.purple)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("superset-btn-\(index)")

                if !state.isMainLift {
                    Button {
                        exerciseToRemoveIndex = index
                        showRemoveExerciseConfirmation = true
                    } label: {
                        Label("Remove", systemImage: "trash")
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("remove-exercise-\(index)")
                }
            }
            .font(.caption)
        } header: {
            exerciseSectionHeader(for: exerciseBinding(at: index))
        }
    }

    private func addSet(for exerciseState: Binding<ExerciseState>) {
        let state = exerciseState.wrappedValue
        if state.isMainLift {
            let lastSet = state.sets.last
            let newSet = CompletedSet(
                weight: lastSet?.weight ?? 0,
                targetReps: lastSet?.targetReps ?? 1,
                isAMRAP: false,
                setType: lastSet?.setType ?? .main
            )
            exerciseState.wrappedValue.sets.append(newSet)
        } else {
            let prevSet = state.previousSets.count > state.sets.count
                ? state.previousSets[state.sets.count]
                : state.sets.last
            let defaultTarget = state.isTimed ? 30 : 10
            let newSet = CompletedSet(
                weight: state.isTimed ? 0 : (prevSet?.weight ?? 0),
                targetReps: prevSet?.actualReps ?? defaultTarget,
                setType: .accessory
            )
            exerciseState.wrappedValue.sets.append(newSet)
        }
    }

    // MARK: - Superset Section (interleaved)

    /// Build the list of (exerciseIndex, setIndex) pairs for each round in a superset,
    /// handling sub-groups that alternate across rounds.
    private func supersetRounds(for group: ExerciseSectionGroup) -> [[SupersetEntry]] {
        let states = group.indices.map { exerciseStates[$0] }
        let hasSubGroups = states.contains { $0.supersetSubGroup != nil }

        if !hasSubGroups {
            // Standard: all exercises every round
            let maxSets = states.map { $0.sets.count }.max() ?? 0
            return (0..<maxSets).map { setIndex in
                group.indices.compactMap { idx in
                    let state = exerciseStates[idx]
                    guard setIndex < state.sets.count else { return nil }
                    return SupersetEntry(exerciseIndex: idx, setIndex: setIndex, setID: state.sets[setIndex].id)
                }
            }
        }

        // Sub-group mode: exercises with nil sub-group appear every round,
        // numbered sub-groups alternate
        let everyRound = group.indices.filter { exerciseStates[$0].supersetSubGroup == nil }
        let subGroupKeys = Array(Set(group.indices.compactMap { exerciseStates[$0].supersetSubGroup })).sorted()
        guard !subGroupKeys.isEmpty else {
            // All nil sub-groups — fall back to standard
            let maxSets = states.map { $0.sets.count }.max() ?? 0
            return (0..<maxSets).map { setIndex in
                group.indices.compactMap { idx in
                    guard setIndex < exerciseStates[idx].sets.count else { return nil }
                    return SupersetEntry(exerciseIndex: idx, setIndex: setIndex, setID: exerciseStates[idx].sets[setIndex].id)
                }
            }
        }

        let maxSets = states.map { $0.sets.count }.max() ?? 0
        var setCounters: [Int: Int] = [:] // exerciseIndex -> next set index
        for idx in group.indices { setCounters[idx] = 0 }

        var rounds: [[SupersetEntry]] = []
        for round in 0..<maxSets {
            let activeKey = subGroupKeys[round % subGroupKeys.count]
            let activeIndices = group.indices.filter { exerciseStates[$0].supersetSubGroup == activeKey }
            let roundIndices = (everyRound + activeIndices).sorted()

            var roundEntries: [SupersetEntry] = []
            for idx in roundIndices {
                let setIdx = setCounters[idx] ?? 0
                guard setIdx < exerciseStates[idx].sets.count else { continue }
                roundEntries.append(SupersetEntry(exerciseIndex: idx, setIndex: setIdx, setID: exerciseStates[idx].sets[setIdx].id))
                setCounters[idx] = setIdx + 1
            }
            if !roundEntries.isEmpty {
                rounds.append(roundEntries)
            }
        }
        return rounds
    }

    @ViewBuilder
    private func supersetSection(for group: ExerciseSectionGroup) -> some View {
        let states = group.indices.map { exerciseStates[$0] }
        let names = states.map { $0.exerciseName }.joined(separator: " + ")
        let rounds = supersetRounds(for: group)

        Section {
            ForEach(Array(rounds.enumerated()), id: \.offset) { roundIdx, entries in
                ForEach(Array(entries.enumerated()), id: \.element.setID) { entryIdx, entry in
                    let state = exerciseStates[entry.exerciseIndex]
                    let labelOffset = group.indices.firstIndex(of: entry.exerciseIndex) ?? 0
                    supersetRow(
                        exerciseIndex: entry.exerciseIndex,
                        setIndex: entry.setIndex,
                        label: supersetLabel(offset: labelOffset),
                        state: state,
                        isLastInRound: entryIdx == entries.count - 1
                    )
                    .swipeActions(edge: .trailing) {
                        if exerciseStates[entry.exerciseIndex].sets.count > 1 {
                            Button(role: .destructive) {
                                exerciseBinding(at: entry.exerciseIndex).removeSet(id: entry.setID)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }

            HStack {
                // Add exercise to this superset
                Button {
                    if let first = group.indices.first {
                        supersetSource = SupersetSource(index: first)
                    }
                } label: {
                    Label("Add to superset", systemImage: "plus.circle")
                        .font(.caption)
                        .foregroundStyle(.purple)
                }

                Spacer()

                // Unlink button
                Button {
                    for idx in group.indices {
                        exerciseStates[idx].supersetGroup = nil
                    }
                } label: {
                    Label("Unlink", systemImage: "link.badge.plus")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                .accessibilityIdentifier("unlink-superset-\(group.supersetGroup ?? 0)")
            }
        } header: {
            HStack {
                Image(systemName: "link")
                    .font(.caption2)
                    .foregroundStyle(.purple)
                Text(names)

                Spacer()
                if let sparkState = states.first(where: { $0.recentWeights.count >= 2 }) {
                    LiftSparklineView(dataPoints: sparkState.recentWeights)
                }
            }
        }
    }

    private func supersetGroupOffset(for state: ExerciseState) -> Int {
        guard let group = state.supersetGroup,
              let stateIdx = exerciseStates.firstIndex(where: { $0.id == state.id }) else { return 0 }
        let groupIndices = exerciseStates.indices.filter { exerciseStates[$0].supersetGroup == group }
        return groupIndices.firstIndex(of: stateIdx) ?? 0
    }

    private func supersetLabel(offset: Int) -> String {
        let letters = "ABCDEFGH"
        guard offset < letters.count else { return "\(offset + 1)" }
        return String(letters[letters.index(letters.startIndex, offsetBy: offset)])
    }

    private func supersetRow(exerciseIndex: Int, setIndex: Int, label: String, state: ExerciseState, isLastInRound: Bool) -> some View {
        let set = exerciseStates[exerciseIndex].sets[setIndex]
        let setID = set.id
        let setBinding = exerciseBinding(at: exerciseIndex).setBinding(id: setID, fallback: set)
        return SupersetRowView(
            setBinding: setBinding,
            label: "\(label)\(setIndex + 1)",
            exerciseName: state.exerciseName,
            isMainLift: state.isMainLift,
            isAMRAP: exerciseStates[exerciseIndex].sets[setIndex].isAMRAP,
            isTimed: state.isTimed,
            isLastInRound: isLastInRound,
            restOptions: Self.restOptions,
            restLabel: restLabel,
            onComplete: {
                // Re-resolve by ID: indices captured at render time may be stale.
                guard let (i, j) = locateSet(id: setID) else { return }
                workingOn(setID: setID)
                if isLastInRound {
                    startRest(setRestSeconds: exerciseStates[i].sets[j].restSeconds, setType: state.isMainLift ? .main : .accessory)
                }
                sendNextInRound(afterExerciseIndex: i, setIndex: j)
            },
            onUnmark: {
                sendWatchContext()
            },
            isTimerActive: activeTimerSetID == setID,
            timerSecondsRemaining: activeTimerSetID == setID ? timerSecondsRemaining : 0,
            onStartTimer: {
                startExerciseTimer(set: setBinding)
            },
            onStopTimer: {
                stopExerciseTimer()
            }
        )
        .onChange(of: setBinding.wrappedValue.weight) { workingOn(setID: setID, resync: true) }
        .onChange(of: setBinding.wrappedValue.targetReps) { workingOn(setID: setID, resync: true) }
    }

    // MARK: - Exercise Section Header

    private static let restOptions = [0, 30, 60, 90, 120, 180, 240, 300]

    private func exerciseSectionHeader(for exerciseState: Binding<ExerciseState>) -> some View {
        let state = exerciseState.wrappedValue
        return HStack {
            Button(state.exerciseName) {
                selectedExerciseForDetail = state.exerciseName
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("exercise-name-\(state.exerciseName)")
            .accessibilityValue("sets:\(state.sets.count)")
            if state.isMainLift {
                Text("5/3/1")
                    .font(.caption2)
                    .fontWeight(.bold)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.blue)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
            if state.supersetGroup != nil {
                Image(systemName: "link")
                    .font(.caption2)
                    .foregroundStyle(.purple)
            }
            if let range = state.repRange {
                Text("\(range.lowerBound)–\(range.upperBound)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Rep range \(range.lowerBound) to \(range.upperBound)")
            }
            if let increase = state.weightIncrease {
                Label("+\(increase.formatted()) lbs", systemImage: "arrow.up")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundStyle(.green)
                    .labelStyle(.titleAndIcon)
                    .accessibilityIdentifier("weight-increase-\(state.exerciseName)")
            }

            Spacer()
            if let lift = state.lift, let cycle {
                let tm = cycle.trainingMax(for: lift)
                let tmPct = userSettings?.tmPercentage(for: lift) ?? 0.9
                let e1rm = tm / tmPct
                VStack(alignment: .trailing, spacing: 0) {
                    Text("E1RM \(Int(e1rm))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("TM \(Int(tm))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if state.recentWeights.count >= 2 {
                LiftSparklineView(dataPoints: state.recentWeights)
            } else if let previousSummary = state.previousBestSummary {
                Text("Prev: \(previousSummary)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func setRestPicker(for set: Binding<CompletedSet>, setType: SetType) -> some View {
        let currentRest = set.wrappedValue.restSeconds
        let defaultSecs = defaultRestSeconds(for: setType)
        return Menu {
            Button {
                set.wrappedValue.restSeconds = nil
            } label: {
                HStack {
                    Text("Default (\(restLabel(defaultSecs)))")
                    if currentRest == nil { Image(systemName: "checkmark") }
                }
            }
            ForEach(Self.restOptions.filter { $0 > 0 }, id: \.self) { secs in
                Button {
                    set.wrappedValue.restSeconds = secs
                } label: {
                    HStack {
                        Text(restLabel(secs))
                        if currentRest == secs { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            Image(systemName: currentRest != nil ? "timer.circle.fill" : "timer")
                .font(.caption)
                .foregroundStyle(currentRest != nil ? Color.blue : Color.gray)
                .frame(width: 28, height: 28)
        }
    }

    private func restLabel(_ seconds: Int) -> String {
        if seconds >= 60 {
            let min = seconds / 60
            let sec = seconds % 60
            return sec > 0 ? "\(min)m\(sec)s" : "\(min)m"
        }
        return "\(seconds)s"
    }

    // MARK: - Superset Picker

    private func supersetPickerCandidates(sourceIndex: Int) -> (standalone: [Int], groupReps: [(index: Int, group: Int, names: String)]) {
        let sourceGroup = exerciseStates[sourceIndex].supersetGroup
        let candidates = exerciseStates.indices.filter { $0 != sourceIndex }

        let standalone = candidates.filter { exerciseStates[$0].supersetGroup == nil }

        var seenGroups = Set<Int>()
        var groupReps: [(index: Int, group: Int, names: String)] = []
        for idx in candidates {
            guard let g = exerciseStates[idx].supersetGroup, g != sourceGroup else { continue }
            guard seenGroups.insert(g).inserted else { continue }
            let names = exerciseStates.filter { $0.supersetGroup == g }.map(\.exerciseName).joined(separator: " + ")
            groupReps.append((index: idx, group: g, names: names))
        }
        return (standalone, groupReps)
    }

    private func supersetPickerSheet(sourceIndex: Int) -> some View {
        let (standalone, groupReps) = supersetPickerCandidates(sourceIndex: sourceIndex)

        return NavigationStack {
            List {
                if !groupReps.isEmpty {
                    Section("Add to Existing Superset") {
                        ForEach(groupReps, id: \.group) { rep in
                            Button {
                                linkSuperset(sourceIndex: sourceIndex, targetIndex: rep.index)
                                supersetSource = nil
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rep.names)
                                        .font(.subheadline)
                                }
                            }
                        }
                    }
                }

                Section(groupReps.isEmpty ? "Superset With" : "Create New Superset") {
                    ForEach(standalone, id: \.self) { index in
                        Button {
                            linkSuperset(sourceIndex: sourceIndex, targetIndex: index)
                            supersetSource = nil
                        } label: {
                            Text(exerciseStates[index].exerciseName)
                        }
                    }
                }
            }
            .navigationTitle("Superset With")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { supersetSource = nil }
                }
            }
        }
    }

    private func linkSuperset(sourceIndex: Int, targetIndex: Int) {
        let existingGroup = exerciseStates[targetIndex].supersetGroup
            ?? exerciseStates[sourceIndex].supersetGroup
        let group = existingGroup ?? nextSupersetGroupNumber

        exerciseStates[sourceIndex].supersetGroup = group
        exerciseStates[targetIndex].supersetGroup = group
    }

    // MARK: - Safe bindings
    //
    // Rows must not hold index-based bindings (`$exerciseStates[i].sets[j]`):
    // when a set or exercise is deleted, SwiftUI still evaluates the old row
    // during the removal animation (or a focused text field commits its value
    // on blur), and a stale index traps with "index out of range" or writes
    // into the wrong set. These bindings look the element up by ID instead.

    /// Binding to the exercise currently at `index`, tracked by its ID.
    private func exerciseBinding(at index: Int) -> Binding<ExerciseState> {
        let fallback = exerciseStates[index]
        let id = fallback.id
        return Binding(
            get: { exerciseStates.first(where: { $0.id == id }) ?? fallback },
            set: { newValue in
                if let i = exerciseStates.firstIndex(where: { $0.id == id }) {
                    exerciseStates[i] = newValue
                }
            }
        )
    }

    /// Current (exercise index, set index) of a set, if it still exists.
    private func locateSet(id: UUID) -> (Int, Int)? {
        for i in exerciseStates.indices {
            if let j = exerciseStates[i].sets.firstIndex(where: { $0.id == id }) {
                return (i, j)
            }
        }
        return nil
    }

    // MARK: - Main Lift Rows

    @ViewBuilder
    private func mainLiftRows(for exerciseState: Binding<ExerciseState>) -> some View {
        let state = exerciseState.wrappedValue
        ForEach(Array(state.sets.enumerated()), id: \.element.id) { index, set in
            mainSetRow(for: exerciseState.setBinding(id: set.id, fallback: set), setIndex: index, state: state)
                .swipeActions(edge: .trailing) {
                    if state.sets.count > 1 {
                        Button(role: .destructive) {
                            exerciseState.removeSet(id: set.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
        }

    }

    private func mainSetRow(for set: Binding<CompletedSet>, setIndex: Int, state: ExerciseState) -> some View {
        let planned = setIndex < state.plannedSets.count ? state.plannedSets[setIndex] : nil
        let plateResult = PlateCalculator.calculate(
            totalWeight: set.wrappedValue.weight,
            barWeight: barWeight,
            availablePlates: plates
        )
        return VStack(spacing: 4) {
            HStack {
                HStack(spacing: 4) {
                    WeightField(value: set.weight, font: .title3)
                        .accessibilityIdentifier("weight-\(set.wrappedValue.id)")
                        .onChange(of: set.wrappedValue.weight) { workingOn(setID: set.wrappedValue.id, resync: true) }
                    Text("lbs")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                if let p = planned {
                    HStack(spacing: 4) {
                        Text("\(Int(p.percentage * 100))% × \(p.reps)\(p.isAMRAP ? "+" : "")\(p.setType == .supplemental ? " \(p.setType.displayName)" : "")")
                            .font(.caption)
                            .foregroundStyle(p.setType == .warmup ? .tertiary : .secondary)
                        if p.setType == .warmup {
                            Text("W")
                                .font(.system(size: 9))
                                .fontWeight(.bold)
                                .foregroundStyle(.white)
                                .frame(width: 16, height: 16)
                                .background(.gray)
                                .clipShape(Circle())
                        }
                    }
                    .fixedSize()
                }

                Spacer()

                // Per-set rest picker
                setRestPicker(for: set, setType: state.sets.first?.setType ?? .main)

                // Rep input
                mainRepInput(for: set)
            }

            // Plate visual — tap to toggle
            if !plateResult.plates.isEmpty {
                if showPlatesForSet.contains(set.wrappedValue.id) {
                    PlateVisualView(plateResult: plateResult)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 4)
                        .onTapGesture { showPlatesForSet.remove(set.wrappedValue.id) }
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "circle.grid.2x1")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(plateResult.description)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 4)
                    .onTapGesture { showPlatesForSet.insert(set.wrappedValue.id) }
                }
            }

            // HR + RPE after set completion
            if set.wrappedValue.isComplete, let avgHR = set.wrappedValue.averageHR {
                HStack(spacing: 8) {
                    HStack(spacing: 3) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.red)
                        Text("\(Int(avgHR))")
                            .font(.caption2)
                            .monospacedDigit()
                    }
                    if let rpe = set.wrappedValue.estimatedRPE {
                        Text("RPE \(String(format: "%.1f", rpe))")
                            .font(.caption2)
                            .fontWeight(.medium)
                            .foregroundStyle(rpeColor(rpe))
                    }
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)
            }
        }
        .listRowBackground(
            ZStack(alignment: .top) {
                set.wrappedValue.isComplete ? Color.green.opacity(0.08) : Color.clear
                if set.wrappedValue.isAMRAP {
                    Rectangle()
                        .fill(Color.orange)
                        .frame(height: 3)
                }
            }
        )
    }

    private func mainRepInput(for set: Binding<CompletedSet>, triggerRest: Bool = true) -> some View {
        HStack(spacing: 8) {
            // Minus button — always decrements reps (floor 0)
            Button {
                let current = set.wrappedValue.isComplete ? set.wrappedValue.actualReps : set.wrappedValue.targetReps
                if current > 0 {
                    if set.wrappedValue.isComplete {
                        set.wrappedValue.actualReps = max(current - 1, 1)
                    } else {
                        set.wrappedValue.targetReps = max(current - 1, 1)
                    }
                }
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.borderless)

            // Reps display
            VStack(spacing: 2) {
                Text("\(set.wrappedValue.isComplete ? set.wrappedValue.actualReps : set.wrappedValue.targetReps)")
                    .font(.title2)
                    .fontWeight(.bold)
                    .monospacedDigit()
                    .frame(minWidth: 36)
                    .foregroundStyle(set.wrappedValue.isComplete ? .primary : .tertiary)

                if !set.wrappedValue.isComplete, let detected = detectedRepCounts[set.wrappedValue.id], detected > 0 {
                    Text("\(detected) detected")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            // Plus button — always increments reps
            Button {
                if set.wrappedValue.isComplete {
                    set.wrappedValue.actualReps += 1
                } else {
                    set.wrappedValue.targetReps += 1
                }
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.borderless)

            // Complete/undo button — separate toggle
            Button {
                if set.wrappedValue.isComplete {
                    // Undo completion
                    set.wrappedValue.actualReps = 0
                    sendWatchContext()
                } else {
                    // Mark complete: use detected reps, or current target
                    workingOn(setID: set.wrappedValue.id, resync: !triggerRest)
                    let detected = detectedRepCounts[set.wrappedValue.id]
                    set.wrappedValue.actualReps = detected ?? set.wrappedValue.targetReps
                    detectedRepCounts.removeValue(forKey: set.wrappedValue.id)
                    if triggerRest {
                        startRest(setRestSeconds: set.wrappedValue.restSeconds, setType: set.wrappedValue.setType)
                    }
                }
            } label: {
                Image(systemName: set.wrappedValue.isComplete ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.title2)
                    .foregroundStyle(set.wrappedValue.isComplete ? .green : Color.accentColor)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("complete-set-\(set.wrappedValue.id)")
        }
    }

    // MARK: - Accessory Rows

    @ViewBuilder
    private func accessoryRows(for exerciseState: Binding<ExerciseState>) -> some View {
        let state = exerciseState.wrappedValue
        ForEach(Array(state.sets.enumerated()), id: \.element.id) { index, set in
            let setBinding = exerciseState.setBinding(id: set.id, fallback: set)
            accessorySetRow(
                setLabel: set.setType == .warmup
                    ? "W"
                    : "\(state.sets[...index].filter { $0.setType != .warmup }.count)",
                set: setBinding,
                previousSet: index < state.previousSets.count ? state.previousSets[index] : nil,
                isBarbell: state.isBarbell,
                isTimed: state.isTimed
            )
            .onChange(of: setBinding.wrappedValue.weight) { workingOn(setID: set.id, resync: true) }
            .onChange(of: setBinding.wrappedValue.targetReps) { workingOn(setID: set.id, resync: true) }
            .onChange(of: setBinding.wrappedValue.actualReps) { oldVal, newVal in
                if oldVal == 0 && newVal > 0 {
                    workingOn(setID: set.id)
                    startRest(setRestSeconds: setBinding.wrappedValue.restSeconds, setType: .accessory)
                }
            }
            .swipeActions(edge: .trailing) {
                if state.sets.count > 1 {
                    Button(role: .destructive) {
                        exerciseState.removeSet(id: set.id)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }

    }

    private func accessorySetRow(setLabel: String, set: Binding<CompletedSet>, previousSet: CompletedSet?, isBarbell: Bool = false, isTimed: Bool = false) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 12) {
                Text(setLabel)
                    .font(.caption)
                    .fontWeight(.bold)
                    .foregroundStyle(.secondary)
                    .frame(width: 20)

                if !isTimed {
                    // Weight — pre-filled from previous, editable
                    WeightField(value: set.weight)
                        .accessibilityIdentifier("acc-weight-\(set.wrappedValue.id)")
                        .padding(4)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 6))

                    Text("lbs")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                // Reps or seconds
                RepsField(value: set.targetReps)
                    .accessibilityIdentifier("acc-reps-\(set.wrappedValue.id)")
                    .padding(4)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                Text(isTimed ? "sec" : "reps")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                Spacer()

                // Per-set rest picker
                setRestPicker(for: set, setType: .accessory)

                if isTimed {
                    timedSetButton(set: set)
                } else {
                    // Tap to confirm: copies targetReps → actualReps
                    Button {
                        if set.wrappedValue.isComplete {
                            set.wrappedValue.actualReps = 0
                            sendWatchContext()
                        } else {
                            set.wrappedValue.actualReps = set.wrappedValue.targetReps
                        }
                    } label: {
                        Image(systemName: set.wrappedValue.isComplete ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(set.wrappedValue.isComplete ? .green : .secondary)
                    }
                    .frame(width: 44, height: 44)
                }
            }

            // HR + RPE after set completion
            if set.wrappedValue.isComplete, let avgHR = set.wrappedValue.averageHR {
                HStack(spacing: 8) {
                    HStack(spacing: 3) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.red)
                        Text("\(Int(avgHR))")
                            .font(.caption2)
                            .monospacedDigit()
                    }
                    if let rpe = set.wrappedValue.estimatedRPE {
                        Text("RPE \(String(format: "%.1f", rpe))")
                            .font(.caption2)
                            .fontWeight(.medium)
                            .foregroundStyle(rpeColor(rpe))
                    }
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 32)
            }

            // Plate breakdown for barbell accessories — tap to toggle
            if isBarbell && set.wrappedValue.weight > 0 {
                let plateResult = PlateCalculator.calculate(
                    totalWeight: set.wrappedValue.weight,
                    barWeight: barWeight,
                    availablePlates: plates
                )
                if !plateResult.plates.isEmpty {
                    if showPlatesForSet.contains(set.wrappedValue.id) {
                        PlateVisualView(plateResult: plateResult)
                            .padding(.leading, 32)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .onTapGesture { showPlatesForSet.remove(set.wrappedValue.id) }
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "circle.grid.2x1")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text(plateResult.description)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.leading, 32)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onTapGesture { showPlatesForSet.insert(set.wrappedValue.id) }
                    }
                }
            }
        }
        .listRowBackground(set.wrappedValue.isComplete ? Color.green.opacity(0.08) : nil)
    }

    // MARK: - Exercise Timer (Plank, etc.)

    @ViewBuilder
    private func timedSetButton(set: Binding<CompletedSet>) -> some View {
        let setID = set.wrappedValue.id
        let isTimerActive = activeTimerSetID == setID

        if set.wrappedValue.isComplete {
            // Already done — tap to undo
            Button {
                set.wrappedValue.actualReps = 0
                sendWatchContext()
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
            }
            .frame(width: 44, height: 44)
        } else if isTimerActive {
            // Timer running — show countdown, tap to cancel
            Button {
                stopExerciseTimer()
            } label: {
                Text(formatExerciseTimer(timerSecondsRemaining))
                    .font(.body.monospacedDigit())
                    .fontWeight(.semibold)
                    .foregroundStyle(.orange)
            }
            .frame(minWidth: 54, minHeight: 44)
        } else {
            // Not started — tap to start countdown
            Button {
                startExerciseTimer(set: set)
            } label: {
                Image(systemName: "play.circle")
                    .font(.title2)
                    .foregroundStyle(.orange)
            }
            .frame(width: 44, height: 44)
        }
    }

    private func startExerciseTimer(set: Binding<CompletedSet>) {
        stopExerciseTimer()
        let seconds = set.wrappedValue.targetReps
        guard seconds > 0 else { return }
        activeTimerSetID = set.wrappedValue.id
        timerSecondsRemaining = seconds
        workingOn(setID: set.wrappedValue.id)

        // Tell the watch about this timed exercise (and stop rep counting)
        phoneConnectivity.sendExerciseTimerStarted(seconds: seconds)
        if let state = exerciseStates.first(where: { $0.sets.contains(where: { $0.id == set.wrappedValue.id }) }) {
            let setIndex = state.sets.firstIndex(where: { $0.id == set.wrappedValue.id }) ?? 0
            phoneConnectivity.sendCurrentExercise(
                name: state.exerciseName,
                setID: set.wrappedValue.id,
                setNumber: setIndex + 1,
                totalSets: state.sets.count,
                weight: set.wrappedValue.weight,
                targetReps: set.wrappedValue.targetReps,
                isAMRAP: false,
                setType: set.wrappedValue.setType.rawValue,
                isTimed: true,
                repCountingEnabled: false
            )
        }

        // Capture the set ID to match later
        let setID = set.wrappedValue.id
        // Count down to a deadline, not by subtracting once a second: sleeping
        // tasks don't run while the phone is locked, so a decrementing counter
        // freezes and then resumes late.
        let endsAt = Date.now.addingTimeInterval(TimeInterval(seconds))
        exerciseTimerTask = Task {
            while !Task.isCancelled {
                let remaining = Int(endsAt.timeIntervalSinceNow.rounded(.up))
                timerSecondsRemaining = max(remaining, 0)
                if remaining <= 0 { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            if !Task.isCancelled && timerSecondsRemaining <= 0 {
                // Timer finished — complete the set
                activeTimerSetID = nil
                if userSettings?.repCountingEnabled ?? false {
                    phoneConnectivity.sendRepCountingEnabled(true)
                }
                // Find and complete the set by ID
                for i in exerciseStates.indices {
                    if let j = exerciseStates[i].sets.firstIndex(where: { $0.id == setID }) {
                        exerciseStates[i].sets[j].actualReps = exerciseStates[i].sets[j].targetReps
                        // Only start rest if not in a superset, or if last in superset round
                        if shouldStartRestAfterSet(exerciseIndex: i, setIndex: j) {
                            startRest(setRestSeconds: exerciseStates[i].sets[j].restSeconds, setType: .accessory)
                        }
                        sendNextInRound(afterExerciseIndex: i, setIndex: j)
                        break
                    }
                }
            }
        }
    }

    private func stopExerciseTimer() {
        exerciseTimerTask?.cancel()
        exerciseTimerTask = nil
        phoneConnectivity.sendExerciseTimerStopped()
        activeTimerSetID = nil
        if userSettings?.repCountingEnabled ?? false {
            phoneConnectivity.sendRepCountingEnabled(true)
        }
    }

    /// Returns true if rest should start after completing this set.
    /// For standalone exercises, always true. For superset exercises, only if last in its round.
    private func shouldStartRestAfterSet(exerciseIndex: Int, setIndex: Int) -> Bool {
        guard let group = exerciseStates[exerciseIndex].supersetGroup else { return true }
        // Find which superset section group this belongs to
        for sectionGroup in exerciseSectionGroups where sectionGroup.supersetGroup == group {
            let rounds = supersetRounds(for: sectionGroup)
            for round in rounds {
                guard let entryIdx = round.firstIndex(where: {
                    $0.exerciseIndex == exerciseIndex && $0.setIndex == setIndex
                }) else { continue }
                return entryIdx == round.count - 1
            }
        }
        return true
    }

    /// Sends the next incomplete exercise in the same superset round to the watch.
    /// Falls back to generic sendWatchContext() for standalone exercises or if round is done.
    private func sendNextInRound(afterExerciseIndex: Int, setIndex: Int) {
        guard let group = exerciseStates[afterExerciseIndex].supersetGroup else {
            sendWatchContext()
            return
        }
        for sectionGroup in exerciseSectionGroups where sectionGroup.supersetGroup == group {
            let rounds = supersetRounds(for: sectionGroup)
            for (roundIdx, round) in rounds.enumerated() {
                guard let currentIdx = round.firstIndex(where: {
                    $0.exerciseIndex == afterExerciseIndex && $0.setIndex == setIndex
                }) else { continue }
                // Look for the next incomplete entry in this round
                for nextIdx in (currentIdx + 1)..<round.count {
                    let entry = round[nextIdx]
                    let state = exerciseStates[entry.exerciseIndex]
                    let set = state.sets[entry.setIndex]
                    if !set.isComplete {
                        sendWatchExercise(state: state, setIndex: entry.setIndex)
                        return
                    }
                }
                // Round done — check subsequent rounds in this superset
                for laterRound in rounds[(roundIdx + 1)...] {
                    for entry in laterRound {
                        let state = exerciseStates[entry.exerciseIndex]
                        let set = state.sets[entry.setIndex]
                        if !set.isComplete {
                            sendWatchExercise(state: state, setIndex: entry.setIndex)
                            return
                        }
                    }
                }
                // Entire superset done — fall through
                sendWatchContext()
                return
            }
        }
        sendWatchContext()
    }

    private func formatExerciseTimer(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return m > 0 ? String(format: "%d:%02d", m, s) : "\(s)s"
    }

    // MARK: - Rest Timer

    private func autoStartIfNeeded() {
        guard !workoutStarted else { return }
        workoutStartTime = .now
        workoutStarted = true
        UIApplication.shared.isIdleTimerDisabled = true
        phoneConnectivity.sendWorkoutStarted()
    }

    private func startRest(setRestSeconds: Int?, setType: SetType) {
        autoStartIfNeeded()

        // End HR tracking for previous set, store data on it
        if let hrResult = heartRateManager.markSetEnd() {
            let age = userSettings?.userAge ?? 30
            let rpe = HeartRateManager.estimateRPE(heartRate: hrResult.average, age: age)
            storeHROnLastCompletedSet(average: hrResult.average, samples: hrResult.samples, rpe: rpe)
        }
        heartRateManager.markSetStart()

        // Send workout context to watch
        sendWatchContext()

        // Auto-save for crash recovery
        autoSaveWorkout()

        let recoveryHR = userSettings?.recoveryHR

        // Use per-set rest if set, otherwise fall back to global defaults
        if let custom = setRestSeconds, custom > 0 {
            restTimer.start(seconds: custom, recoveryHR: recoveryHR)
            phoneConnectivity.sendTimerStarted(totalSeconds: custom, recoveryHR: recoveryHR)
            return
        }

        guard let settings = userSettings else { return }
        let seconds: Int
        switch setType {
        case .warmup:
            seconds = 60
        case .main:
            seconds = settings.defaultRestSeconds
        case .supplemental:
            seconds = settings.supplementalRestSeconds
        case .accessory:
            seconds = settings.accessoryRestSeconds
        case .joker:
            seconds = settings.defaultRestSeconds
        }
        restTimer.start(seconds: seconds, recoveryHR: recoveryHR)
        phoneConnectivity.sendTimerStarted(totalSeconds: seconds, recoveryHR: recoveryHR)
    }

    private func sendWatchContext() {
        // The exercise being worked on first (possibly out of template order),
        // then the first unfinished one in order — which picks up anything skipped.
        if let focusExerciseID,
           let focusIndex = exerciseStates.firstIndex(where: { $0.id == focusExerciseID }),
           let group = exerciseSectionGroups.first(where: { $0.indices.contains(focusIndex) }),
           sendFirstIncompleteSet(in: group) {
            return
        }
        for group in exerciseSectionGroups where sendFirstIncompleteSet(in: group) {
            return
        }
        // Everything is done: don't leave the watch showing the last set.
        phoneConnectivity.sendNoCurrentSet()
    }

    /// Sends the group's next incomplete set (superset round order). False if
    /// the group is finished.
    private func sendFirstIncompleteSet(in group: ExerciseSectionGroup) -> Bool {
        if group.indices.count > 1 {
            for round in supersetRounds(for: group) {
                for entry in round where !exerciseStates[entry.exerciseIndex].sets[entry.setIndex].isComplete {
                    sendWatchExercise(state: exerciseStates[entry.exerciseIndex], setIndex: entry.setIndex)
                    return true
                }
            }
        } else if let idx = group.indices.first,
                  let next = exerciseStates[idx].sets.firstIndex(where: { !$0.isComplete }) {
            sendWatchExercise(state: exerciseStates[idx], setIndex: next)
            return true
        }
        return false
    }

    /// The user completed or edited this set: make its exercise the one the
    /// watch follows. `resync` sends the watch its next set right away (callers
    /// that go on to start rest or advance the round send it themselves).
    private func workingOn(setID: UUID, resync: Bool = false) {
        guard let (i, _) = locateSet(id: setID) else { return }
        let id = exerciseStates[i].id
        guard id != focusExerciseID else { return }
        focusExerciseID = id
        if resync && workoutStarted { sendWatchContext() }
    }

    private func sendWatchExercise(state: ExerciseState, setIndex: Int) {
        let set = state.sets[setIndex]
        phoneConnectivity.sendCurrentExercise(
            name: state.exerciseName,
            setID: set.id,
            setNumber: setIndex + 1,
            totalSets: state.sets.count,
            weight: set.weight,
            targetReps: set.targetReps,
            isAMRAP: set.isAMRAP,
            setType: set.setType.rawValue,
            isTimed: state.isTimed,
            repCountingEnabled: !state.isTimed && (userSettings?.repCountingEnabled ?? false)
        )
        let completedCount = state.sets.filter(\.isComplete).count
        phoneConnectivity.sendSetCompleted(
            exerciseName: state.exerciseName,
            setNumber: completedCount,
            totalSets: state.sets.count,
            weight: set.weight,
            reps: set.targetReps,
            setType: set.setType.rawValue
        )
    }

    /// "Done" tapped on the watch. Completes exactly the set the watch was showing
    /// (matched by set ID). If that set is already complete — the watch was
    /// showing stale state — nothing is completed and the watch is re-synced.
    private func completeSetFromWatch(_ request: WatchCompleteSetRequest) {
        let location: (Int, Int)?
        if let setID = request.setID {
            location = exerciseStates.indices.lazy.compactMap { i in
                exerciseStates[i].sets.firstIndex(where: { $0.id == setID }).map { (i, $0) }
            }.first
        } else {
            // Older watch build without set IDs: fall back to the exercise name.
            location = exerciseStates.firstIndex(where: { $0.exerciseName == request.exerciseName }).flatMap { i in
                exerciseStates[i].sets.firstIndex(where: { !$0.isComplete }).map { (i, $0) }
            }
        }
        guard let (i, j) = location, !exerciseStates[i].sets[j].isComplete else {
            sendWatchContext()
            return
        }
        let setId = exerciseStates[i].sets[j].id
        workingOn(setID: setId)
        let detected = detectedRepCounts[setId]
        // Crown-adjusted reps from the watch win; then counted reps; then the target.
        let logged = request.reps ?? detected ?? exerciseStates[i].sets[j].targetReps
        // 0 would mean "not done" (isComplete is actualReps > 0); log at least 1.
        exerciseStates[i].sets[j].actualReps = max(logged, 1)
        detectedRepCounts.removeValue(forKey: setId)
        if shouldStartRestAfterSet(exerciseIndex: i, setIndex: j) {
            startRest(setRestSeconds: exerciseStates[i].sets[j].restSeconds, setType: exerciseStates[i].sets[j].setType)
        }
        sendNextInRound(afterExerciseIndex: i, setIndex: j)
    }

    private func rpeColor(_ rpe: Double) -> Color {
        switch rpe {
        case ..<7: return .green
        case ..<8: return .yellow
        case ..<9: return .orange
        default: return .red
        }
    }

    /// Stores HR data on the most recently completed set that doesn't have HR yet.
    private func storeHROnLastCompletedSet(average: Double, samples: [Double], rpe: Double) {
        for i in exerciseStates.indices.reversed() {
            for j in exerciseStates[i].sets.indices.reversed() {
                if exerciseStates[i].sets[j].isComplete && exerciseStates[i].sets[j].averageHR == nil {
                    exerciseStates[i].sets[j].averageHR = average
                    exerciseStates[i].sets[j].hrSamples = samples
                    exerciseStates[i].sets[j].estimatedRPE = rpe
                    return
                }
            }
        }
    }

    /// Updates the detected rep count from the watch accelerometer (display-only, does not complete the set).
    private func updateCurrentSetReps(_ count: Int) {
        for i in exerciseStates.indices {
            for j in exerciseStates[i].sets.indices {
                if !exerciseStates[i].sets[j].isComplete {
                    detectedRepCounts[exerciseStates[i].sets[j].id] = count
                    return
                }
            }
        }
    }

    private func defaultRestSeconds(for setType: SetType) -> Int {
        guard let settings = userSettings else { return 90 }
        switch setType {
        case .warmup: return 60
        case .main: return settings.defaultRestSeconds
        case .supplemental: return settings.supplementalRestSeconds
        case .accessory: return settings.accessoryRestSeconds
        case .joker: return settings.defaultRestSeconds
        }
    }

    // MARK: - Crash Recovery

    private func restoreFromSnapshot(_ snapshot: WorkoutSnapshot) {
        workoutStartTime = snapshot.workoutStartTime
        workoutStarted = true
        notes = snapshot.notes
        UIApplication.shared.isIdleTimerDisabled = true

        exerciseStates = snapshot.exercises.map { ex in
            ExerciseState(
                id: UUID(uuidString: ex.id) ?? UUID(),
                exerciseName: ex.exerciseName,
                mainLift: ex.mainLift,
                sets: ex.sets,
                plannedSets: [],
                previousSets: [],
                supersetGroup: ex.supersetGroup,
                isUnilateral: ex.isUnilateral,
                equipmentType: ex.equipmentType,
                isTimed: ex.isTimed,
                supersetSubGroup: ex.supersetSubGroup,
                repRange: template.exerciseEntries.first(where: { $0.id.uuidString == ex.id })?.repRange
            )
        }

        phoneConnectivity.sendWorkoutStarted()
    }

    private func autoSaveWorkout() {
        guard workoutStarted, let startTime = workoutStartTime else { return }
        let snapshot = WorkoutSnapshot(
            templateName: template.name,
            cycleNumber: cycle?.number ?? 0,
            weekNumber: week,
            variant: cycle?.programVariant.rawValue ?? "standard",
            workoutStartTime: startTime,
            notes: notes,
            exercises: exerciseStates.map { state in
                WorkoutSnapshot.ExerciseSnapshot(
                    id: state.id.uuidString,
                    exerciseName: state.exerciseName,
                    mainLift: state.mainLift,
                    sets: state.sets,
                    supersetGroup: state.supersetGroup,
                    isUnilateral: state.isUnilateral,
                    equipmentType: state.equipmentType,
                    isTimed: state.isTimed,
                    supersetSubGroup: state.supersetSubGroup
                )
            },
            savedAt: .now
        )
        ActiveWorkoutStore.save(snapshot)
    }

    // MARK: - Initialize

    private func initializeExercises() {
        // Look up unilateral flags from exercise library
        let allExercises = (try? modelContext.fetch(FetchDescriptor<Exercise>())) ?? []
        let exerciseByName = Dictionary(allExercises.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })

        let history = PreviousPerformanceLookup.history(
            for: Set(template.exerciseEntries.map(\.exerciseName)),
            in: modelContext
        )

        // Rep-range exercises with a starting weight progress only from earlier
        // sessions of this same template, so the first session starts at the
        // template's weights rather than whatever was done elsewhere (e.g. the
        // heavier sets from an old 5/3/1-day template).
        let progressionNames = Set(template.exerciseEntries
            .filter { $0.repRange != nil && $0.defaultWeight != nil }
            .map(\.exerciseName))
        let templateHistory = progressionNames.isEmpty ? [:] : PreviousPerformanceLookup.history(
            for: progressionNames, onlyTemplate: template.name, in: modelContext
        )

        exerciseStates = template.exerciseEntries
            .sorted(by: { $0.sortOrder < $1.sortOrder })
            .map { entry in
                let previous = history[entry.exerciseName]?.last
                let progressionPrevious = progressionNames.contains(entry.exerciseName)
                    ? templateHistory[entry.exerciseName]?.last
                    : previous

                let unilateral = exerciseByName[entry.exerciseName]?.isUnilateral ?? false

                let equipment = exerciseByName[entry.exerciseName]?.equipmentType ?? "barbell"
                let timed = exerciseByName[entry.exerciseName]?.isTimed ?? false

                var state = ExerciseState(
                    id: entry.id,
                    exerciseName: entry.exerciseName,
                    mainLift: entry.mainLift,
                    sets: [],
                    plannedSets: [],
                    previousSets: previous?.sets ?? [],
                    previousBestSummary: previous?.bestSetSummary,
                    supersetGroup: entry.supersetGroup,
                    isUnilateral: unilateral,
                    equipmentType: equipment,
                    isTimed: timed,
                    supersetSubGroup: entry.supersetSubGroup
                )

                if let lift = entry.lift, let cycle {
                    let tm = cycle.trainingMax(for: lift)
                    let warmupScheme = userSettings?.warmupScheme ?? [(0.40, 5), (0.50, 5), (0.60, 3)]
                    let mainPlanned = ProgramEngine.mainSets(
                        trainingMax: tm, week: week,
                        variant: cycle.programVariant, roundTo: roundTo
                    )
                    let warmupPlanned = ProgramEngine.warmupSets(
                        trainingMax: tm, scheme: warmupScheme,
                        firstWorkingPercentage: mainPlanned.first?.percentage,
                        minimumWeight: barWeight,
                        roundTo: roundTo
                    )
                    let suppPlanned = ProgramEngine.supplementalSets(
                        trainingMax: tm, week: week,
                        variant: cycle.programVariant, roundTo: roundTo
                    )
                    let allPlanned = warmupPlanned + mainPlanned + suppPlanned
                    state.plannedSets = allPlanned
                    state.sets = allPlanned.map { planned in
                        var set = CompletedSet(
                            weight: planned.weight,
                            targetReps: planned.reps,
                            actualReps: 0,
                            isAMRAP: planned.isAMRAP,
                            setType: planned.setType
                        )
                        set.restSeconds = entry.defaultRestSeconds
                        return set
                    }
                } else if let range = entry.repRange, !timed {
                    // Double progression: weights/reps come from last time.
                    let plan = DoubleProgression.plan(
                        previous: progressionPrevious?.sets ?? [],
                        setCount: entry.defaultSets ?? 3,
                        repRange: range,
                        increment: entry.weightIncrement ?? DoubleProgression.defaultIncrement,
                        defaultWeight: entry.defaultWeight
                    )
                    state.repRange = range
                    state.weightIncrease = plan.weightIncrease
                    let working = plan.sets.map { planned in
                        var set = CompletedSet(weight: planned.weight, targetReps: planned.reps, setType: .accessory)
                        set.restSeconds = entry.defaultRestSeconds
                        return set
                    }
                    var warmups: [CompletedSet] = []
                    if entry.warmupSets == true, entry.supersetGroup == nil, let first = plan.sets.first {
                        warmups = DoubleProgression.warmupSets(
                            workingWeight: first.weight, minimumWeight: barWeight, roundTo: roundTo
                        ).map { planned in
                            var set = CompletedSet(weight: planned.weight, targetReps: planned.reps, setType: .warmup)
                            set.restSeconds = 60
                            return set
                        }
                    }
                    state.sets = warmups + working
                } else {
                    let defaultTarget = timed ? 30 : 10
                    let templateSets = entry.defaultSets
                    let setCount = templateSets ?? max(previous?.sets.count ?? 3, 3)
                    state.sets = (0..<setCount).map { i in
                        let prev = i < (previous?.sets.count ?? 0) ? previous?.sets[i] : nil
                        let target: Int
                        if timed {
                            let prevTarget = prev?.targetReps ?? 0
                            target = prevTarget >= 15 ? prevTarget : (entry.defaultReps ?? defaultTarget)
                        } else {
                            target = prev?.actualReps ?? entry.defaultReps ?? defaultTarget
                        }
                        let weight = timed ? 0 : (prev?.weight ?? entry.defaultWeight ?? 0)
                        var set = CompletedSet(
                            weight: weight,
                            targetReps: target,
                            setType: .accessory
                        )
                        set.restSeconds = entry.defaultRestSeconds
                        return set
                    }
                }

                // Load recent weights for sparkline
                state.recentWeights = history[entry.exerciseName]?.recentTopSets ?? []

                return state
            }
    }

    // MARK: - Save

    private func saveWorkout() {
        let duration = Int(Date.now.timeIntervalSince(workoutStartTime ?? .now))

        let performances = exerciseStates.enumerated().map { index, state in
            ExercisePerformance(
                exerciseName: state.exerciseName,
                mainLift: state.mainLift,
                sets: state.sets,
                sortOrder: index,
                supersetGroup: state.supersetGroup,
                isUnilateral: state.isUnilateral
            )
        }

        // Compute HR stats
        let avgHR = heartRateManager.sessionAverageHR
        let durationMinutes = Double(duration) / 60.0
        let weightKg = (userSettings?.bodyWeightLbs ?? 176) / 2.205
        let age = userSettings?.userAge ?? 30
        let isMale = userSettings?.isMale ?? true
        // Prefer the watch's measured active energy (what Fitness shows); fall
        // back to the heart-rate estimate for phone-only workouts.
        let watchCalories = phoneConnectivity.watchActiveEnergy
        let watchRecordedWorkout = phoneConnectivity.watchRecordedWorkout
        let calories: Double? = if watchCalories > 0 {
            watchCalories
        } else if let avgHR {
            HeartRateManager.estimateCalories(
                averageHR: avgHR,
                durationMinutes: durationMinutes,
                bodyWeightKg: weightKg,
                age: age,
                isMale: isMale
            )
        } else {
            nil
        }

        let workout = CompletedWorkout(
            date: .now,
            templateName: template.name,
            cycleNumber: cycle?.number ?? 0,
            weekNumber: week,
            exercisePerformances: performances,
            notes: notes,
            durationSeconds: duration,
            variant: cycle?.programVariant ?? .standard,
            averageHeartRate: avgHR,
            estimatedCalories: calories
        )
        modelContext.insert(workout)
        // Commit now rather than relying on autosave: the recovery file is
        // deleted next, so an untimely crash would otherwise lose the workout.
        do {
            try modelContext.save()
            ActiveWorkoutStore.delete()
        } catch {
            print("[Workout] Save failed, keeping recovery file: \(error)")
        }
        exerciseTimerTask?.cancel()
        restTimer.stop()
        heartRateManager.stopMonitoring()
        UIApplication.shared.isIdleTimerDisabled = false

        // Compute average RPE across all completed sets for HealthKit effort
        let allRPEs = exerciseStates.flatMap { $0.sets }
            .compactMap(\.estimatedRPE)
        let averageEffort = allRPEs.isEmpty ? nil : allRPEs.reduce(0, +) / Double(allRPEs.count)
        phoneConnectivity.sendWorkoutFinished(averageEffort: averageEffort)

        // Save to HealthKit — unless the watch ran the workout session, in which
        // case the watch has already saved it (with its own heart rate and
        // energy) and a second copy would double-count in Fitness.
        let startTime = workoutStartTime ?? .now
        let endTime = Date.now
        let savedCalories = calories
        let savedAvgHR = avgHR
        if !watchRecordedWorkout { Task {
            await heartRateManager.saveWorkoutToHealthKit(
                start: startTime,
                end: endTime,
                calories: savedCalories,
                averageHR: savedAvgHR
            )
        } }

        // Detect changes to the template
        templateChanges = detectTemplateChanges()
        if templateChanges.hasChanges {
            showingSaveTemplateSheet = true
        } else {
            dismiss()
        }
    }

    // MARK: - Template Change Detection

    private func detectTemplateChanges() -> TemplateChanges {
        var changes = TemplateChanges()
        let originalEntries = template.exerciseEntries.sorted(by: { $0.sortOrder < $1.sortOrder })
        let originalNames = originalEntries.map { $0.exerciseName }
        let currentNames = exerciseStates.map { $0.exerciseName }

        // Check reordering
        if originalNames != currentNames {
            // Could be reorder, additions, or both
            let originalSet = Set(originalNames)
            let currentSet = Set(currentNames)

            // New exercises added during workout
            let added = currentSet.subtracting(originalSet)
            if !added.isEmpty {
                changes.newExercises = exerciseStates.filter { added.contains($0.exerciseName) }
                    .map { $0.exerciseName }
            }

            // Check if order changed (comparing only exercises that exist in both)
            let commonOriginal = originalNames.filter { currentSet.contains($0) }
            let commonCurrent = currentNames.filter { originalSet.contains($0) }
            if commonOriginal != commonCurrent {
                changes.orderChanged = true
            }
        }

        // Check accessory weight/rep changes — compare actual values, not just completion
        for state in exerciseStates where !state.isMainLift {
            guard originalEntries.contains(where: { $0.exerciseName == state.exerciseName }) else { continue }
            let completedSets = state.sets.filter { $0.isComplete }
            guard !completedSets.isEmpty else { continue }

            // Compare against previous sets (from last workout)
            var hasWeightOrRepChange = false
            for (i, set) in completedSets.enumerated() {
                if i < state.previousSets.count {
                    let prev = state.previousSets[i]
                    if set.weight != prev.weight || set.actualReps != prev.targetReps {
                        hasWeightOrRepChange = true
                        break
                    }
                } else {
                    // More completed sets than previous — that's a change
                    hasWeightOrRepChange = true
                    break
                }
            }
            // Rep-range exercises change every session by design; not a template change.
            if hasWeightOrRepChange && state.repRange == nil {
                changes.exercisesWithNewValues.append(state.exerciseName)
            }
        }

        // Check set count changes for accessories
        for state in exerciseStates where !state.isMainLift {
            guard originalEntries.contains(where: { $0.exerciseName == state.exerciseName }) else { continue }
            let originalEntry = originalEntries.first(where: { $0.exerciseName == state.exerciseName })!
            let originalCount = originalEntry.defaultSets ?? state.previousSets.count
            let current = state.sets.filter { $0.setType != .warmup }.count
            if current != originalCount && (originalCount > 0 || current != 3) {
                changes.setCountChanged = true
            }
        }

        // Check per-set rest timer customizations — compare against template defaults
        for state in exerciseStates {
            let templateEntry = originalEntries.first(where: { $0.exerciseName == state.exerciseName })
            let templateRest = templateEntry?.defaultRestSeconds
            // Warm-ups always get their own short rest; that's not a customization.
            for set in state.sets where set.setType != .warmup {
                if set.restSeconds != templateRest {
                    changes.restTimersCustomized = true
                    break
                }
            }
            if changes.restTimersCustomized { break }
        }

        // Check superset changes
        let originalSupersets = Dictionary(
            uniqueKeysWithValues: originalEntries.map { ($0.exerciseName, $0.supersetGroup) }
        )
        for state in exerciseStates {
            let original = originalSupersets[state.exerciseName] ?? nil
            if state.supersetGroup != original {
                changes.supersetsChanged = true
                break
            }
        }

        return changes
    }

    private func applyTemplateChanges(_ selections: TemplateChangeSelections) {
        var updatedEntries = template.exerciseEntries

        if selections.saveOrder {
            updatedEntries = exerciseStates.enumerated().map { index, state in
                if var existing = updatedEntries.first(where: { $0.id == state.id }) {
                    existing.sortOrder = index
                    return existing
                }
                return TemplateExerciseEntry(
                    exerciseName: state.exerciseName,
                    mainLift: state.mainLift,
                    sortOrder: index,
                    supersetGroup: state.supersetGroup
                )
            }
        }

        if selections.saveNewExercises {
            let existingNames = Set(updatedEntries.map { $0.exerciseName })
            let maxOrder = (updatedEntries.map { $0.sortOrder }.max() ?? -1) + 1
            for (offset, state) in exerciseStates.enumerated() where !existingNames.contains(state.exerciseName) {
                updatedEntries.append(TemplateExerciseEntry(
                    exerciseName: state.exerciseName,
                    mainLift: state.mainLift,
                    sortOrder: selections.saveOrder ? offset : maxOrder + offset,
                    supersetGroup: state.supersetGroup
                ))
            }
        }

        if selections.saveSupersets {
            for i in updatedEntries.indices {
                if let state = exerciseStates.first(where: { $0.id == updatedEntries[i].id }) {
                    updatedEntries[i].supersetGroup = state.supersetGroup
                    updatedEntries[i].supersetSubGroup = state.supersetSubGroup
                }
            }
        }

        if selections.saveSetCounts {
            for i in updatedEntries.indices where !updatedEntries[i].isMainLift {
                if let state = exerciseStates.first(where: { $0.exerciseName == updatedEntries[i].exerciseName }) {
                    // Working sets only: warm-ups are generated on top of these.
                    updatedEntries[i].defaultSets = state.sets.filter { $0.setType != .warmup }.count
                }
            }
        }

        if selections.saveRestTimers {
            for i in updatedEntries.indices {
                if let state = exerciseStates.first(where: { $0.exerciseName == updatedEntries[i].exerciseName }) {
                    // Use the last non-nil rest override from this exercise's sets
                    let customRest = state.sets.filter { $0.setType != .warmup }.compactMap { $0.restSeconds }.last
                    if let rest = customRest {
                        updatedEntries[i].defaultRestSeconds = rest
                    }
                }
            }
        }

        template.exerciseEntries = updatedEntries
    }
}

// MARK: - Exercise State

struct ExerciseState: Identifiable {
    let id: UUID
    var exerciseName: String
    var mainLift: String?
    var sets: [CompletedSet]
    var plannedSets: [ProgramEngine.PlannedSet]
    var previousSets: [CompletedSet]
    var previousBestSummary: String?
    var recentWeights: [(date: Date, weight: Double)] = []
    var supersetGroup: Int?
    var isUnilateral: Bool = false
    var equipmentType: String = "barbell"
    var isTimed: Bool = false
    var supersetSubGroup: Int? = nil
    /// Double-progression rep range, if the template gives one.
    var repRange: ClosedRange<Int>? = nil
    /// Weight added this session because last time topped out the range.
    var weightIncrease: Double? = nil

    var isMainLift: Bool { mainLift != nil }
    var isBarbell: Bool { equipmentType == "barbell" }
    var lift: Lift? { mainLift.flatMap { Lift(rawValue: $0) } }
}

extension Binding where Value == ExerciseState {
    /// Binding to one set, found by ID on every access (see "Safe bindings").
    func setBinding(id: UUID, fallback: CompletedSet) -> Binding<CompletedSet> {
        Binding<CompletedSet>(
            get: { wrappedValue.sets.first(where: { $0.id == id }) ?? fallback },
            set: { newValue in
                if let i = wrappedValue.sets.firstIndex(where: { $0.id == id }) {
                    wrappedValue.sets[i] = newValue
                }
            }
        )
    }

    /// Delete a set by ID, keeping the parallel `plannedSets` labels aligned.
    func removeSet(id: UUID) {
        guard let i = wrappedValue.sets.firstIndex(where: { $0.id == id }) else { return }
        wrappedValue.sets.remove(at: i)
        if i < wrappedValue.plannedSets.count {
            wrappedValue.plannedSets.remove(at: i)
        }
    }
}

struct SupersetEntry {
    let exerciseIndex: Int
    let setIndex: Int
    let setID: UUID
}

// MARK: - Exercise Section Group

struct SupersetSource: Identifiable {
    let id = UUID()
    let index: Int
}

struct ExerciseSectionGroup: Identifiable {
    var id: String {
        if let supersetGroup {
            return "superset-\(supersetGroup)"
        }
        return "solo-\(anchorID?.uuidString ?? "\(indices.first ?? 0)")"
    }
    let indices: [Int]
    let supersetGroup: Int?
    /// ID of the (single) exercise, so a section keeps its identity when an
    /// earlier exercise is removed and the indices shift.
    let anchorID: UUID?
}

// MARK: - Template Changes

struct TemplateChanges {
    var orderChanged = false
    var newExercises: [String] = []
    var exercisesWithNewValues: [String] = []
    var setCountChanged = false
    var supersetsChanged = false
    var restTimersCustomized = false

    var hasChanges: Bool {
        orderChanged || !newExercises.isEmpty || supersetsChanged
        || setCountChanged || !exercisesWithNewValues.isEmpty
        || restTimersCustomized
    }
}

struct TemplateChangeSelections {
    var saveOrder = true
    var saveNewExercises = true
    var saveSupersets = true
    var saveSetCounts = true
    var saveRestTimers = true
}

// MARK: - Save Template Changes Sheet

struct SaveTemplateChangesView: View {
    let changes: TemplateChanges
    let onSave: (TemplateChangeSelections) -> Void
    let onSkip: () -> Void

    @State private var selections = TemplateChangeSelections()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Your workout had changes from the template. Save them for next time?")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)

                Section("Changes Detected") {
                    if changes.orderChanged {
                        Toggle(isOn: $selections.saveOrder) {
                            VStack(alignment: .leading) {
                                Text("Exercise order")
                                    .font(.body)
                                Text("Update the exercise order in the template")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if !changes.newExercises.isEmpty {
                        Toggle(isOn: $selections.saveNewExercises) {
                            VStack(alignment: .leading) {
                                Text("New exercises")
                                    .font(.body)
                                Text(changes.newExercises.joined(separator: ", "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if changes.supersetsChanged {
                        Toggle(isOn: $selections.saveSupersets) {
                            VStack(alignment: .leading) {
                                Text("Superset groupings")
                                    .font(.body)
                                Text("Update which exercises are supersetted")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if changes.setCountChanged {
                        Toggle(isOn: $selections.saveSetCounts) {
                            VStack(alignment: .leading) {
                                Text("Set counts")
                                    .font(.body)
                                Text("Update the number of sets per exercise")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if changes.restTimersCustomized {
                        Toggle(isOn: $selections.saveRestTimers) {
                            VStack(alignment: .leading) {
                                Text("Rest timers")
                                    .font(.body)
                                Text("Save per-exercise rest time overrides")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if !changes.exercisesWithNewValues.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Weight / rep changes")
                                .font(.body)
                            Text(changes.exercisesWithNewValues.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("These will be remembered as your history for next time")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Update Template?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(selections)
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip") {
                        onSkip()
                    }
                }
            }
        }
    }
}

// MARK: - Workout Bottom Bar

struct WorkoutBottomBar: View {
    @Bindable var restTimer: RestTimerState
    var heartRateManager: HeartRateManager
    @Binding var workoutStartTime: Date?

    @State private var elapsed: TimeInterval = 0
    @State private var elapsedTimer: Timer?

    var body: some View {
        VStack(spacing: 6) {
            // Top row: workout timer + HR
            HStack {
                // Workout elapsed time
                HStack(spacing: 4) {
                    Image(systemName: "timer")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(formattedElapsed)
                        .font(.system(.subheadline, design: .monospaced))
                        .fontWeight(.medium)
                        .monospacedDigit()
                }

                Spacer()

                // Heart rate
                if heartRateManager.isMonitoring && heartRateManager.currentHR > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "heart.fill")
                            .foregroundStyle(.red)
                            .symbolEffect(.pulse, options: .repeating)
                        Text("\(Int(heartRateManager.currentHR))")
                            .font(.system(.title3, design: .rounded))
                            .fontWeight(.bold)
                            .monospacedDigit()
                        if let avg = heartRateManager.sessionAverageHR {
                            Text("avg \(Int(avg))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // Rest timer (only when active)
            if restTimer.isRunning {
                RestTimerView(timer: restTimer, currentHR: heartRateManager.currentHR)
                    .onChange(of: restTimer.totalSeconds) {
                        PhoneConnectivityManager.shared.sendTimerAdjusted(
                            remainingSeconds: restTimer.remainingSeconds,
                            totalSeconds: restTimer.totalSeconds
                        )
                    }
            } else {
                // Manual timer start button
                Menu {
                    ForEach([30, 60, 90, 120, 180, 240, 300], id: \.self) { secs in
                        Button {
                            restTimer.start(seconds: secs)
                            PhoneConnectivityManager.shared.sendTimerStarted(
                                totalSeconds: secs, recoveryHR: nil
                            )
                        } label: {
                            Text(timerLabel(secs))
                        }
                    }
                } label: {
                    Label("Start Timer", systemImage: "timer")
                        .font(.caption)
                        .fontWeight(.medium)
                }
                .buttonStyle(.bordered)
                .tint(.secondary)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .onAppear { startElapsedTimer() }
        .onDisappear { elapsedTimer?.invalidate() }
    }

    private var formattedElapsed: String {
        let total = Int(elapsed)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private func timerLabel(_ seconds: Int) -> String {
        if seconds >= 60 {
            let m = seconds / 60
            let s = seconds % 60
            return s > 0 ? "\(m)m \(s)s" : "\(m) min"
        }
        return "\(seconds)s"
    }

    private func startElapsedTimer() {
        updateElapsed()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            Task { @MainActor in
                updateElapsed()
            }
        }
    }

    private func updateElapsed() {
        guard let start = workoutStartTime else { return }
        elapsed = Date.now.timeIntervalSince(start)
    }
}

// MARK: - Superset Row View

/// Separate view so bindings are read reactively in body (not captured as lets).
struct SupersetRowView: View {
    @Binding var setBinding: CompletedSet
    let label: String
    let exerciseName: String
    let isMainLift: Bool
    let isAMRAP: Bool
    let isTimed: Bool
    let isLastInRound: Bool
    let restOptions: [Int]
    let restLabel: (Int) -> String
    let onComplete: () -> Void
    var onUnmark: (() -> Void)?
    // Timer state for timed exercises (passed from parent)
    var isTimerActive: Bool = false
    var timerSecondsRemaining: Int = 0
    var onStartTimer: (() -> Void)?
    var onStopTimer: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .fontWeight(.bold)
                .foregroundStyle(.purple)
                .frame(width: 24)

            Text(exerciseName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 80, alignment: .leading)

            if !isTimed {
                WeightField(value: $setBinding.weight, width: 55)
                    .padding(4)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            if isMainLift {
                Spacer()
                if isLastInRound { supersetRestMenu }
                supersetRepStepper
            } else {
                RepsField(value: $setBinding.targetReps, width: 35)
                    .padding(4)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                if isTimed {
                    Text("sec")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                if isLastInRound { supersetRestMenu }

                if isTimed {
                    timedButton
                } else {
                    Button {
                        if setBinding.isComplete {
                            setBinding.actualReps = 0
                            onUnmark?()
                        } else {
                            setBinding.actualReps = setBinding.targetReps
                            onComplete()
                        }
                    } label: {
                        Image(systemName: setBinding.isComplete ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(setBinding.isComplete ? .green : .secondary)
                    }
                }
            }
        }
        .listRowBackground(
            ZStack(alignment: .top) {
                setBinding.isComplete ? Color.green.opacity(0.08) : Color.clear
                if isAMRAP {
                    Rectangle().fill(Color.orange).frame(height: 3)
                }
            }
        )
    }

    @ViewBuilder
    private var timedButton: some View {
        if setBinding.isComplete {
            Button {
                setBinding.actualReps = 0
                onUnmark?()
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
            }
        } else if isTimerActive {
            Button {
                onStopTimer?()
            } label: {
                let m = timerSecondsRemaining / 60
                let s = timerSecondsRemaining % 60
                Text(m > 0 ? String(format: "%d:%02d", m, s) : "\(s)s")
                    .font(.caption.monospacedDigit())
                    .fontWeight(.semibold)
                    .foregroundStyle(.orange)
            }
            .frame(minWidth: 44)
        } else {
            Button {
                onStartTimer?()
            } label: {
                Image(systemName: "play.circle")
                    .font(.title3)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var supersetRestMenu: some View {
        let currentRest = setBinding.restSeconds
        return Menu {
            Button {
                setBinding.restSeconds = nil
            } label: {
                HStack {
                    Text("Default")
                    if currentRest == nil { Image(systemName: "checkmark") }
                }
            }
            ForEach(restOptions.filter { $0 > 0 }, id: \.self) { secs in
                Button {
                    setBinding.restSeconds = secs
                } label: {
                    HStack {
                        Text(restLabel(secs))
                        if currentRest == secs { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            Image(systemName: currentRest != nil ? "timer.circle.fill" : "timer")
                .font(.caption)
                .foregroundStyle(currentRest != nil ? Color.blue : Color.gray)
                .frame(width: 28, height: 28)
        }
    }

    private var supersetRepStepper: some View {
        HStack(spacing: 8) {
            Button {
                if setBinding.actualReps > 0 {
                    setBinding.actualReps -= 1
                }
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.title2)
                    .foregroundStyle(setBinding.actualReps > 0 ? .primary : .quaternary)
            }
            .buttonStyle(.borderless)

            Text("\(setBinding.isComplete ? setBinding.actualReps : setBinding.targetReps)")
                .font(.title2)
                .fontWeight(.bold)
                .monospacedDigit()
                .frame(minWidth: 36)
                .foregroundStyle(setBinding.isComplete ? .primary : .tertiary)

            Button {
                if setBinding.isComplete {
                    setBinding.actualReps = 0
                    onUnmark?()
                } else {
                    setBinding.actualReps = setBinding.targetReps
                    onComplete()
                }
            } label: {
                Image(systemName: setBinding.isComplete ? "checkmark.circle.fill" : "plus.circle.fill")
                    .font(.title2)
                    .foregroundStyle(setBinding.isComplete ? .green : .accentColor)
            }
            .buttonStyle(.borderless)
        }
    }
}

// MARK: - Weight Text Field

/// A text field that binds to a Double but allows free-form numeric text entry
/// without rejecting intermediate states (empty, trailing decimal, etc.)
struct WeightField: View {
    @Binding var value: Double
    var width: CGFloat = 48
    var font: Font = .body

    @State private var text: String = ""
    @State private var isEditing = false
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("0", text: $text)
            .font(font)
            .fontWeight(.medium)
            .monospacedDigit()
            .keyboardType(.decimalPad)
            .textFieldStyle(.plain)
            .frame(width: width)
            .focused($isFocused)
            .onAppear {
                if !isEditing {
                    text = formatValue(value)
                }
            }
            .onChange(of: value) { _, newVal in
                if !isEditing {
                    text = formatValue(newVal)
                }
            }
            .onChange(of: isFocused) { _, focused in
                if focused {
                    isEditing = true
                } else {
                    value = Double(text) ?? 0
                    text = formatValue(value)
                    isEditing = false
                }
            }
    }

    private func formatValue(_ v: Double) -> String {
        v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v)
    }
}

/// Same pattern for integer fields (reps)
struct RepsField: View {
    @Binding var value: Int
    var width: CGFloat = 40

    @State private var text: String = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("0", text: $text)
            .font(.body)
            .fontWeight(.medium)
            .monospacedDigit()
            .keyboardType(.numberPad)
            .textFieldStyle(.plain)
            .frame(width: width)
            .focused($isFocused)
            .onAppear { text = value > 0 ? "\(value)" : "" }
            .onChange(of: value) { _, newVal in
                if !isFocused {
                    text = newVal > 0 ? "\(newVal)" : ""
                }
            }
            .onChange(of: isFocused) { _, focused in
                if !focused {
                    value = Int(text) ?? 0
                    text = value > 0 ? "\(value)" : ""
                }
            }
    }
}
