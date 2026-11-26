import Foundation
import SwiftData

// The yearly (and monthly) recap: worked out on the device from the watch log, nothing sent anywhere.
// `LibraryMaintenance.recap(for:profile:)` builds a `Recap` on the background context; the story
// views only draw it.

/// The stretch of time a recap covers.
enum RecapPeriod: Hashable, Sendable, Identifiable, Comparable {
    case year(Int)
    case month(year: Int, month: Int)

    var id: String {
        switch self {
        case .year(let year): "\(year)"
        case .month(let year, let month): "\(year)-\(month)"
        }
    }

    var year: Int {
        switch self {
        case .year(let year), .month(let year, _): year
        }
    }

    var isYear: Bool {
        if case .year = self { true } else { false }
    }

    /// The period containing `date`.
    static func year(of date: Date, calendar: Calendar = .current) -> RecapPeriod { .year(calendar.component(.year, from: date)) }
    static func month(of date: Date, calendar: Calendar = .current) -> RecapPeriod {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return .month(year: parts.year ?? 1970, month: parts.month ?? 1)
    }

    func interval(in calendar: Calendar = .current) -> DateInterval {
        let start: DateComponents, unit: Calendar.Component
        switch self {
        case .year(let year): (start, unit) = (DateComponents(year: year, month: 1, day: 1), .year)
        case .month(let year, let month): (start, unit) = (DateComponents(year: year, month: month, day: 1), .month)
        }
        let date = calendar.date(from: start) ?? .distantPast
        return calendar.dateInterval(of: unit, for: date) ?? DateInterval(start: date, duration: 0)
    }

    /// The one before, for "more than last year".
    var previous: RecapPeriod {
        switch self {
        case .year(let year): .year(year - 1)
        case .month(let year, let month): month == 1 ? .month(year: year - 1, month: 12) : .month(year: year, month: month - 1)
        }
    }

    /// "2026", "November 2026".
    var title: String {
        switch self {
        case .year(let year): String(year)
        case .month: interval().start.formatted(.dateTime.month(.wide).year())
        }
    }

    /// "this year", "November".
    var shortTitle: String {
        switch self {
        case .year: "this year"
        case .month: interval().start.formatted(.dateTime.month(.wide))
        }
    }

    static func < (lhs: RecapPeriod, rhs: RecapPeriod) -> Bool {
        lhs.interval().start < rhs.interval().start
    }
}

struct RecapChannel: Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let avatarURL: String?
    /// Time known to have been spent on it (watched in KoTube, or a position an import carried).
    let seconds: Double
    let videos: Int
    /// What it's ranked by: `seconds`, plus an estimate for viewings an import brought in without a
    /// time (YouTube history says what was watched, not for how long).
    var weight: Double = 0
    /// Different days it was watched on.
    var days: Int = 0
}

struct RecapVideo: Sendable, Hashable, Identifiable {
    let id: String
    let title: String
    let channelName: String?
    let seconds: Double
    let sittings: Int
    let lengthSeconds: Int?
    /// What it's ranked by (see `RecapChannel.weight`).
    var weight: Double = 0

    var summary: VideoSummary {
        VideoSummary(id: id, title: title, author: channelName, channelId: nil, duration: lengthSeconds.map(formatDuration),
                     thumbnail: thumbnailURL(for: id), views: nil, published: nil)
    }
}

/// A month of a year, or a day of a month, for the rhythm chart.
struct RecapBucket: Sendable, Hashable, Identifiable {
    let id: Int
    let label: String
    let seconds: Double
}

struct RecapDay: Sendable, Hashable {
    let date: Date
    let seconds: Double
    let videos: Int
}

