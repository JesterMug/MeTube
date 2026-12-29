#if !os(tvOS)
import SwiftUI

/// A week of watching, worked out from History: how many videos each day, and for how long.
struct WatchedWeek: Equatable {
    struct Day: Identifiable, Equatable {
        let date: Date
        var seconds: Double = 0
        var count = 0
        var id: Date { date }
    }

    let start: Date
    let days: [Day]
    let seconds: Double
    /// The week before, up to the same day and time (all of it for a week that's over).
    let secondsBefore: Double

    static func start(of date: Date, calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    init(start: Date, in list: HistoryList, now: Date = .now, calendar: Calendar = .current) {
        self.start = start
        let end = calendar.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86_400)
        let before = calendar.date(byAdding: .day, value: -7, to: start) ?? start.addingTimeInterval(-7 * 86_400)
        // (Newest first: only as far back as the week before.)
        let near = list.days.drop { $0.day >= end }.prefix { $0.day >= before }
        let counted = near.map { day in (day.day, day.entries.filter { !ShortVideos.contains($0.videoId) }) }
        let byDay = Dictionary(counted, uniquingKeysWith: { first, _ in first })
        days = (0..<7).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
            var day = Day(date: date)
            guard let entries = byDay[date], !entries.isEmpty else { return day }
            day.seconds = entries.reduce(0) { $0 + $1.seconds }
            day.count = entries.count
            return day
        }
        seconds = days.reduce(0) { $0 + $1.seconds }
        let sofar = before.addingTimeInterval(min(now, end).timeIntervalSince(start))
        secondsBefore = counted.lazy.filter { $0.0 < start }.flatMap(\.1).filter { $0.at < sofar }.reduce(0) { $0 + $1.seconds }
    }

    /// "40 min more than last week", once there's a week to compare with.
    var comparison: String? {
        guard secondsBefore >= 60 else { return nil }
        let difference = seconds - secondsBefore
        if abs(difference) < 5 * 60 { return "about the same as the week before" }
        return "\(Self.length(abs(difference))) \(difference > 0 ? "more" : "less") than the week before"
    }

    /// "1 hr 26 min"
    static func length(_ seconds: Double) -> String { playlistLength(Int(seconds), more: false) }
}

/// The head of History: its name, and a week of it as a bar for each day, to pick one from.
struct HistoryWeekHeader: View {
    let week: WatchedWeek
    /// How much there is of it in all: "1,204 videos".
    let total: String
    @Binding var day: Date
    var isCompact = false
    /// Nil where there's nothing further that way.
    let earlier: (() -> Void)?
    let later: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 16 : 22) {
            let layout = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(alignment: .lastTextBaseline, spacing: 18))
            layout {
                Text("History")
                    #if os(macOS)
                    .font(.system(size: 44, weight: .bold)).tracking(-1.2)
                    #else
                    .font(.largeTitle.weight(.bold)).tracking(-0.8)
                    #endif
                    .accessibilityAddTraits(.isHeader)
                Text(total).font(.subheadline.monospacedDigit()).foregroundStyle(.muted).contentTransition(.numericText())
            }
            .lineLimit(1)
            card
        }
        .feels(.tick, trigger: day)
    }

    private var card: some View {
        Group {
            if isCompact {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 12) { sums.frame(maxWidth: .infinity, alignment: .leading); arrows }
                    WeekBars(week: week, day: $day, room: 124, bar: 34)
                }
                .padding(18)
            } else {
                HStack(alignment: .bottom, spacing: 36) {
                    VStack(alignment: .leading, spacing: 0) { sums; Spacer(minLength: 20); arrows }.frame(width: 216, alignment: .leading)
                    WeekBars(week: week, day: $day, room: 158, bar: 56)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(26)
            }
        }
        .background(.primary.opacity(0.08), in: .rect(cornerRadius: Corner.panel, style: .continuous))
    }

    private var sums: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.muted)
            // (Weeks brought in from elsewhere don't say how long anything was watched.)
            Text(week.seconds >= 60 ? WatchedWeek.length(week.seconds) : videoCount(week.days.reduce(0) { $0 + $1.count }))
                .font((isCompact ? Font.title : .largeTitle).weight(.bold).monospacedDigit()).tracking(-0.6)
                .lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            if let comparison = week.comparison {
                Text(comparison.prefix(1).uppercased() + comparison.dropFirst()).font(.footnote).foregroundStyle(.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var name: String {
        let calendar = Calendar.current, this = WatchedWeek.start(of: .now)
        if week.start == this { return "This Week" }
        if let last = calendar.date(byAdding: .day, value: -7, to: this), week.start == last { return "Last Week" }
        let end = calendar.date(byAdding: .day, value: 6, to: week.start) ?? week.start
        // (With its year when that isn't this one, as the days under it have.)
        let format = Date.IntervalFormatStyle.interval.day().month(.abbreviated)
        return (week.start..<end).formatted(calendar.isDate(week.start, equalTo: .now, toGranularity: .year) ? format : format.year())
    }

    private var arrows: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 8) {
                Button("Earlier Week", systemImage: "chevron.left") { earlier?() }.disabled(earlier == nil).help("The week before")
                // (There on the newest week too: it would take Earlier's place under the pointer.)
                Button("Later Week", systemImage: "chevron.right") { later?() }.disabled(later == nil).help("The week after")
            }
            .buttonStyle(RoundGlassStyle())
        }
    }
}

