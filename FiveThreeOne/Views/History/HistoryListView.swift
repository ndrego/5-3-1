import SwiftUI
import SwiftData

struct HistoryListView: View {
    @Query(sort: \CompletedWorkout.date, order: .reverse) private var workouts: [CompletedWorkout]
    @State private var reviewYear: Int?

    /// The year to feature: the current year from December, last year in January.
    private var featuredYear: Int? {
        let cal = Calendar.current
        let now = Date.now
        let month = cal.component(.month, from: now)
        let year = cal.component(.year, from: now)
        let candidate = month == 12 ? year : month == 1 ? year - 1 : nil
        guard let candidate, YearInReview.years(in: workouts).contains(candidate) else { return nil }
        return candidate
    }

    var body: some View {
        NavigationStack {
            Group {
                if workouts.isEmpty {
                    ContentUnavailableView(
                        "No Workouts Yet",
                        systemImage: "clock",
                        description: Text("Complete a workout to see it here, or import from Strong.")
                    )
                } else {
                    List {
                        if let year = featuredYear {
                            Section {
                                Button {
                                    reviewYear = year
                                } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: "sparkles")
                                            .font(.title2)
                                            .foregroundStyle(.white)
                                            .frame(width: 48, height: 48)
                                            .background(Color(red: 0.84, green: 0.15, blue: 0.18), in: RoundedRectangle(cornerRadius: 12))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Your \(String(year)) in review")
                                                .font(.headline)
                                            Text("Pounds moved, streaks, best lifts")
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("year-review-banner")
                            }
                        }
                        ForEach(groupedByMonth, id: \.key) { month, monthWorkouts in
                            Section(month) {
                                ForEach(monthWorkouts) { workout in
                                    NavigationLink {
                                        WorkoutDetailView(workout: workout)
                                    } label: {
                                        WorkoutRowView(workout: workout)
                                    }
                                    .accessibilityIdentifier("workout-row")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("History")
            .toolbar {
                let years = YearInReview.years(in: workouts)
                if !years.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            ForEach(years, id: \.self) { year in
                                Button("\(String(year)) in review") { reviewYear = year }
                            }
                        } label: {
                            Label("Year in review", systemImage: "sparkles")
                        }
                        .accessibilityIdentifier("year-review-menu")
                    }
                }
            }
            .fullScreenCover(isPresented: Binding(get: { reviewYear != nil }, set: { if !$0 { reviewYear = nil } })) {
                if let year = reviewYear {
                    YearInReviewView(review: YearInReview(workouts: workouts, year: year))
                }
            }
        }
    }

    private var groupedByMonth: [(key: String, value: [CompletedWorkout])] {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM yyyy"

        let grouped = Dictionary(grouping: workouts) { workout in
            formatter.string(from: workout.date)
        }

        return grouped.sorted { a, b in
            guard let dateA = a.value.first?.date, let dateB = b.value.first?.date else { return false }
            return dateA > dateB
        }
    }
}

struct WorkoutRowView: View {
    let workout: CompletedWorkout

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(workout.displayName)
                    .font(.body)
                    .fontWeight(.medium)

                HStack(spacing: 8) {
                    if workout.cycleNumber > 0, WorkoutDetailView.hasFiveThreeOneWork(workout) {
                        Text("C\(workout.cycleNumber) W\(workout.weekNumber)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(workout.date, style: .date)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if workout.durationSeconds > 0 {
                        Text(workout.formattedDuration)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    if workout.totalVolume > 0 {
                        Text("\(workout.formattedVolume) lbs")
                            .font(.caption)
                            .foregroundStyle(.blue.opacity(0.7))
                    }
                }
            }

            Spacer()

            if let topReps = workout.topSetReps, let topWeight = workout.topSetWeight {
                VStack(alignment: .trailing) {
                    Text("\(Int(topWeight))×\(topReps)")
                        .font(.body)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                    Text("Top Set")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
