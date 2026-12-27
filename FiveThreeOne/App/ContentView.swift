import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var settings: [UserSettings]

    var body: some View {
        if settings.isEmpty {
            TrainingMaxSetupView(isOnboarding: true)
        } else {
            MainTabView()
        }
    }
}

/// Signals that a restore or import deleted and replaced stored models.
@MainActor @Observable
final class AppDataEvents {
    static let shared = AppDataEvents()
    private(set) var generation = 0

    static func dataReplaced() { shared.generation += 1 }
}

struct MainTabView: View {
    @Environment(\.modelContext) private var modelContext
    private var connectivity: PhoneConnectivityManager { .shared }
    private var dataGeneration: Int { AppDataEvents.shared.generation }
    @Query private var settings: [UserSettings]
    private var showFiveThreeOne: Bool { settings.first?.isFiveThreeOneEnabled ?? true }

    var body: some View {
        TabView {
            // After a restore/import these tabs may hold navigation stacks
            // pointing at deleted models (e.g. an open workout in History);
            // reading one traps, so rebuild them from scratch.
            TemplateListView()
                .id(dataGeneration)
                .tabItem {
                    Label("Workout", systemImage: "figure.strengthtraining.traditional")
                }

            if showFiveThreeOne {
                DashboardView()
                    .id(dataGeneration)
                    .tabItem {
                        Label("Program", systemImage: "calendar")
                    }
            }

            HistoryListView()
                .id(dataGeneration)
                .tabItem {
                    Label("History", systemImage: "clock.fill")
                }

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gear")
                }
        }
        .onAppear {
            connectivity.activate()
            connectivity.clearWorkoutState()
            Exercise.seedDefaults(in: modelContext)
            WorkoutTemplate.repairWarmupInflatedSetCounts(in: modelContext)
        }
    }
}