/// What a period looked like. Everything a story card shows, precomputed.
struct Recap: Sendable {
    let period: RecapPeriod
    /// Time actually watched (imported viewings without a duration count as viewings, not time).
    let totalSeconds: Double
    /// The period before, when there's anything logged in it.
    let previousSeconds: Double?
    let sittings: Int
    let videoCount: Int
    let channelCount: Int
    let daysWatched: Int
    /// Days in the period so far.
    let daysInPeriod: Int
    let longestStreak: Int
    let biggestDay: RecapDay?
    let topChannels: [RecapChannel]
    let topVideos: [RecapVideo]
    /// Viewings started in each hour of each weekday: index `(weekday - 1) * 24 + hour` (weekday as
    /// `Calendar` counts it, 1 = Sunday).
    let clock: [Int]
    let buckets: [RecapBucket]
    /// Of the videos with a known length, the share watched (nearly) to the end.
    let finishRate: Double?
    let longestSitting: RecapVideo?
    let skippedSeconds: Double
    /// A cautious guess at what YouTube would have shown: one ad before most videos, and one every ten
    /// minutes into long ones.
    /// Ads you'd likely have seen had the videos watched in KoTube been watched on YouTube. Imported
    /// history isn't counted: it *was* watched on YouTube, ads and all.
    let estimatedAds: Int
    /// Watched in KoTube itself (measured as it played), as opposed to brought in from YouTube history,
    /// FreeTube or older history.
    let appSeconds: Double
    let appViewings: Int
    /// Viewings an import brought in (YouTube history, FreeTube), and how many different videos.
    let importedViewings: Int
    let importedVideos: Int
    /// The first time anything was watched in KoTube (any period), for "watching in KoTube since…".
    let kotubeSince: Date?
    /// Everything's ranking weight together (see `RecapChannel.weight`), for shares of your watching.
    let totalWeight: Double
    let newChannels: [RecapChannel]
    let likes: Int
    let watchLaterAdded: Int
    let watchLaterBacklog: Int
    let watchLaterBacklogSeconds: Int
    let shortsHidden: Bool
    /// Typical length of what you watched, in seconds (videos whose length is known).
    let averageLength: Double
    let personality: RecapPersonality
    let runnerUp: RecapPersonality?

    /// Enough to be worth a story (a couple of videos on a quiet day isn't a recap yet).
    var hasEnough: Bool { videoCount >= 3 && (totalSeconds >= 600 || sittings >= 10) }

    /// Some of the period's watching came from an import, so the story says which part was KoTube.
    var hasImported: Bool { importedViewings > 0 }

    /// Share of the period's viewings that happened in KoTube.
    var appShare: Double {
        let all = appViewings + importedViewings
        return all > 0 ? Double(appViewings) / Double(all) : 0
    }

    /// The hour viewings most often start in.
    var peakHour: Int? {
        let hours = (0..<24).map { hour in (0..<7).reduce(0) { $0 + clock[$1 * 24 + hour] } }
        guard let best = hours.indices.max(by: { hours[$0] < hours[$1] }), hours[best] > 0 else { return nil }
        return best
    }

    /// The weekday viewings most often start on (1 = Sunday).
    var peakWeekday: Int? {
        let days = (0..<7).map { day in clock[(day * 24)..<(day * 24 + 24)].reduce(0, +) }
        guard let best = days.indices.max(by: { days[$0] < days[$1] }), days[best] > 0 else { return nil }
        return best + 1
    }

    static let nightHours = [22, 23, 0, 1, 2, 3]
    static let morningHours = [5, 6, 7, 8]
    static let weekend = [1, 7]

    /// The share of viewings that started in these hours of these weekdays (1 = Sunday).
    static func share(of clock: [Int], hours: [Int], weekdays: [Int] = Array(1...7)) -> Double {
        let total = clock.reduce(0, +)
        guard total > 0 else { return 0 }
        let count = weekdays.reduce(0) { sum, day in sum + hours.reduce(0) { $0 + clock[(day - 1) * 24 + $1] } }
        return Double(count) / Double(total)
    }

    func share(hours: [Int], weekdays: [Int] = Array(1...7)) -> Double { Self.share(of: clock, hours: hours, weekdays: weekdays) }

    /// Change from the period before, as a fraction (0.25 = a quarter more).
    var change: Double? {
        guard let previousSeconds, previousSeconds >= 600, totalSeconds > 0 else { return nil }
        return totalSeconds / previousSeconds - 1
    }
}

