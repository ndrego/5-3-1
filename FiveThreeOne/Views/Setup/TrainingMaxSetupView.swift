import SwiftUI
import SwiftData

struct TrainingMaxSetupView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var settings: [UserSettings]
    @Query(sort: \Cycle.number, order: .reverse) private var cycles: [Cycle]

    var isOnboarding: Bool = false

    @State private var liftInputs: [Lift: String] = [
        .squat: "", .bench: "", .deadlift: "", .overheadPress: ""
    ]
    @State private var liftTMPercents: [Lift: Double] = [
        .squat: 90, .bench: 90, .deadlift: 90, .overheadPress: 90
    ]
    @State private var selectedVariant: ProgramVariant = .standard
    @State private var useOneRepMax = true
    @State private var useSamePercent = true
    @State private var globalPercent: Double = 90
    @State private var initialized = false

    var body: some View {
        NavigationStack {
            Form {
                inputMethodSection
                liftsSection
                if useOneRepMax {
                    tmPercentSection
                }
                variantSection
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(isOnboarding ? "Welcome to 531" : "Training Maxes")
            .onAppear {
                guard !initialized, !isOnboarding else { return }
                initialized = true
                // Load existing training maxes and percentages
                if let userSettings = settings.first {
                    for lift in Lift.allCases {
                        let pct = userSettings.tmPercentage(for: lift)
                        liftTMPercents[lift] = pct * 100
                    }
                    let allSame = Set(liftTMPercents.values).count <= 1
                    useSamePercent = allSame
                    if allSame, let first = liftTMPercents.values.first {
                        globalPercent = first
                    }
                }
                if let cycle = cycles.first {
                    selectedVariant = cycle.programVariant
                    // Edit in 1RM terms: show the 1RM behind each TM (the one
                    // entered last time, or TM ÷ TM%), so a new 1RM can be typed
                    // straight in and the new TM is shown beside it.
                    for lift in Lift.allCases {
                        let orm = cycle.oneRepMax(for: lift, tmPercentage: (liftTMPercents[lift] ?? 90) / 100)
                        if orm > 0 {
                            liftInputs[lift] = formatted(orm)
                        }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!isValid)
                }
                if !isOnboarding {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                ToolbarItem(placement: .keyboard) {
                    HStack {
                        Spacer()
                        Button("Done") {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Sections

    private var inputMethodSection: some View {
        Section {
            Picker("Input Method", selection: $useOneRepMax) {
                Text("Enter 1RM").tag(true)
                Text("Enter TM directly").tag(false)
            }
            .pickerStyle(.segmented)
            .onChange(of: useOneRepMax) { _, entering1RM in
                convertInputValues(to1RM: entering1RM)
            }
        } header: {
            Text(useOneRepMax ? "Enter your 1 Rep Max" : "Enter your Training Max")
        } footer: {
            if let cycle = currentCycle {
                Text("Changes update cycle \(cycle.number) in place. Use Start New Cycle in Settings to progress to the next cycle.")
            }
        }
    }

    private var liftsSection: some View {
        Section(useOneRepMax ? "1 Rep Max (lbs)" : "Training Max (lbs)") {
            ForEach(Lift.allCases) { lift in
                VStack(alignment: .leading, spacing: 2) {
                    liftField(lift.displayName, value: binding(for: lift))
                    liftSummary(for: lift)
                }
            }
        }
    }

    /// Second line under each lift: the training max this input produces
    /// (1RM mode) or the 1RM it implies (TM mode), plus the change from the
    /// current cycle's TM when editing.
    @ViewBuilder
    private func liftSummary(for lift: Lift) -> some View {
        if let tm = trainingMax(for: lift) {
            let pct = liftTMPercents[lift] ?? 90
            HStack(spacing: 6) {
                if useOneRepMax {
                    Text("TM \(formatted(tm)) lbs · \(formatted(pct))%")
                } else {
                    Text("≈ 1RM \(formatted((tm / (pct / 100)).rounded())) lbs at \(formatted(pct))%")
                }
                if let current = currentCycle?.trainingMax(for: lift), current > 0, current != tm {
                    let delta = tm - current
                    Text("\(delta > 0 ? "+" : "−")\(formatted(abs(delta))) from TM \(formatted(current))")
                        .foregroundStyle(delta > 0 ? .green : .orange)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
    }

    private var tmPercentSection: some View {
        Section("TM Percentage") {
            Toggle("Same % for all lifts", isOn: $useSamePercent)
                .onChange(of: useSamePercent) { _, newValue in
                    if newValue {
                        for lift in Lift.allCases {
                            liftTMPercents[lift] = globalPercent
                        }
                    }
                }

            if useSamePercent {
                percentRow(label: "All Lifts", value: $globalPercent)
                    .onChange(of: globalPercent) { _, newValue in
                        for lift in Lift.allCases {
                            liftTMPercents[lift] = newValue
                        }
                    }
            } else {
                ForEach(Lift.allCases) { lift in
                    percentRow(
                        label: lift.shortName,
                        value: Binding(
                            get: { liftTMPercents[lift] ?? 90 },
                            set: { liftTMPercents[lift] = $0 }
                        )
                    )
                }
            }
        }
    }

    private var variantSection: some View {
        Section("Program Variant") {
            Picker("Variant", selection: $selectedVariant) {
                ForEach(ProgramVariant.allCases) { variant in
                    Text(variant.displayName).tag(variant)
                }
            }
            .pickerStyle(.menu)

            Text(selectedVariant.description)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Components

    private func liftField(_ label: String, value: Binding<String>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("0", text: value)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
        }
    }

    private func percentRow(label: String, value: Binding<Double>) -> some View {
        HStack {
            Text(label)
                .frame(width: 60, alignment: .leading)
            Slider(value: value, in: 80...95, step: 5)
            Text("\(Int(value.wrappedValue))%")
                .monospacedDigit()
                .frame(width: 40)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Helpers

    private func binding(for lift: Lift) -> Binding<String> {
        Binding(
            get: { liftInputs[lift] ?? "" },
            set: { liftInputs[lift] = $0 }
        )
    }

    private var isValid: Bool {
        Lift.allCases.allSatisfy { lift in
            guard let val = parse(liftInputs[lift]) else { return false }
            return val > 0 && val < 2000
        }
    }

    private var currentCycle: Cycle? {
        isOnboarding ? nil : cycles.first
    }

    /// Training max the current input produces for a lift, rounded to 5 lbs.
    private func trainingMax(for lift: Lift) -> Double? {
        guard let value = parse(liftInputs[lift]), value > 0 else { return nil }
        let pct = liftTMPercents[lift] ?? 90
        return roundToFive(useOneRepMax ? value * pct / 100.0 : value)
    }

    private func parse(_ text: String?) -> Double? {
        guard let text else { return nil }
        return Double(text.replacingOccurrences(of: ",", with: "."))
    }

    private func formatted(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value))" : String(format: "%.1f", value)
    }

    private func save() {
        var trainingMaxes: [String: Double] = [:]
        var oneRepMaxes: [String: Double] = [:]
        var tmPercentages: [String: Double] = [:]

        for lift in Lift.allCases {
            let input = parse(liftInputs[lift]) ?? 0
            let pct = liftTMPercents[lift] ?? 90
            trainingMaxes[lift.rawValue] = trainingMax(for: lift) ?? 0
            if useOneRepMax { oneRepMaxes[lift.rawValue] = input }
            tmPercentages[lift.rawValue] = pct / 100.0
        }

        if !isOnboarding, let cycle = currentCycle {
            // Editing: adjust the current cycle rather than starting a new one,
            // which would reset week progress.
            cycle.trainingMaxes = trainingMaxes
            cycle.programVariant = selectedVariant
            cycle.oneRepMaxes = useOneRepMax ? oneRepMaxes : nil
        } else {
            let cycle = Cycle(
                number: 1,
                trainingMaxes: trainingMaxes,
                variant: selectedVariant
            )
            cycle.oneRepMaxes = useOneRepMax ? oneRepMaxes : nil
            modelContext.insert(cycle)
        }

        if isOnboarding {
            let newSettings = UserSettings(trainingMaxPercentages: tmPercentages)
            modelContext.insert(newSettings)
            Exercise.seedDefaults(in: modelContext)
        } else if let existing = settings.first {
            // Update existing settings with new TM percentages
            existing.trainingMaxPercentages = tmPercentages
        }

        dismiss()
    }

    /// Convert field values when toggling between 1RM and TM modes.
    /// To 1RM: divide current TM by TM%, so user sees estimated 1RM.
    /// To TM: multiply current 1RM by TM%, so user sees the TM directly.
    private func convertInputValues(to1RM: Bool) {
        for lift in Lift.allCases {
            guard let current = parse(liftInputs[lift]), current > 0 else { continue }
            let pct = (liftTMPercents[lift] ?? 90) / 100.0
            guard pct > 0 else { continue }
            let converted: Double
            if to1RM {
                // TM → 1RM: use the stored 1RM if this is still the cycle's TM,
                // otherwise back-calculate.
                if let cycle = currentCycle, cycle.trainingMax(for: lift) == current {
                    converted = cycle.oneRepMax(for: lift, tmPercentage: pct)
                } else {
                    converted = (current / pct).rounded()
                }
            } else {
                // 1RM → TM
                converted = roundToFive(current * pct)
            }
            liftInputs[lift] = formatted(converted)
        }
    }

    private func roundToFive(_ value: Double) -> Double {
        (value / 5.0).rounded() * 5.0
    }
}