/// A bar for each day, as tall as the time watched, with the picked one lit and its time over it.
private struct WeekBars: View {
    let week: WatchedWeek
    @Binding var day: Date
    /// The tallest bar's height, and how wide they are.
    let room: CGFloat
    let bar: CGFloat
    /// They grow up from the foot as the page opens.
    @State private var isGrown = Motion.isReduced

    var body: some View {
        // (With no times known, as tall as there are videos.)
        let longest = week.days.map(\.seconds).max() ?? 0, isTimed = longest >= 60
        let most = isTimed ? longest : Double(max(week.days.map(\.count).max() ?? 0, 1))
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(week.days.enumerated(), id: \.element.id) { place, each in
                let isChosen = each.date == day, isEmpty = each.count == 0
                let height = isEmpty ? 4 : max(9, room * CGFloat((isTimed ? each.seconds : Double(each.count)) / most))
                Button { withAnimation(.click) { day = each.date } } label: {
                    VStack(spacing: 7) {
                        // (A day brought in from elsewhere has no times.)
                        Text(isTimed && each.seconds >= 1 ? Self.short(each.seconds) : videoCount(each.count))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .fixedSize()
                            // (It takes no room of its own: every bar has one, seen or not, and the seven stay even.)
                            .frame(width: 0)
                            .opacity(isChosen && !isEmpty ? 1 : 0)
                            .scaleEffect(isChosen ? 1 : 0.7, anchor: .bottom)
                        RoundedRectangle(cornerRadius: min(bar * 0.28, height / 2), style: .continuous)
                            .fill(isChosen ? AnyShapeStyle(Color.ink) : AnyShapeStyle(.primary.opacity(isEmpty ? 0.12 : 0.2)))
                            .frame(maxWidth: bar)
                            .frame(height: height)
                            .scaleEffect(y: isGrown ? 1 : 0.05, anchor: .bottom)
                            .animation(.click.delay(Double(place) * 0.04), value: isGrown)
                        Text(each.date, format: .dateTime.weekday(.abbreviated))
                            .font(.footnote.weight(isChosen ? .bold : .medium))
                            .foregroundStyle(isChosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.muted))
                            .opacity(isEmpty && !isChosen ? 0.6 : 1)
                    }
                    .padding(.horizontal, 3)
                    // (Its whole column is pressed, however short the bar.)
                    .frame(maxWidth: .infinity, minHeight: room + 46, alignment: .bottom)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(isEmpty)
                .accessibilityLabel(each.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                .accessibilityValue(isEmpty ? "Nothing watched" : [videoCount(each.count), each.seconds >= 60 ? WatchedWeek.length(each.seconds) : nil].compactMap { $0 }.joined(separator: ", "))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        // (Seven across: the words grow as far as there's room for, and VoiceOver says them in full.)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .animation(.click, value: week.start)
        .onAppear { isGrown = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The week, a bar for each day")
    }

    /// "1h 26m": short enough to stand over a bar.
    private static func short(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        return minutes < 1 ? "<1m" : minutes < 60 ? "\(minutes)m" : minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }
}
#endif