/// A period that has anything logged, for the list of recaps.
struct RecapAvailability: Sendable, Hashable, Identifiable {
    let period: RecapPeriod
    let seconds: Double
    let viewings: Int
    var id: RecapPeriod { period }
}

/// Each profile's time in a period, for the household card.
struct RecapHouseholdEntry: Sendable, Hashable, Identifiable {
    let profileId: String
    let seconds: Double
    var id: String { profileId }
}

// MARK: Personality

/// A light-hearted read of how you watched, from simple rules (the same everywhere, no AI needed).
enum RecapPersonality: String, Sendable, CaseIterable {
    case nightOwl, earlyBird, deepDiver, loyalist, explorer, completionist, sampler, marathoner, weekender, regular

    var title: String {
        switch self {
        case .nightOwl: "The Night Owl"
        case .earlyBird: "The Early Bird"
        case .deepDiver: "The Deep Diver"
        case .loyalist: "The Loyalist"
        case .explorer: "The Explorer"
        case .completionist: "The Completionist"
        case .sampler: "The Sampler"
        case .marathoner: "The Marathoner"
        case .weekender: "The Weekender"
        case .regular: "The Regular"
        }
    }

    var symbol: String {
        switch self {
        case .nightOwl: "moon.stars.fill"
        case .earlyBird: "sunrise.fill"
        case .deepDiver: "water.waves"
        case .loyalist: "heart.fill"
        case .explorer: "safari.fill"
        case .completionist: "checkmark.seal.fill"
        case .sampler: "square.grid.3x3.fill"
        case .marathoner: "flame.fill"
        case .weekender: "sofa.fill"
        case .regular: "cup.and.saucer.fill"
        }
    }

    /// A short trait, for "with a streak of …".
    var trait: String {
        switch self {
        case .nightOwl: "a late-night streak"
        case .earlyBird: "an early-morning habit"
        case .deepDiver: "a taste for long videos"
        case .loyalist: "a clear favourite"
        case .explorer: "a wandering eye"
        case .completionist: "a habit of finishing things"
        case .sampler: "a quick trigger finger"
        case .marathoner: "serious stamina"
        case .weekender: "a weekend ritual"
        case .regular: "a steady rhythm"
        }
    }
}

