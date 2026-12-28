import Combine
import Foundation
import Observation
import SwiftData
import SwiftUI

/// A video on one of the days it was watched, as History shows it. Its own copy of what's shown, not the
/// library's record: a page can hold thousands of these, and they're made off the main thread.
struct HistoryEntry: Identifiable, Equatable, Sendable {
    let id: String
    let videoId: String
    let title: String
    let author: String?
    let channelId: String?
    let lengthSeconds: Int?
    /// Where it was left, in seconds.
    let position: Double
    let day: Date
    /// When, that day (the last time).
    let at: Date
    /// Time spent on it that day, where it was measured.
    let seconds: Double
    /// The latest day: where it was left belongs to this one.
    let isLatest: Bool

    init(_ record: WatchRecord, day: Date, at: Date, seconds: Double, isLatest: Bool) {
        id = "\(record.videoId)@\(Int(day.timeIntervalSince1970))"
        videoId = record.videoId
        title = record.title
        author = record.author
        channelId = record.channelId
        lengthSeconds = Incoming.length(record.lengthSeconds)
        position = Incoming.time(record.position)
        self.day = day
        self.at = at
        self.seconds = Incoming.time(seconds)
        self.isLatest = isLatest
    }

    var summary: VideoSummary {
        VideoSummary(id: videoId, title: title, author: author, channelId: channelId,
                     duration: lengthSeconds.map(formatDuration), thumbnail: thumbnailURL(for: videoId),
                     views: nil, published: nil, publishedDate: nil)
    }

    /// To open it from where it's listed as played before (see `VideoSummary.asPlayed`).
    var asPlayed: VideoSummary {
        var video = summary
        video.asPlayed = true
        return video
    }

    /// 0...1, or nil when the length is unknown.
    var progress: Double? {
        guard let length = lengthSeconds, length > 0 else { return nil }
        return min(max(position / Double(length), 0), 1)
    }
    var isFinished: Bool { Watched.isFinished(progress: progress, length: lengthSeconds) }
    var isInProgress: Bool { Watched.isInProgress(progress: progress, length: lengthSeconds) }
    /// Started, not finished, and not a Short.
    var isResumable: Bool { isInProgress && !ShortVideos.contains(videoId) }

    /// "12 min", "1 hr 5 min"; nil under a minute or unmeasured.
    var spentText: String? {
        guard seconds >= 60 else { return nil }
        let minutes = Int(seconds / 60)
        return minutes < 60 ? "\(minutes) min" : minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
    }

    /// The same, said in full: "1 hour, 5 minutes".
    var spentSpoken: String? {
        guard seconds >= 60 else { return nil }
        return Duration.seconds(Int(seconds / 60) * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }

    /// "Watched 12 min"; nil under a minute or unmeasured.
    var watchedText: String? { spentText.map { "Watched \($0)" } }
}

/// History as days, newest first, each with what was watched that day.
struct HistoryList: Equatable, Sendable {
    struct Day: Equatable, Sendable {
        let day: Date
        var entries: [HistoryEntry]
    }

    private(set) var days: [Day] = []
    /// Different videos.
    private(set) var videoCount = 0

    var isEmpty: Bool { days.isEmpty }

    init() {}

    init(_ entries: [HistoryEntry]) {
        for entry in entries.sorted(by: Self.isBefore) {
            if days.last?.day == entry.day { days[days.count - 1].entries.append(entry) } else { days.append(Day(day: entry.day, entries: [entry])) }
            if entry.isLatest { videoCount += 1 }
        }
    }

    private static func isBefore(_ a: HistoryEntry, _ b: HistoryEntry) -> Bool { (a.at, a.id) > (b.at, b.id) }

    /// These videos as they are now (none for one that's gone), the rest as they were.
    mutating func replace(_ videos: Set<String>, with entries: [HistoryEntry]) {
        remove { videos.contains($0.videoId) }
        for entry in entries {
            if entry.isLatest { videoCount += 1 }
            // (What changes is nearly always today's: looked for from the top.)
            guard let at = days.firstIndex(where: { $0.day <= entry.day }) else { days.append(Day(day: entry.day, entries: [entry])); continue }
            guard days[at].day == entry.day else { days.insert(Day(day: entry.day, entries: [entry]), at: at); continue }
            let place = days[at].entries.firstIndex { Self.isBefore(entry, $0) } ?? days[at].entries.count
            days[at].entries.insert(entry, at: place)
        }
    }

    mutating func remove(_ isGone: (HistoryEntry) -> Bool) {
        for index in days.indices where days[index].entries.contains(where: isGone) {
            days[index].entries.removeAll { entry in
                guard isGone(entry) else { return false }
                if entry.isLatest { videoCount -= 1 }
                return true
            }
        }
        days.removeAll { $0.entries.isEmpty }
    }

