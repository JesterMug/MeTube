#if !os(tvOS)
import SwiftUI

/// A week of watching, worked out from History: each day's videos, and how long each was watched that day.
struct WatchedWeek: Equatable {
    struct Block: Identifiable, Equatable {
        let id: String
        let videoId: String
        let seconds: Double
    }

    struct Day: Identifiable, Equatable {
        let date: Date
        /// The longest watched, longest first, and how many more there were.
        var blocks: [Block] = []
        var more = 0
        var seconds: Double = 0
        var count = 0
        var id: Date { date }
    }

    let start: Date
    let days: [Day]
    let seconds: Double
    /// The week before, up to the same day and time (all of it for a week that's over).
    let secondsBefore: Double

    static let most = 7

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
            let longest = entries.sorted { ($0.seconds, $0.at) > ($1.seconds, $1.at) }
            day.blocks = longest.prefix(Self.most).map { Block(id: $0.id, videoId: $0.videoId, seconds: $0.seconds) }
            day.more = max(0, entries.count - Self.most)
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

/// The head of History: the day that's picked, and its week as a wall of what was watched, each picture as tall as the
/// time spent on it.
struct HistoryWeekHeader: View {
    let week: WatchedWeek
    let title: String
    @Binding var day: Date
    var isCompact = false
    /// Nil where there's nothing further that way.
    let earlier: (() -> Void)?
    let later: (() -> Void)?

    private var chosen: WatchedWeek.Day? { week.days.first { $0.date == day } }

    private var line: String {
        var parts: [String] = []
        if let chosen, chosen.seconds >= 60 { parts.append("\(WatchedWeek.length(chosen.seconds)) watched.") }
        if week.seconds >= 60 {
            let isThis = week.start == WatchedWeek.start(of: .now)
            parts.append("\(WatchedWeek.length(week.seconds)) \(isThis ? "this" : "that") week" + (week.comparison.map { ", \($0)" } ?? ""))
        }
        return parts.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 18 : 24) {
            HStack(alignment: .lastTextBaseline, spacing: 14) {
                Group {
                    if isCompact {
                        VStack(alignment: .leading, spacing: 5) { name; words }
                    } else {
                        // (Side by side where the whole of it fits, else the words under the day.)
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .lastTextBaseline, spacing: 18) { name; words.lineLimit(1) }
                            VStack(alignment: .leading, spacing: 5) { name; words }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                GlassEffectContainer(spacing: 4) { HStack(spacing: 8) {
                    Button("Earlier Week", systemImage: "chevron.left") { earlier?() }.disabled(earlier == nil).help("The week before")
                    // (There on the newest week too: it would take Earlier's place under the pointer.)
                    Button("Later Week", systemImage: "chevron.right") { later?() }.disabled(later == nil).help("The week after")
                }
                .buttonStyle(RoundGlassStyle()) }
            }
            WeekWall(week: week, day: $day, height: isCompact ? 190 : 290, gap: isCompact ? 5 : 10)
        }
        .feels(.tick, trigger: day)
    }

    private var name: some View {
        Text(title)
            #if os(macOS)
            .font(.system(size: 44, weight: .bold)).tracking(-1.2)
            #else
            .font(.largeTitle.weight(.bold)).tracking(-0.8)
            #endif
            .lineLimit(1).minimumScaleFactor(0.6)
            .contentTransition(.opacity)
            .accessibilityAddTraits(.isHeader)
    }

    private var words: some View { Text(line).font(.subheadline.monospacedDigit()).foregroundStyle(.muted).contentTransition(.numericText()) }
}

private struct WeekWall: View {
    let week: WatchedWeek
    @Binding var day: Date
    let height: CGFloat
    let gap: CGFloat
    @State private var width: CGFloat = 0
    /// The blocks grow up from the foot as the page opens.
    @State private var isGrown = Motion.isReduced
    private static let names: CGFloat = 26
    /// How much wider the day picked is. (iPhone's others are wide enough to press.)
    private var wide: CGFloat { gap < 8 ? 2.1 : 2.5 }

    var body: some View {
        // (Weeks brought in from elsewhere don't say how long anything was watched: there every video is as tall as the next.)
        let longest = week.days.map(\.seconds).max() ?? 0, isTimed = longest >= 60
        let most = isTimed ? longest : Double(max(week.days.map(\.blocks.count).max() ?? 0, 3))
        let unit = max(0, width - gap * 6) / (6 + wide)
        HStack(alignment: .bottom, spacing: gap) {
            ForEach(week.days.enumerated(), id: \.element.id) { place, each in
                let isChosen = each.date == day
                Button {
                    withAnimation(.soft) { day = each.date }
                } label: {
                    VStack(spacing: 4) {
                        DayBlocks(day: each, room: height - Self.names, most: most, isTimed: isTimed)
                            .opacity(isChosen ? 1 : 0.5)
                            .scaleEffect(y: isGrown ? 1 : 0.2, anchor: .bottom)
                            .opacity(isGrown ? 1 : 0)
                            .animation(.click.delay(Double(place) * 0.045), value: isGrown)
                        Text(each.date, format: .dateTime.weekday(.abbreviated))
                            .font(.footnote.weight(isChosen ? .bold : .medium))
                            .foregroundStyle(isChosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.muted))
                            .frame(height: Self.names - 6)
                    }
                    .frame(width: isChosen ? unit * wide : unit, height: height, alignment: .bottom)
                    .contentShape(Rectangle().inset(by: -gap / 2))
                }
                .buttonStyle(.plain)
                .disabled(each.count == 0)
                .accessibilityLabel(each.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                .accessibilityValue(each.count == 0 ? "Nothing watched" : "\(videoCount(each.count)), \(WatchedWeek.length(each.seconds))")
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        // (As wide as there's room for, not as its days were last made: it couldn't get narrower again.)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: height, alignment: .leading)
        // (Seven names across: they grow as far as there's room for, and VoiceOver says them in full.)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear { isGrown = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The week, a picture for every video")
    }
}

private struct DayBlocks: View {
    let day: WatchedWeek.Day
    let room: CGFloat
    /// The longest day's time (or with no times, the most videos in a day): as tall as there's room.
    let most: Double
    let isTimed: Bool
    private static let gap: CGFloat = 4, least: CGFloat = 12

    var body: some View {
        if day.blocks.isEmpty {
            Capsule().fill(.primary.opacity(0.14)).frame(height: 6)
        } else {
            let heights = heights
            VStack(spacing: Self.gap) {
                if day.more > 0 {
                    Text("+\(day.more)").font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(.muted).lineLimit(1).frame(height: 14)
                }
                ForEach(day.blocks.enumerated(), id: \.element.id) { place, block in
                    Color.clear
                        .overlay {
                            RemoteImage(url: URL(string: thumbnailURL(for: block.videoId)), maxPixels: 480, trimsBars: true) { Rectangle().fill(.quaternary) }
                                .scaledToFill()
                        }
                        .frame(height: heights[place])
                        .clipShape(.rect(cornerRadius: min(Corner.picture, heights[place] / 2.4), style: .continuous))
                }
            }
        }
    }

    /// As tall as the time spent on each, none too thin to be seen, and never more than there's room for.
    private var heights: [CGFloat] {
        let space = room - Self.gap * CGFloat(day.blocks.count - 1) - (day.more > 0 ? 14 + Self.gap : 0)
        var heights: [CGFloat] = day.blocks.map { max(Self.least, space * CGFloat((isTimed ? $0.seconds : 1) / most)) }
        let total = heights.reduce(0, +)
        if total > space { heights = heights.map { $0 * space / total } }
        return heights
    }
}
#endif