extension LibraryMaintenance {
    /// The recap for one profile and period. Reads only that period's log (and the one before, for the
    /// comparison), so it stays quick even with years of history.
    func recap(for period: RecapPeriod, profile: String, now: Date = .now) -> Recap {
        let calendar = Calendar.current
        let interval = period.interval(in: calendar)
        let sessions = sessions(profile: profile, in: interval)
        let previousInterval = period.previous.interval(in: calendar)
        let previous = self.sessions(profile: profile, in: previousInterval)

        // A viewing an import brought in without a time counts, for ranking only, as a typical sitting
        // of yours (or the video's length, if shorter): enough that a channel watched mostly on YouTube
        // still places, never enough to invent hours that weren't measured.
        let typicalSitting = Self.typicalSitting(in: sessions)

        // Per video and per channel.
        var videos: [String: VideoTally] = [:]
        var channels: [String: (name: String, seconds: Double, weight: Double, videos: Set<String>, days: Set<Date>)] = [:]
        var days: [Date: (seconds: Double, videos: Set<String>)] = [:]
        var clock = [Int](repeating: 0, count: 7 * 24)
        var total = 0.0, skipped = 0.0, ads = 0
        var appSeconds = 0.0, appViewings = 0, importedViewings = 0
        var importedVideos: Set<String> = []
        var longest: WatchSession?
        for session in sessions {
            let seconds = max(0, session.seconds)
            let inApp = session.watchedInKoTube
            let weight = seconds > 0 || inApp ? seconds : min(typicalSitting, Double(session.lengthSeconds ?? .max))
            let day = calendar.startOfDay(for: session.startedAt)
            total += seconds
            skipped += max(0, session.skippedSeconds)
            if inApp {
                appSeconds += seconds
                appViewings += 1
                // An ad before a video you stayed with, then one per ten minutes of a long one.
                if seconds >= 30 {
                    ads += 1
                    if (session.lengthSeconds ?? 0) >= 8 * 60 { ads += Int(seconds / 600) }
                }
            } else {
                importedViewings += 1
                importedVideos.insert(session.videoId)
            }
            var video = videos[session.videoId] ?? VideoTally(title: session.title, channel: session.channelName, length: session.lengthSeconds)
            video.seconds += seconds
            video.weight += weight
            video.sittings += 1
            if video.title.isEmpty { video.title = session.title }
            if video.channel == nil { video.channel = session.channelName }
            if video.length == nil { video.length = session.lengthSeconds }
            videos[session.videoId] = video
            if let channelId = session.channelId, !channelId.isEmpty {
                var channel = channels[channelId] ?? (session.channelName ?? "", 0, 0, [], [])
                channel.seconds += seconds
                channel.weight += weight
                channel.videos.insert(session.videoId)
                channel.days.insert(day)
                if channel.name.isEmpty, let name = session.channelName { channel.name = name }
                channels[channelId] = channel
            }
            var dayTotal = days[day] ?? (0, [])
            dayTotal.seconds += seconds
            dayTotal.videos.insert(session.videoId)
            days[day] = dayTotal
            let parts = calendar.dateComponents([.weekday, .hour], from: session.startedAt)
            if let weekday = parts.weekday, let hour = parts.hour { clock[(weekday - 1) * 24 + hour] += 1 }
            if seconds > (longest?.seconds ?? 0) { longest = session }
        }

        let avatars = subscriptionAvatars(profile: profile)
        let topChannels = channels
            .map { RecapChannel(id: $0.key, name: $0.value.name, avatarURL: avatars[$0.key], seconds: $0.value.seconds,
                                videos: $0.value.videos.count, weight: $0.value.weight, days: $0.value.days.count) }
            .filter { !$0.name.isEmpty }
            .sorted { ($0.weight, $0.videos, $1.name) > ($1.weight, $1.videos, $0.name) }
        let rankedVideos = videos
            .map { RecapVideo(id: $0.key, title: $0.value.title, channelName: $0.value.channel, seconds: $0.value.seconds,
                              sittings: $0.value.sittings, lengthSeconds: $0.value.length, weight: $0.value.weight) }
            .filter { !$0.title.isEmpty }
            .sorted { ($0.weight, $0.sittings, $1.title) > ($1.weight, $1.sittings, $0.title) }

        // Finished: watched to within the last tenth (credits and end screens) across its sittings.
        let known = videos.values.filter { ($0.length ?? 0) > 0 && $0.seconds > 0 }
        let finished = known.filter { $0.seconds >= Double($0.length ?? 0) * 0.9 }.count
        let finishRate = known.count >= 3 ? Double(finished) / Double(known.count) : nil

        let sortedDays = days.keys.sorted()
        var streak = 0, best = 0
        var last: Date?
        for day in sortedDays {
            if let last, calendar.date(byAdding: .day, value: 1, to: last) == day { streak += 1 } else { streak = 1 }
            best = max(best, streak)
            last = day
        }
        let biggest = days.max { ($0.value.seconds, $0.value.videos.count) < ($1.value.seconds, $1.value.videos.count) }
            .map { RecapDay(date: $0.key, seconds: $0.value.seconds, videos: $0.value.videos.count) }

        let elapsedEnd = min(interval.end, max(interval.start, now))
        let daysInPeriod = max(1, (calendar.dateComponents([.day], from: interval.start, to: elapsedEnd).day ?? 0) + (elapsedEnd < interval.end ? 1 : 0))

        let longestSitting = longest.map { session in
            RecapVideo(id: session.videoId, title: session.title, channelName: session.channelName, seconds: session.seconds,
                       sittings: 1, lengthSeconds: session.lengthSeconds)
        }

        let library = libraryActivity(profile: profile, in: interval, avatars: avatars)
        let previousTotal = previous.reduce(0) { $0 + max(0, $1.seconds) }
        let viewings = sessions.count

        let totalWeight = channels.values.reduce(0) { $0 + $1.weight }
        let traits = RecapTraits(clock: clock, videoCount: videos.count, channelCount: channels.count,
                                 averageLength: Self.averageLength(of: Array(videos.values)),
                                 topChannelShare: totalWeight > 0 ? (topChannels.first?.weight ?? 0) / totalWeight : 0,
                                 finishRate: finishRate, longestStreak: best)
        let ranked = traits.ranked()

        return Recap(period: period, totalSeconds: total.rounded(), previousSeconds: previous.isEmpty ? nil : previousTotal,
                     sittings: viewings, videoCount: videos.count, channelCount: channels.count, daysWatched: days.count,
                     daysInPeriod: daysInPeriod, longestStreak: best, biggestDay: biggest,
                     topChannels: Array(topChannels.prefix(5)), topVideos: Array(rankedVideos.prefix(5)), clock: clock,
                     buckets: buckets(for: period, sessions: sessions, calendar: calendar), finishRate: finishRate,
                     longestSitting: (longestSitting?.seconds ?? 0) >= 60 ? longestSitting : nil,
                     skippedSeconds: skipped.rounded(), estimatedAds: ads,
                     appSeconds: appSeconds.rounded(), appViewings: appViewings, importedViewings: importedViewings,
                     importedVideos: importedVideos.count, kotubeSince: firstAppViewing(profile: profile), totalWeight: totalWeight,
                     newChannels: library.newChannels,
                     likes: library.likes, watchLaterAdded: library.watchLaterAdded,
                     watchLaterBacklog: library.backlog, watchLaterBacklogSeconds: library.backlogSeconds,
                     shortsHidden: !PlaybackPreferences.showShorts, averageLength: traits.averageLength,
                     personality: ranked.first ?? .regular, runnerUp: ranked.dropFirst().first)
    }