    func matching(_ query: String) -> HistoryList {
        var found = HistoryList()
        for day in days {
            let entries = day.entries.filter { ListSearch.matches(query, title: $0.title, author: $0.author) }
            guard !entries.isEmpty else { continue }
            found.days.append(Day(day: day.day, entries: entries))
            found.videoCount += entries.count(where: \.isLatest)
        }
        return found
    }
}

/// "Today", "Yesterday", "Friday 27 November". Each is written once and kept until the day or the language changes:
/// a long History has hundreds, and named every one again each time the page was drawn.
@MainActor
enum DayNames {
    private static var names: [Date: String] = [:]
    private static var today = Date.distantPast
    private static var language = ""

    static func name(of day: Date, now: Date = .now) -> String {
        let calendar = Calendar.current, start = calendar.startOfDay(for: now), locale = Locale.current.identifier
        if start != today || locale != language { (names, today, language) = ([:], start, locale) }
        if let name = names[day] { return name }
        let name = written(day, today: start, calendar: calendar)
        names[day] = name
        return name
    }

    private static func written(_ day: Date, today: Date, calendar: Calendar) -> String {
        if calendar.isDate(day, inSameDayAs: today) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }
        // With the year once it isn't this one: "Friday 27 November" comes round every few years.
        if calendar.component(.year, from: day) != calendar.component(.year, from: today) {
            return day.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

extension LibraryMaintenance {
    /// All of a profile's History. (Thousands of records: on this worker, never the main thread.)
    func historyList(profile: String) -> HistoryList {
        let records = (try? modelContext.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile },
                                                                            sortBy: [SortDescriptor(\.lastWatched, order: .reverse)]))) ?? []
        return HistoryList(Self.historyEntries(of: records, days: historyDays(profile: profile)))
    }

    /// The newest of it, at once, to open the page with while the rest is read.
    func historyStart(profile: String, limit: Int = 300) -> HistoryList {
        var descriptor = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile }, sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        descriptor.fetchLimit = limit
        let records = (try? modelContext.fetch(descriptor)) ?? []
        guard let oldest = records.last?.lastWatched else { return HistoryList() }
        // (Only as far back as it goes: what's from before that comes with the rest.)
        var entries = Self.historyEntries(of: records, days: historyDays(profile: profile, videos: Set(records.map(\.videoId))))
        if records.count == limit { entries.removeAll { $0.at < oldest } }
        return HistoryList(entries)
    }

    /// The same for the videos of these History records alone: which they are, and their days.
    func historyEntries(changed: Set<PersistentIdentifier>, profile: String) -> (videos: Set<String>, entries: [HistoryEntry]) {
        let touched = (try? modelContext.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { changed.contains($0.persistentModelID) && $0.profileId == profile }))) ?? []
        let ids = Set(touched.map(\.videoId))
        guard !ids.isEmpty else { return ([], []) }
        // (Every copy of each: another device's may not have been made one with this yet.)
        let copies = (try? modelContext.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { ids.contains($0.videoId) && $0.profileId == profile },
                                                                           sortBy: [SortDescriptor(\.lastWatched, order: .reverse)]))) ?? []
        return (ids, Self.historyEntries(of: copies, days: historyDays(profile: profile, videos: ids)))
    }

    /// A row for each day a video was watched: the days in the log, and the day its record has for it.
    /// `records`: newest first (one row a video and day, even while there are two copies of it).
    private static func historyEntries(of records: [WatchRecord], days: [String: [HistoryDay]]) -> [HistoryEntry] {
        let calendar = Calendar.current
        var all: [HistoryEntry] = []
        all.reserveCapacity(records.count)
        var seen = Set<String>()
        var dayStart = Date.distantFuture, dayEnd = Date.distantFuture
        for record in records where seen.insert(record.videoId).inserted {
            let logged = days[record.videoId] ?? []
            // The later of the record's time and the log's newest sitting: from another device the sitting
            // can arrive before History's own copy is brought up to date, and that day mustn't go missing.
            let at = max(record.lastWatched, logged.first?.at ?? .distantPast)
            // (Newest first: where a day starts is worked out once a day.)
            if at < dayStart || at >= dayEnd {
                dayStart = calendar.startOfDay(for: at)
                dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
            }
            let latest = dayStart
            all.append(HistoryEntry(record, day: latest, at: at, seconds: logged.first { $0.day == latest }?.seconds ?? 0, isLatest: true))
            for earlier in logged where earlier.day < latest {
                all.append(HistoryEntry(record, day: earlier.day, at: earlier.at, seconds: earlier.seconds, isLatest: false))
            }
        }
        return all
    }
}

