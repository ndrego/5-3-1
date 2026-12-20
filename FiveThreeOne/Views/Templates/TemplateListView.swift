import SwiftUI
import SwiftData

struct TemplateListView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \WorkoutTemplate.sortOrder) private var templates: [WorkoutTemplate]
    @Query(sort: \Cycle.number, order: .reverse) private var cycles: [Cycle]
    @Query(sort: \CompletedWorkout.date, order: .reverse) private var workouts: [CompletedWorkout]
    @Query private var settings: [UserSettings]

    @State private var selectedWeek: Int = 1
    @State private var weekInitialized = false
    @State private var showingNewTemplate = false
    @State private var selectedTemplate: WorkoutTemplate?
    @State private var editingTemplate: WorkoutTemplate?
    @State private var recoverySnapshot: WorkoutSnapshot?
    @State private var showRecoveryAlert = false

    private var currentCycle: Cycle? {
        cycles.first(where: { !$0.isComplete }) ?? cycles.first
    }

    /// Determine the next week to train based on completed workouts in the current cycle.
    private var showFiveThreeOne: Bool {
        settings.first?.isFiveThreeOneEnabled ?? true
    }

    private var suggestedWeek: Int {
        guard let cycle = currentCycle else { return 1 }
        let cycleWorkouts = workouts.filter { $0.cycleNumber == cycle.number }
        let completedWeeks = Set(cycleWorkouts.map { $0.weekNumber })
        // Find the first week (1-4) not yet completed, or stay on 4 if all done
        for week in 1...6 {
            if !completedWeeks.contains(week) { return week }
        }
        return 4
    }

    var body: some View {
        NavigationStack {
            List {
                if showFiveThreeOne {
                    Section {
                        weekPicker
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                if templates.isEmpty {
                    ContentUnavailableView(
                        "No Templates",
                        systemImage: "list.bullet.clipboard",
                        description: Text("Create a workout template to get started.")
                    )
                } else {
                    ForEach(templateSections, id: \.kind) { section in
                        Section {
                            ForEach(section.templates) { template in
                                templateRow(template)
                            }
                        } header: {
                            Text(section.kind.title)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .accessibilityIdentifier("template-section-\(section.kind.title)")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Workout")
            .onChange(of: selectedTemplate) { _, newValue in
                // The recovery snapshot is used once. Once the restored workout
                // is closed (finished or discarded) don't replay it next time
                // the same template is opened.
                if newValue == nil { recoverySnapshot = nil }
            }
            .navigationDestination(item: $selectedTemplate) { template in
                let snapshot = recoverySnapshot?.templateName == template.name ? recoverySnapshot : nil
                TemplateWorkoutView(
                    template: template,
                    cycle: currentCycle,
                    week: snapshot?.weekNumber ?? selectedWeek,
                    recoverySnapshot: snapshot
                )
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showingNewTemplate = true
                        } label: {
                            Label("New Template", systemImage: "square.and.pencil")
                        }
                        Button {
                            WorkoutTemplate.addRepRangeTemplates(in: modelContext)
                        } label: {
                            Label("Add Rep-Range Templates", systemImage: "chart.line.uptrend.xyaxis")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityIdentifier("add-template-menu")
                }
            }
            .sheet(isPresented: $showingNewTemplate) {
                NavigationStack {
                    TemplateEditView(template: nil)
                }
            }
            .sheet(item: $editingTemplate) { template in
                NavigationStack {
                    TemplateEditView(template: template)
                }
            }
            .onAppear {
                if templates.isEmpty {
                    WorkoutTemplate.seedDefaults(in: modelContext)
                }
                if !weekInitialized {
                    selectedWeek = suggestedWeek
                    weekInitialized = true
                }
                if let snapshot = ActiveWorkoutStore.load() {
                    recoverySnapshot = snapshot
                    showRecoveryAlert = true
                }
            }
            .alert("Resume Workout?", isPresented: $showRecoveryAlert) {
                Button("Resume") {
                    if let snapshot = recoverySnapshot,
                       let match = templates.first(where: { $0.name == snapshot.templateName }) {
                        selectedTemplate = match
                    }
                }
                Button("Discard", role: .destructive) {
                    ActiveWorkoutStore.delete()
                    PhoneConnectivityManager.shared.sendWorkoutFinished()
                    recoverySnapshot = nil
                }
            } message: {
                if let snapshot = recoverySnapshot {
                    let elapsed = Int(snapshot.savedAt.timeIntervalSince(snapshot.workoutStartTime)) / 60
                    Text("\(snapshot.templateName) was interrupted \(elapsed) min in. Resume where you left off?")
                }
            }
        }
    }

    private func duplicateTemplate(_ template: WorkoutTemplate) {
        let entries = template.exerciseEntries.map { entry in
            TemplateExerciseEntry(
                exerciseName: entry.exerciseName,
                mainLift: entry.mainLift,
                sortOrder: entry.sortOrder,
                supersetGroup: entry.supersetGroup,
                defaultSets: entry.defaultSets,
                supersetSubGroup: entry.supersetSubGroup
            )
        }
        let copy = WorkoutTemplate(
            name: "\(template.name) (Copy)",
            sortOrder: templates.count,
            exerciseEntries: entries
        )
        modelContext.insert(copy)
        editingTemplate = copy
    }

    // MARK: - Sections

    /// Templates grouped by kind. With 5/3/1 turned off, rep-range templates
    /// come first and 5/3/1 ones go last (still there to use).
    private var templateSections: [(kind: WorkoutTemplate.Kind, templates: [WorkoutTemplate])] {
        let order: [WorkoutTemplate.Kind] = showFiveThreeOne
            ? [.fiveThreeOne, .repRange, .other]
            : [.repRange, .other, .fiveThreeOne]
        let grouped = Dictionary(grouping: templates, by: \.kind)
        return order.compactMap { kind in
            guard let list = grouped[kind], !list.isEmpty else { return nil }
            return (kind, list)
        }
    }

    private func templateRow(_ template: WorkoutTemplate) -> some View {
        Button {
            selectedTemplate = template
        } label: {
            templateCardContent(template)
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .contextMenu {
            Button {
                selectedTemplate = template
            } label: {
                Label("Start Workout", systemImage: "play.fill")
            }
            Button {
                editingTemplate = template
            } label: {
                Label("Edit Template", systemImage: "pencil")
            }
            Button {
                duplicateTemplate(template)
            } label: {
                Label("Duplicate", systemImage: "doc.on.doc")
            }
            Button(role: .destructive) {
                modelContext.delete(template)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing) {
            Button("Delete", role: .destructive) {
                modelContext.delete(template)
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                editingTemplate = template
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(.orange)
        }
    }

    // MARK: - Week Picker

    private var weekPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let cycle = currentCycle {
                Text("Cycle \(cycle.number) — \(cycle.programVariant.displayName)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(1...6, id: \.self) { week in
                        Button {
                            selectedWeek = week
                        } label: {
                            Text(ProgramEngine.weekLabel(week))
                                .font(.subheadline)
                                .fontWeight(.medium)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(selectedWeek == week ? Color.accentColor : Color(.tertiarySystemFill))
                                .foregroundStyle(selectedWeek == week ? .white : .primary)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding()
    }

    // MARK: - Template Card Content

    private func templateCardContent(_ template: WorkoutTemplate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(template.name)
                .font(.headline)
                .foregroundStyle(.primary)

            FlowLayout(spacing: 6) {
                ForEach(template.exerciseEntries.sorted(by: { $0.sortOrder < $1.sortOrder })) { entry in
                    Text(entry.exerciseName)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(entry.isMainLift ? Color.blue.opacity(0.2) : Color(.tertiarySystemFill))
                        .foregroundStyle(entry.isMainLift ? .blue : .secondary)
                        .clipShape(Capsule())
                }
            }

            if showFiveThreeOne, let cycle = currentCycle {
                HStack(spacing: 12) {
                    ForEach(template.mainLifts, id: \.self) { lift in
                        let tm = cycle.trainingMax(for: lift)
                        let topSet = ProgramEngine.mainSets(
                            trainingMax: tm, week: selectedWeek,
                            variant: cycle.programVariant,
                            roundTo: settings.first?.roundTo ?? 5.0
                        ).last
                        if let topSet {
                            HStack(spacing: 4) {
                                Text(lift.shortName)
                                    .font(.caption2)
                                    .fontWeight(.bold)
                                Text("\(Int(topSet.weight))×\(topSet.reps)\(topSet.isAMRAP ? "+" : "")")
                                    .font(.caption)
                                    .monospacedDigit()
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Simple flow layout for tag-like views
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = arrange(proposal: proposal, subviews: subviews)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(proposal: proposal, subviews: subviews)
        for (index, position) in result.positions.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y), proposal: .unspecified)
        }
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, positions: [CGPoint]) {
        let maxWidth = proposal.width ?? .infinity
        var positions: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
            maxX = max(maxX, x)
        }

        return (CGSize(width: maxX, height: y + rowHeight), positions)
    }
}