    /// One video's totals while the recap is worked out.
    struct VideoTally {
        var title: String
        var channel: String?
        var length: Int?
        var seconds = 0.0
        var weight = 0.0
        var sittings = 0
    }

    /// The middle length of a sitting watched in KoTube this period (ten minutes when there's too little
    /// to go on).
    nonisolated static func typicalSitting(in sessions: [WatchSession]) -> Double {
        let measured = sessions.filter { $0.source == WatchSession.measured && $0.seconds >= 30 }.map(\.seconds).sorted()
        guard measured.count >= 5 else { return 600 }
        return min(measured[measured.count / 2], 3600)
    }

    /// When this profile first watched something in KoTube (two one-row reads, whatever the log's size).
    private func firstAppViewing(profile: String) -> Date? {
        func earliest(_ source: String) -> Date? {
            var descriptor = FetchDescriptor<WatchSession>(
                predicate: #Predicate { $0.profileId == profile && $0.source == source && $0.seconds >= 10 },
                sortBy: [SortDescriptor(\.startedAt)])
            descriptor.fetchLimit = 1
            return (try? modelContext.fetch(descriptor))?.first?.startedAt
        }
        return [earliest(WatchSession.measured), earliest(WatchSession.fromHistory)].compactMap { $0 }.min()
    }

