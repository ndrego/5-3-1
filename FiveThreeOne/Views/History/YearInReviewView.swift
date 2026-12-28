import Charts
import SwiftUI

/// Swipeable "wrapped"-style cards summarizing a year of training.
struct YearInReviewView: View {
    let review: YearInReview
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    /// The cards as images, for sharing (rendered once when the view appears).
    @State private var shareImages: [Image] = []

    private static let red = Color(red: 0.84, green: 0.15, blue: 0.18)
    private static let blue = Color(red: 0.12, green: 0.33, blue: 0.76)
    private static let yellow = Color(red: 0.96, green: 0.76, blue: 0.05)
    private static let ink = Color(red: 0.08, green: 0.09, blue: 0.10)

    var body: some View {
        TabView(selection: $page) {
            volumeCard.tag(0)
            totalsCard.tag(1)
            weeksCard.tag(2)
            monthsCard.tag(3)
            liftsCard.tag(4)
            exercisesCard.tag(5)
            closingCard.tag(6)
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .ignoresSafeArea()
        .overlay(alignment: .topLeading) {
            if !shareImages.isEmpty {
                ShareLink(items: shareImages,
                          preview: { _ in SharePreview("My \(String(review.year)) in lifting", image: shareImages[0]) }) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.headline)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.25), in: Circle())
                        .foregroundStyle(.white)
                }
                .padding()
                .accessibilityLabel("Share")
                .accessibilityIdentifier("year-review-share")
            }
        }
        .task { renderShareImages() }
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.25), in: Circle())
                    .foregroundStyle(.white)
            }
            .padding()
            .accessibilityLabel("Close")
            .accessibilityIdentifier("year-review-close")
        }
        // Cards set their own colours; keep system parts (chart axes, page dots) readable.
        .environment(\.colorScheme, .light)
    }

    // MARK: - Sharing

    private var cards: [AnyView] {
        [AnyView(volumeCard), AnyView(totalsCard), AnyView(weeksCard), AnyView(monthsCard),
         AnyView(liftsCard), AnyView(exercisesCard), AnyView(closingCard)]
    }

    /// Phone-shaped images of every card, the way "wrapped" recaps are shared.
    private func renderShareImages() {
        guard shareImages.isEmpty else { return }
        shareImages = cards.compactMap { card in
            let renderer = ImageRenderer(content: card.frame(width: 390, height: 780).environment(\.colorScheme, .light))
            renderer.scale = 3
            return renderer.uiImage.map { Image(uiImage: $0) }
        }
    }

    // MARK: - Cards

    private func card<Content: View>(_ background: Color, foreground: Color = .white,
                                     @ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 18) {
                content()
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 28)
            .padding(.top, 80)
            .padding(.bottom, 70)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func headline(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 40, weight: .black, design: .rounded))
            .lineSpacing(-4)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var volumeCard: some View {
        card(Self.red) {
            Text("Your \(String(review.year))")
                .font(.title3.weight(.semibold))
                .opacity(0.9)
            headline("You moved \(Self.pounds(review.volume)) pounds")
            Text(whaleLine)
                .font(.title3)
            Spacer()
            BarbellShape()
                .frame(height: 150)
                .accessibilityHidden(true)
            Spacer()
            Text("Swipe for your year")
                .font(.footnote)
                .opacity(0.8)
        }
        .accessibilityIdentifier("year-review-volume")
    }

    private var totalsCard: some View {
        card(Self.ink) {
            headline("\(review.workouts) workouts")
            VStack(alignment: .leading, spacing: 14) {
                stat(Self.number(review.seconds / 3600), "hours under the bar")
                stat(Self.number(review.sets), "working sets")
                stat(Self.number(review.reps), "reps")
                if review.calories > 0 {
                    stat(Self.number(Int(review.calories)), "calories burned")
                }
            }
            Spacer()
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(value)
                .font(.system(size: 44, weight: .heavy, design: .rounded))
                .foregroundStyle(Self.yellow)
                .monospacedDigit()
            Text(label)
                .font(.title3)
        }
    }

    private var weeksCard: some View {
        card(Self.blue) {
            headline("\(review.weeksTrained.count) of 52 weeks in the gym")
            Text("Longest run: \(review.longestStreak) weeks straight.")
                .font(.title3)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 13), spacing: 5) {
                ForEach(1...52, id: \.self) { week in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(review.weeksTrained.contains(week) ? Self.yellow : .white.opacity(0.2))
                        .aspectRatio(1, contentMode: .fit)
                }
            }
            .accessibilityHidden(true)
            if !review.favoriteDays.isEmpty {
                Text(review.favoriteDays.count > 1
                     ? "\(review.favoriteDays.joined(separator: " and ")) were your days."
                     : "\(review.favoriteDays[0]) was your day.")
                    .font(.title3.weight(.semibold))
                    .padding(.top, 6)
                dayBars
            }
            Spacer()
        }
    }

    private var dayBars: some View {
        let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let top = max(review.weekdays.max() ?? 1, 1)
        return VStack(spacing: 6) {
            ForEach(0..<7, id: \.self) { i in
                HStack(spacing: 10) {
                    Text(names[i]).frame(width: 40, alignment: .leading)
                    GeometryReader { geo in
                        Capsule()
                            .fill(Self.yellow)
                            .frame(width: max(geo.size.width * Double(review.weekdays[i]) / Double(top), 4))
                    }
                    .frame(height: 14)
                    Text("\(review.weekdays[i])").monospacedDigit().frame(width: 32, alignment: .trailing)
                }
                .font(.subheadline)
            }
        }
    }

    private var monthsCard: some View {
        let best = review.bestMonth
        return card(.white, foreground: Self.ink) {
            if let best, best.volume > 0 {
                headline("\(Self.monthName(best.month)) was your biggest month")
                Text("\(Self.number(Int(best.volume))) lb across \(best.sessions) sessions.")
                    .font(.title3)
            }
            Chart(review.months) { month in
                BarMark(x: .value("Month", Self.shortMonth(month.month)), y: .value("Pounds", month.volume))
                    .foregroundStyle(month == best ? Self.red : Self.blue)
                    .cornerRadius(3)
            }
            .chartXAxis {
                AxisMarks { _ in AxisValueLabel().font(.caption2) }
            }
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel { if let v = value.as(Double.self) { Text(Self.compact(v)) } }
                }
            }
            .frame(height: 280)
            Spacer()
        }
    }

    private var liftsCard: some View {
        card(Self.ink) {
            headline("Your strongest moments")
            Text("Best estimated one-rep max on each lift.")
                .font(.title3)
                .opacity(0.85)
            VStack(alignment: .leading, spacing: 16) {
                ForEach(review.bestLifts) { best in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(best.lift.displayName).font(.headline)
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(Int(best.estimatedMax.rounded()))")
                                .font(.system(size: 40, weight: .heavy, design: .rounded))
                                .foregroundStyle(Self.red)
                            Text("\(Int(best.weight)) lb × \(best.reps), \(best.date.formatted(.dateTime.month(.abbreviated).day()))")
                                .font(.subheadline)
                                .opacity(0.85)
                        }
                    }
                }
            }
            Spacer()
        }
    }

    private var exercisesCard: some View {
        let top = max(review.topExercises.first?.sets ?? 1, 1)
        return card(.white, foreground: Self.ink) {
            headline("What you trained most")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(review.topExercises) { ex in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(ex.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Spacer()
                            Text("\(ex.sets) sets").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                        }
                        GeometryReader { geo in
                            Capsule()
                                .fill(Self.blue)
                                .frame(width: max(geo.size.width * Double(ex.sets) / Double(top), 4))
                        }
                        .frame(height: 10)
                    }
                }
            }
            Spacer()
        }
    }

    private var closingCard: some View {
        card(Self.red) {
            if let first = review.firstRepRangeDate {
                headline("And then, a new chapter")
                Text("On \(first.formatted(.dateTime.month(.wide).day())) you switched to rep ranges: lighter loads, more reps, easier on the joints. \(review.repRangeSessions) sessions in.")
                    .font(.title3)
            } else {
                headline("That's a wrap on \(String(review.year))")
            }
            if !review.favoriteDays.isEmpty {
                Text("See you on \(review.favoriteDays.joined(separator: " and ")) in \(String(review.year + 1)).")
                    .font(.title3.weight(.semibold))
            }
            Spacer()
            Text("Volume is weight × reps of working sets; warm-ups excluded, one-arm and one-leg work counted twice. Estimated max uses the Epley formula.")
                .font(.footnote)
                .opacity(0.85)
        }
    }

    // MARK: - Text

    private var whaleLine: String {
        let whales = review.volume / YearInReview.blueWhaleLbs
        guard whales >= 0.5 else { return "One rep at a time." }
        let count = Int(whales.rounded())
        let words = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        let name = count < words.count ? words[count] : "\(count)"
        return "About the weight of \(name) blue whale\(count == 1 ? "" : "s"), one rep at a time."
    }

    static func pounds(_ v: Double) -> String {
        if v >= 1_000_000 {
            return (v / 1_000_000).formatted(.number.precision(.fractionLength(0...2))) + " million"
        }
        return number(Int(v))
    }

    static func number(_ v: Int) -> String { v.formatted(.number) }

    static func compact(_ v: Double) -> String {
        v >= 1000 ? "\(Int(v / 1000))k" : "\(Int(v))"
    }

    static func monthName(_ m: Int) -> String { Calendar.current.monthSymbols[m - 1] }
    static func shortMonth(_ m: Int) -> String { Calendar.current.shortMonthSymbols[m - 1] }
}

/// A loaded barbell in competition plate colours.
private struct BarbellShape: View {
    private let plates: [(CGFloat, CGFloat, Color)] = [
        (1.0, 16, Color(red: 0.84, green: 0.15, blue: 0.18)),
        (1.0, 15, Color(red: 0.12, green: 0.33, blue: 0.76)),
        (0.9, 13, Color(red: 0.96, green: 0.76, blue: 0.05)),
        (0.8, 11, Color(red: 0.12, green: 0.62, blue: 0.34)),
    ]

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            ZStack {
                Capsule().fill(.white.opacity(0.9)).frame(height: h * 0.07)
                HStack(spacing: 2) {
                    ForEach(plates.indices.reversed(), id: \.self) { plate($0, h) }
                    Spacer()
                    ForEach(plates.indices, id: \.self) { plate($0, h) }
                }
                .padding(.horizontal, geo.size.width * 0.08)
            }
        }
    }

    private func plate(_ i: Int, _ h: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(plates[i].2)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.black.opacity(0.4), lineWidth: 1.5))
            .frame(width: plates[i].1, height: h * plates[i].0)
    }
}
