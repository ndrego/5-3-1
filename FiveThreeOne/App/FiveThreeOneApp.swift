import SwiftUI
import SwiftData

@main
struct FiveThreeOneApp: App {
    /// Opening the store can fail (e.g. a model change that can't migrate).
    /// Show an explanation instead of crashing on every launch; the data file
    /// is left untouched so a fixed update can still open it.
    private let container: Result<ModelContainer, Error> = Self.makeContainer()

    private static func makeContainer() -> Result<ModelContainer, Error> {
        let schema = Schema(versionedSchema: SchemaV1.self)
        let isUITest = ProcessInfo.processInfo.arguments.contains("-UITests")
        let modelConfiguration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: isUITest
        )
        do {
            let container = try ModelContainer(
                for: schema,
                migrationPlan: AppMigrationPlan.self,
                configurations: [modelConfiguration]
            )
            if isUITest {
                DemoDataSeeder.seed(in: container.mainContext)
                // Each UI test starts clean: no in-progress workout left over
                // from a previous (possibly failed) test.
                ActiveWorkoutStore.delete()
            }
            return .success(container)
        } catch {
            print("Could not open data store: \(error)")
            return .failure(error)
        }
    }

    init() {
        // Must be in place at launch: HealthKit may launch the app in the
        // background just to hand over the watch's mirrored workout.
        MirroredWorkoutReceiver.shared.install()
    }

    var body: some Scene {
        WindowGroup {
            switch container {
            case .success(let container):
                AppearanceWrapper()
                    .modelContainer(container)
            case .failure(let error):
                DataStoreErrorView(error: error)
            }
        }
    }
}

/// Shown instead of the app when the data store can't be opened.
struct DataStoreErrorView: View {
    let error: Error

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 48))
                .foregroundStyle(.orange)
            Text("Your workout data couldn't be opened")
                .font(.title3.bold())
                .multilineTextAlignment(.center)
            Text("Nothing has been deleted. This usually means an app update changed how data is stored. Install a fixed build, or restore a backup after reinstalling.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Text(String(describing: error))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(8)
        }
        .padding(32)
    }
}

struct AppearanceWrapper: View {
    @Query private var settings: [UserSettings]

    private var colorScheme: ColorScheme? {
        switch settings.first?.appearanceMode {
        case "light": return .light
        case "dark": return .dark
        default: return nil  // system default
        }
    }

    var body: some View {
        ContentView()
            .preferredColorScheme(colorScheme)
    }
}