    /// Every year and month with anything logged for the profile, newest first.
    func recapAvailability(profile: String) -> [RecapAvailability] {
        var descriptor = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile })
        descriptor.propertiesToFetch = [\.sessionId, \.startedAt, \.seconds]
        let sessions = Self.unique((try? modelContext.fetch(descriptor)) ?? [])
        let calendar = Calendar.current
        var totals: [RecapPeriod: (seconds: Double, viewings: Int)] = [:]
        for session in sessions {
            for period in [RecapPeriod.year(of: session.startedAt, calendar: calendar), .month(of: session.startedAt, calendar: calendar)] {
                var entry = totals[period] ?? (0, 0)
                entry.seconds += max(0, session.seconds)
                entry.viewings += 1
                totals[period] = entry
            }
        }
        return totals.map { RecapAvailability(period: $0.key, seconds: $0.value.seconds, viewings: $0.value.viewings) }
            .sorted { $0.period > $1.period }
    }

    /// Every profile's watching time in a period.
    func recapHousehold(for period: RecapPeriod) -> [RecapHouseholdEntry] {
        let interval = period.interval()
        let start = interval.start, end = interval.end
        var descriptor = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.startedAt >= start && $0.startedAt < end })
        descriptor.propertiesToFetch = [\.sessionId, \.profileId, \.seconds]
        let sessions = Self.unique((try? modelContext.fetch(descriptor)) ?? [])
        let totals = Dictionary(grouping: sessions, by: \.profileId).mapValues { $0.reduce(0) { $0 + max(0, $1.seconds) } }
        return totals.map { RecapHouseholdEntry(profileId: $0.key, seconds: $0.value) }.sorted { $0.seconds > $1.seconds }
    }

    // MARK: Pieces

    private func sessions(profile: String, in interval: DateInterval) -> [WatchSession] {
        let start = interval.start, end = interval.end
        let descriptor = FetchDescriptor<WatchSession>(
            predicate: #Predicate { $0.profileId == profile && $0.startedAt >= start && $0.startedAt < end },
            sortBy: [SortDescriptor(\.startedAt)])
        return Self.unique((try? modelContext.fetch(descriptor)) ?? [])
    }

    /// One of each sitting. iCloud can deliver copies of an entry from several devices before
    /// `LibraryStore.mergeDuplicates` folds them together; counting them would inflate every figure.
    nonisolated static func unique(_ sessions: [WatchSession]) -> [WatchSession] {
        var best: [String: Int] = [:]
        for (index, session) in sessions.enumerated() {
            if let kept = best[session.sessionId], sessions[kept].seconds >= session.seconds { continue }
            best[session.sessionId] = index
        }
        let keep = Set(best.values)
        return sessions.indices.filter(keep.contains).map { sessions[$0] }
    }

    private func subscriptionAvatars(profile: String) -> [String: String] {
        let subscriptions = (try? modelContext.fetch(FetchDescriptor<Subscription>(predicate: #Predicate { $0.profileId == profile }))) ?? []
        return Dictionary(subscriptions.compactMap { sub in sub.avatarURL.map { (sub.channelId, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    /// Channels followed, videos liked and saved in the period: only what was done in KoTube. An import
    /// carries YouTube's own dates (or the day of the import), so counting it would make a whole
    /// subscription list "new finds" and every like on YouTube one of this year's.
    private func libraryActivity(profile: String, in interval: DateInterval, avatars: [String: String])
        -> (newChannels: [RecapChannel], likes: Int, watchLaterAdded: Int, backlog: Int, backlogSeconds: Int) {
        let start = interval.start, end = interval.end
        let imported = LegacyImports(profile: profile)
        let subscribed = ((try? modelContext.fetch(FetchDescriptor<Subscription>(
            predicate: #Predicate { $0.profileId == profile && $0.subscribedAt >= start && $0.subscribedAt < end },
            sortBy: [SortDescriptor(\.subscribedAt)]))) ?? [])
            .filter { $0.origin == nil && !imported.subscriptions.contains($0.channelId) }
        let followed = Self.withoutBatches(subscribed)
        let liked = Playlist.likedId, later = Playlist.watchLaterId
        func addedHere(to playlistId: String) -> Int {
            let items = (try? modelContext.fetch(FetchDescriptor<PlaylistItem>(
                predicate: #Predicate { $0.profileId == profile && $0.playlistId == playlistId && $0.addedAt >= start && $0.addedAt < end }))) ?? []
            return items.filter { $0.origin == nil && !imported.contains($0) }.count
        }
        let backlog = (try? modelContext.fetch(FetchDescriptor<PlaylistItem>(
            predicate: #Predicate { $0.profileId == profile && $0.playlistId == later }))) ?? []
        let channels = followed.map { RecapChannel(id: $0.channelId, name: $0.name, avatarURL: $0.avatarURL ?? avatars[$0.channelId], seconds: 0, videos: 0) }
        return (channels, addedHere(to: liked), addedHere(to: later), backlog.count, backlog.compactMap(\.lengthSeconds).reduce(0, +))
    }

    /// Leaves out subscriptions that arrived in a batch (five or more within a couple of seconds of each
    /// other): an import from before imports were marked, or a restored list, not channels found one
    /// by one.
    nonisolated static func withoutBatches(_ subscriptions: [Subscription]) -> [Subscription] {
        var kept: [Subscription] = []
        var run: [Subscription] = []
        func flush() {
            if run.count < 5 { kept += run }
            run = []
        }
        for subscription in subscriptions {  // in date order
            if let last = run.last, subscription.subscribedAt.timeIntervalSince(last.subscribedAt) > 2 { flush() }
            run.append(subscription)
        }
        flush()
        return kept
    }

    /// Months of a year, or days of a month.
    private func buckets(for period: RecapPeriod, sessions: [WatchSession], calendar: Calendar) -> [RecapBucket] {
        let unit: Calendar.Component = period.isYear ? .month : .day
        let count = period.isYear ? 12 : (calendar.range(of: .day, in: .month, for: period.interval(in: calendar).start)?.count ?? 30)
        var seconds = [Double](repeating: 0, count: count)
        for session in sessions {
            let index = calendar.component(unit, from: session.startedAt) - 1
            if seconds.indices.contains(index) { seconds[index] += max(0, session.seconds) }
        }
        let symbols = calendar.veryShortMonthSymbols
        return seconds.enumerated().map { index, value in
            RecapBucket(id: index, label: period.isYear ? symbols[index % symbols.count] : String(index + 1), seconds: value)
        }
    }

    /// Typical length of what you watched, in seconds (only videos whose length is known).
    private static func averageLength(of videos: [VideoTally]) -> Double {
        let lengths = videos.compactMap(\.length).filter { $0 > 0 }
        return lengths.isEmpty ? 0 : Double(lengths.reduce(0, +)) / Double(lengths.count)
    }
}

/// The measurements the personality is read from. Each personality scores how far past its own
/// threshold you went (1 = just there); the strongest wins, and "The Regular" is the fallback.
struct RecapTraits {
    let clock: [Int]
    let videoCount: Int
    let channelCount: Int
    let averageLength: Double
    let topChannelShare: Double
    let finishRate: Double?
    let longestStreak: Int

    private func share(hours: [Int], weekdays: [Int] = Array(1...7)) -> Double {
        Recap.share(of: clock, hours: hours, weekdays: weekdays)
    }

    func score(_ personality: RecapPersonality) -> Double {
        switch personality {
        case .nightOwl: share(hours: Recap.nightHours) / 0.3
        case .earlyBird: share(hours: Recap.morningHours) / 0.25
        case .deepDiver: averageLength / (25 * 60)
        case .loyalist: topChannelShare / 0.35
        case .explorer: videoCount >= 15 ? (Double(channelCount) / Double(videoCount)) / 0.6 : 0
        case .completionist: (finishRate ?? 0) / 0.7
        case .sampler: finishRate.map { (1 - $0) / 0.75 } ?? 0
        case .marathoner: Double(longestStreak) / 10
        case .weekender: share(hours: Array(0..<24), weekdays: Recap.weekend) / 0.5
        case .regular: 1
        }
    }

    /// Strongest first; only those past their threshold, and The Regular when none is.
    func ranked() -> [RecapPersonality] {
        let scored = RecapPersonality.allCases.filter { $0 != .regular }
            .map { ($0, score($0)) }
            .filter { $0.1 >= 1 }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
        return scored.isEmpty ? [.regular] : scored
    }
}


/// What a Google Takeout import on this device brought in before imports were marked on the items
/// themselves (`origin`), read from the import's own record of it.
struct LegacyImports {
    let subscriptions: Set<String>
    private let playlists: [String: Set<String>]
    private let importedAt: Date

    init(profile: String) {
        #if os(tvOS)
        subscriptions = []
        playlists = [:]
        importedAt = .distantPast
        #else
        let snapshot = TakeoutImporter.Snapshot.load(profile: profile)
        subscriptions = snapshot?.subscriptions ?? []
        playlists = snapshot?.playlists ?? [:]
        importedAt = snapshot?.importedAt ?? .distantPast
        #endif
    }

    func contains(_ item: PlaylistItem) -> Bool {
        item.addedAt < importedAt && playlists[item.playlistId]?.contains(item.videoId) == true
    }
}