/// What History shows, kept up to date beside the library.
///
/// The page used to hold every record and work its rows out again on the main thread after each save, also
/// while a video opened from it played on top: with a long history, a dropped frame or more every half
/// minute. Now they're made on the background worker, only the videos that changed are made again, and
/// nothing is done while no History page is in front (what changed meanwhile is caught up on as it returns).
@MainActor @Observable
final class HistoryModel {
    static let shared = HistoryModel()

    private(set) var list = HistoryList()
    /// Read at least once: before that, an empty list says nothing.
    private(set) var isLoaded = false
    /// All of it read, not only the newest (see `historyStart`).
    private(set) var isWhole = false
    /// Bumped with every change to the list, for what's worked out from it.
    private(set) var serial = 0

    @ObservationIgnored private var profile = ""
    @ObservationIgnored private var pending = NotificationCenter.HistoryChange.all
    @ObservationIgnored private var showing: Set<UUID> = []
    @ObservationIgnored private var working: Task<Void, Never>?
    @ObservationIgnored private var listening: [AnyCancellable] = []
    /// Bumped when rows are taken out by hand: a reading begun before that is made again.
    @ObservationIgnored private var edits = 0

    /// A History page came in front, or left.
    func page(_ id: UUID, isShowing: Bool) {
        if listening.isEmpty {
            NotificationCenter.historyChanged.sink { [weak self] change in self?.note(change) }.store(in: &listening)
            // (Once the interface has an import too: the log's days come with it.)
            NotificationCenter.default.publisher(for: CloudSync.didSettle).receive(on: DispatchQueue.main).sink { [weak self] _ in self?.note(.all) }.store(in: &listening)
            // (Days begin and end elsewhere in another time zone.)
            NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: DispatchQueue.main).sink { [weak self] _ in self?.note(.all) }.store(in: &listening)
        }
        if isShowing { showing.insert(id) } else { showing.remove(id) }
        if profile != Profiles.currentId {
            profile = Profiles.currentId
            list = HistoryList()
            isLoaded = false
            isWhole = false
            serial += 1
            edits += 1
            pending = .all
        }
        catchUp()
    }

    private func note(_ change: NotificationCenter.HistoryChange) {
        pending = pending.and(change)
        catchUp()
    }

    private func catchUp() {
        guard working == nil, !showing.isEmpty, pending != .none else { return }
        working = Task {
            while pending != .none, !showing.isEmpty {
                // (An import saves again and again: read once it has settled.)
                if isLoaded { try? await Task.sleep(for: .milliseconds(400)) }
                let change = pending, began = edits, profile = profile
                pending = .none
                let worker = await LibraryMaintenance.background()
                let made: HistoryList
                switch change {
                case .none: continue
                case .entries(let ids) where isWhole:
                    let (videos, entries) = await worker.historyEntries(changed: ids, profile: profile)
                    guard !videos.isEmpty else { continue }
                    let before = list
                    made = await Task.detached(priority: .userInitiated) {
                        var list = before
                        list.replace(videos, with: entries)
                        return list
                    }.value
                default:
                    if !isLoaded {
                        let start = await worker.historyStart(profile: profile)
                        if began == edits, profile == self.profile { show(start) }
                    }
                    made = await worker.historyList(profile: profile)
                }
                // Rows were taken out, or the profile changed, while it was read: read again as things are.
                guard began == edits, profile == self.profile else { pending = .all; continue }
                if !isWhole { isWhole = true }
                show(made)
            }
            working = nil
        }
    }

    private func show(_ new: HistoryList) {
        let first = !isLoaded
        guard new != list || first else { return }
        // (Set before it's said to be loaded, so an empty page is never drawn in between.)
        if first || !isWhole { list = new; isLoaded = true } else { withAnimation(.smooth) { list = new } }
        serial += 1
    }

    /// Waits for all of it. What's taken out depends on a video's other days: judged by the newest alone, one
    /// watched long ago too would look as if this were its only day, and lose them all.
    func whole() async {
        guard !isWhole else { return }
        // (Counts as a page, so it's read to the end even if the last one is left meanwhile.)
        let waiting = UUID(), profile = profile
        showing.insert(waiting)
        defer { showing.remove(waiting) }
        catchUp()
        while !isWhole, profile == self.profile { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Taken out by hand: gone from the page at once (the library follows).
    func remove(_ ids: Set<String>) {
        edits += 1
        list.remove { ids.contains($0.id) }
        serial += 1
    }

    func clear() {
        edits += 1
        list = HistoryList()
        serial += 1
    }

    /// Every day each of these videos was watched, newest first.
    func days(of videos: Set<String>) -> [String: [HistoryEntry]] {
        var found: [String: [HistoryEntry]] = [:]
        for day in list.days { for entry in day.entries where videos.contains(entry.videoId) { found[entry.videoId, default: []].append(entry) } }
        return found
    }
}
