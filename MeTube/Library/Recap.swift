import Foundation
import SwiftData

// The yearly (and monthly) recap, worked out from the watch log.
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
    /// Its most-watched video in the period (what the story plays under this channel's card).
    var topVideo: RecapVideo? = nil
    /// The titles of its most-watched videos, a few (for saying what the channel is about).
    var titles: [String] = []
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

/// The period's music: songs played in YouTube Music (imported) or recognised among what was watched.
struct RecapMusic: Sendable, Hashable {
    /// Time known to have been spent listening (imported plays carry no time).
    let seconds: Double
    let plays: Int
    /// Different songs.
    let songs: Int
    let topSongs: [RecapVideo]
    /// The artists behind them: `videos` is how many different songs, `days` how many days.
    let topArtists: [RecapChannel]
    /// Music's share of all the period's watching (by ranking weight).
    let share: Double

    /// The song played most, when it was played more than a couple of times.
    var onRepeat: RecapVideo? {
        topSongs.max { $0.sittings < $1.sittings }.flatMap { $0.sittings >= 3 ? $0 : nil }
    }
}

/// The period's podcasts: long episodes from shows that say they are one.
struct RecapPodcasts: Sendable, Hashable {
    let seconds: Double
    /// Different episodes.
    let episodes: Int
    let topShows: [RecapChannel]
    /// The episode listened to for longest in one go.
    let longest: RecapVideo?
    let share: Double
}

/// The most videos from one channel in a single day.
struct RecapBinge: Sendable, Hashable {
    let channel: RecapChannel
    let date: Date
    let videos: Int
    let seconds: Double
}

/// A top-five channel that only turned up part way through the period.
struct RecapNewcomer: Sendable, Hashable {
    let name: String
    /// The first day it was watched in the period.
    let since: Date
}

/// The first thing watched in the period, and when.
struct RecapFirst: Sendable, Hashable {
    let video: RecapVideo
    let date: Date
}

/// A top channel watched since long before the period.
struct RecapLongtime: Sendable, Hashable {
    let name: String
    let since: Date
}

/// A year that began on one channel and ended on another.
struct RecapShift: Sendable, Hashable {
    let from: String
    let to: String
}

/// What a period looked like. Everything a story card shows, precomputed.
/// A subject of the period, from what its videos are about.
struct RecapInterest: Sendable, Hashable {
    let name: String
    /// Against the strongest, 0…1.
    let weight: Double
    /// The one most watched.
    let video: String
}

struct Recap: Sendable {
    let period: RecapPeriod
    /// Time watched: measured in KoTube and FreeTube, estimated from each video's length for viewings
    /// a YouTube import brought in without a time (see `WatchSession.countedSeconds`).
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
    /// The same as watches, for shares: a long video come back to over a week is one, as an imported one is.
    var appWatches = 0
    var importedWatches = 0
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
    /// The third trait past its threshold, when there is one.
    var alsoTrait: RecapPersonality? = nil
    /// The share of viewings that were of something already watched in the period.
    var repeatShare: Double = 0
    /// Present when there was enough music to tell apart: then the top channels and videos above
    /// leave it out, and it has a card of its own.
    var music: RecapMusic? = nil
    var podcasts: RecapPodcasts? = nil
    var binge: RecapBinge? = nil
    /// What the videos were, by YouTube's own categories (music and podcasts aside): each one's share
    /// of the watching whose category is known. Empty until enough of it is.
    var categories: [String: Double] = [:]
    /// The measurements the personality was read from, for showing why (see `RecapPersonalityDetails`).
    var traits: RecapTraits? = nil
    /// The channel that clearly led the late nights, the early mornings and the weekends, by name
    /// ("night", "morning", "weekend"), where one did.
    var momentChannels: [String: String] = [:]
    /// The top-five channel that arrived last, when that was well into the period.
    var newcomer: RecapNewcomer? = nil
    /// A year: the channel its first months went on, and a different one its last months did.
    var shift: RecapShift? = nil
    /// Moments from the wider history (the Moments card): where the period began, a favourite from
    /// long before it, the period before's top channel when it was another, and the longest video
    /// seen through to the end.
    var first: RecapFirst? = nil
    var longtime: RecapLongtime? = nil
    var previousTop: String? = nil
    var longestFinished: RecapVideo? = nil
    /// What most of it was about, strongest first; empty unless enough of it is known.
    var interests: [RecapInterest] = []
    /// The largest round number of videos reached, and when.
    var milestone: (count: Int, date: Date)? = nil

    /// The personality as shown: the strongest trait, described by the second ("The Late-Night
    /// Gamer"). Thirty traits, one about what you watch paired with one about how, make several
    /// hundred of these, so two people's rarely match.
    var personalityTitle: String {
        guard let runnerUp else { return personality.title }
        return "The \(runnerUp.adjective) \(personality.noun)"
    }

    /// The same without "The", where space is short ("Binging Gamer").
    var personalityName: String {
        guard let runnerUp else { return personality.noun }
        return "\(runnerUp.adjective) \(personality.noun)"
    }

    /// "this year", "this month", or "in March 2025" for a period that's over.
    var periodPhrase: String {
        guard period.interval().contains(.now) else { return "in \(period.title)" }
        return period.isYear ? "this year" : "this month"
    }

    /// Enough to be worth a story (a couple of videos on a quiet day isn't a recap yet).
    var hasEnough: Bool { videoCount >= 3 && (totalSeconds >= 600 || sittings >= 10) }

    /// Some of the period's watching came from an import, so the story says which part was KoTube.
    var hasImported: Bool { importedViewings > 0 }

    /// Share of the period's watches that happened in KoTube.
    var appShare: Double {
        let all = appWatches + importedWatches
        return all > 0 ? Double(appWatches) / Double(all) : 0
    }

    /// The hour viewings most often start in.
    var peakHour: Int? {
        let hours = (0..<24).map { hour in (0..<7).reduce(0) { $0 + clock[$1 * 24 + hour] } }
        guard let best = hours.indices.max(by: { hours[$0] < hours[$1] }), hours[best] > 0 else { return nil }
        return best
    }

    /// The busiest day of the week with its own busiest hour, for saying the two together ("Saturdays
    /// around 17:00"): the hour busiest overall may be a different day's, and then the moment named
    /// isn't one the heat map shows.
    var peakMoment: (weekday: Int, hour: Int)? {
        guard let weekday = peakWeekday else { return nil }
        let row = clock[((weekday - 1) * 24)..<((weekday - 1) * 24 + 24)]
        guard let best = row.indices.max(by: { row[$0] < row[$1] }), row[best] > 0 else { return nil }
        return (weekday, best - (weekday - 1) * 24)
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

    /// Change from the period before, as a fraction (0.25 = a quarter more). Only once it's over: a week of January isn't
    /// less than the whole of December.
    var change: Double? {
        guard period.interval().end <= .now else { return nil }
        guard let previousSeconds, previousSeconds >= 600, totalSeconds > 0 else { return nil }
        return totalSeconds / previousSeconds - 1
    }
    /// How much of `totalSeconds` is estimated (imported viewings without a time).
    var estimatedSeconds: Double = 0
    /// Enough of the time is estimated that it should say so.
    var isMostlyEstimated: Bool { totalSeconds > 0 && estimatedSeconds / totalSeconds >= 0.2 }
}

/// A period that has anything logged, for the list of recaps.
struct RecapAvailability: Sendable, Hashable, Identifiable {
    let period: RecapPeriod
    let seconds: Double
    let viewings: Int
    /// Different videos (a video watched twice counts once, as in the story).
    var videos = 0
    /// How many channels it took in, and the one watched longest.
    var channels = 0
    var topChannel: String?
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
/// Each trait has a measure and a threshold; the one furthest past its threshold is the personality,
/// the next describes it (see `Recap.personalityTitle`).
enum RecapPersonality: String, Sendable, CaseIterable {
    // How you watch.
    case nightOwl, earlyBird, lunchBreaker, deepDiver, snacker, loyalist, explorer, completionist, sampler, marathoner, weekender
    case binger, rewatcher, collector
    // What you watch (YouTube's own category for each video, and the music and podcasts told apart).
    case musicLover, podcastListener, gamer, scholar, technologist, maker, comedyFan, sportsFan, newsHound, cinephile
    case petrolhead, traveller, animalLover, peopleWatcher, omnivore
    case regular

    /// About what is watched, not how. A recap's title pairs one of each when it can ("The
    /// Late-Night Gamer"), which says more about someone than two habits or two subjects would.
    var isAboutContent: Bool {
        switch self {
        case .musicLover, .podcastListener, .gamer, .scholar, .technologist, .maker, .comedyFan, .sportsFan, .newsHound, .cinephile,
             .petrolhead, .traveller, .animalLover, .peopleWatcher, .omnivore: true
        default: false
        }
    }

    /// YouTube's category behind a personality about one subject.
    var category: String? {
        switch self {
        case .gamer: "Gaming"
        case .scholar: "Education"
        case .technologist: "Science & Technology"
        case .maker: "Howto & Style"
        case .comedyFan: "Comedy"
        case .sportsFan: "Sports"
        case .newsHound: "News & Politics"
        case .cinephile: "Film & Animation"
        case .petrolhead: "Autos & Vehicles"
        case .traveller: "Travel & Events"
        case .animalLover: "Pets & Animals"
        case .peopleWatcher: "People & Blogs"
        default: nil
        }
    }

    /// "Night Owl"
    var noun: String {
        switch self {
        case .nightOwl: "Night Owl"
        case .earlyBird: "Early Bird"
        case .lunchBreaker: "Lunch Breaker"
        case .snacker: "Snacker"
        case .gamer: "Gamer"
        case .scholar: "Scholar"
        case .technologist: "Technologist"
        case .maker: "Maker"
        case .comedyFan: "Comedy Fan"
        case .sportsFan: "Sports Fan"
        case .newsHound: "News Hound"
        case .cinephile: "Cinephile"
        case .petrolhead: "Petrolhead"
        case .traveller: "Traveller"
        case .animalLover: "Animal Lover"
        case .peopleWatcher: "People Watcher"
        case .omnivore: "Omnivore"
        case .deepDiver: "Deep Diver"
        case .loyalist: "Loyalist"
        case .explorer: "Explorer"
        case .completionist: "Completionist"
        case .sampler: "Sampler"
        case .marathoner: "Marathoner"
        case .weekender: "Weekender"
        case .binger: "Binge Watcher"
        case .rewatcher: "Rewatcher"
        case .collector: "Collector"
        case .musicLover: "Music Lover"
        case .podcastListener: "Podcast Listener"
        case .regular: "Regular"
        }
    }

    var title: String { "The \(noun)" }

    /// The trait as a describing word, for when it comes second: "The Late-Night Marathoner". (Hyphens
    /// here are non-breaking, so a title wraps between words, never inside one.)
    var adjective: String {
        switch self {
        case .nightOwl: "Late\u{2011}Night"
        case .earlyBird: "Early\u{2011}Rising"
        case .lunchBreaker: "Midday"
        case .snacker: "Bite\u{2011}Sized"
        case .gamer: "Gaming"
        case .scholar: "Studious"
        case .technologist: "Technical"
        case .maker: "Hands\u{2011}On"
        case .comedyFan: "Laughing"
        case .sportsFan: "Sporting"
        case .newsHound: "Well\u{2011}Informed"
        case .cinephile: "Film\u{2011}Loving"
        case .petrolhead: "Motoring"
        case .traveller: "Travelling"
        case .animalLover: "Animal\u{2011}Loving"
        case .peopleWatcher: "People\u{2011}Watching"
        case .omnivore: "Curious"
        case .deepDiver: "Long\u{2011}Form"
        case .loyalist: "Devoted"
        case .explorer: "Wandering"
        case .completionist: "Thorough"
        case .sampler: "Restless"
        case .marathoner: "Relentless"
        case .weekender: "Weekend"
        case .binger: "Bingeing"
        case .rewatcher: "Nostalgic"
        case .collector: "Stockpiling"
        case .musicLover: "Musical"
        case .podcastListener: "Well\u{2011}Briefed"
        case .regular: "Steady"
        }
    }

    var symbol: String {
        switch self {
        case .nightOwl: "moon.stars.fill"
        case .earlyBird: "sunrise.fill"
        case .lunchBreaker: "fork.knife"
        case .snacker: "bolt.fill"
        case .gamer: "gamecontroller.fill"
        case .scholar: "graduationcap.fill"
        case .technologist: "cpu.fill"
        case .maker: "hammer.fill"
        case .comedyFan: "theatermasks.fill"
        case .sportsFan: "sportscourt.fill"
        case .newsHound: "newspaper.fill"
        case .cinephile: "film.fill"
        case .petrolhead: "car.fill"
        case .traveller: "airplane"
        case .animalLover: "pawprint.fill"
        case .peopleWatcher: "person.2.fill"
        case .omnivore: "sparkles"
        case .deepDiver: "water.waves"
        case .loyalist: "heart.fill"
        case .explorer: "safari.fill"
        case .completionist: "checkmark.seal.fill"
        case .sampler: "square.grid.3x3.fill"
        case .marathoner: "flame.fill"
        case .weekender: "sofa.fill"
        case .binger: "popcorn.fill"
        case .rewatcher: "arrow.counterclockwise.circle.fill"
        case .collector: "tray.full.fill"
        case .musicLover: "music.note"
        case .podcastListener: "mic.fill"
        case .regular: "cup.and.saucer.fill"
        }
    }

    /// A short trait, for "with …".
    var trait: String {
        switch self {
        case .nightOwl: "a late-night streak"
        case .earlyBird: "an early-morning habit"
        case .lunchBreaker: "a lunch-break habit"
        case .snacker: "a taste for short videos"
        case .gamer: "a lot of gaming"
        case .scholar: "a head for learning"
        case .technologist: "a thing for science and tech"
        case .maker: "a how-to habit"
        case .comedyFan: "a need for a laugh"
        case .sportsFan: "sport on most days"
        case .newsHound: "an eye on the news"
        case .cinephile: "a love of film"
        case .petrolhead: "an ear for engines"
        case .traveller: "itchy feet"
        case .animalLover: "a soft spot for animals"
        case .peopleWatcher: "a liking for other people's lives"
        case .omnivore: "a bit of everything"
        case .deepDiver: "a taste for long videos"
        case .loyalist: "a clear favourite"
        case .explorer: "a wandering eye"
        case .completionist: "a habit of finishing things"
        case .sampler: "a quick trigger finger"
        case .marathoner: "serious stamina"
        case .weekender: "a weekend ritual"
        case .binger: "whole days given over to it"
        case .rewatcher: "old favourites on repeat"
        case .collector: "a Watch Later list out of hand"
        case .musicLover: "music on most of the time"
        case .podcastListener: "a podcast always going"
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

        // Songs and podcast episodes, told apart from ordinary videos. Any music gets its own card
        // (one song is still "your music", and the card says how much) and stays out of the top
        // channels and videos.
        let classifier = WatchKind.Classifier(viewings: sessions.map(\.viewing), knownSongs: musicLibrarySongs(profile: profile))
        let kinds = sessions.map { classifier.kind(of: $0.viewing) }
        let songPlays = zip(sessions, kinds).filter { $0.1 == WatchKind.music }.map(\.0.videoId)
        let musicApart = !songPlays.isEmpty

        // Per video and per channel.
        typealias ChannelTally = (name: String, seconds: Double, weight: Double, videos: Set<String>, days: Set<Date>)
        var videos: [String: VideoTally] = [:]
        var channels: [String: ChannelTally] = [:]
        var songs: [String: VideoTally] = [:]
        var artists: [String: ChannelTally] = [:]
        var episodes: [String: VideoTally] = [:]
        var shows: [String: ChannelTally] = [:]
        var channelDays: [String: [Date: (videos: Set<String>, seconds: Double)]] = [:]
        var allVideos: Set<String> = [], allChannels: Set<String> = []
        var days: [Date: (seconds: Double, videos: Set<String>)] = [:]
        var clock = [Int](repeating: 0, count: 7 * 24)
        var total = 0.0, skipped = 0.0, ads = 0, allWeight = 0.0
        // (With the plays that name no channel: what music's and podcasts' shares are of.)
        var everyWeight = 0.0
        var musicSeconds = 0.0, musicWeight = 0.0, podcastSeconds = 0.0, podcastWeight = 0.0
        // Ordinary videos by YouTube's category, where it's known (it is asked for a batch at a time).
        var categoryWeight: [String: Double] = [:], plainWeight = 0.0
        var appSeconds = 0.0, appViewings = 0, importedViewings = 0, estimated = 0.0
        var appWatches = 0, importedWatches = 0
        // What was got through of each video where that's known: YouTube's history doesn't say how far.
        var gotThrough: [String: Double] = [:]
        var importedVideos: Set<String> = []
        var longest: WatchSession?, longestEpisode: WatchSession?

        func add(_ session: WatchSession, seconds: Double, weight: Double, newWatch: Bool, to tally: inout [String: VideoTally]) {
            var video = tally[session.videoId] ?? VideoTally(title: session.title, channel: session.channelName, length: session.lengthSeconds)
            video.seconds += seconds
            video.weight += weight
            // Times watched, not sittings: a long video watched over many sittings is watched once.
            if newWatch || video.sittings == 0 { video.sittings += 1 }
            if video.title.isEmpty { video.title = session.title }
            if video.channel == nil { video.channel = session.channelName }
            if video.length == nil { video.length = session.lengthSeconds }
            tally[session.videoId] = video
        }
        // Each channel's (artist's, show's) videos by weight, for its most-watched one.
        var channelVideos: [String: [String: Double]] = [:]
        func add(_ session: WatchSession, key: String, name: String, seconds: Double, weight: Double, day: Date, to tally: inout [String: ChannelTally]) {
            channelVideos[key, default: [:]][session.videoId, default: 0] += max(weight, 1)
            var channel = tally[key] ?? (name, 0, 0, [], [])
            channel.seconds += seconds
            channel.weight += weight
            channel.videos.insert(session.videoId)
            channel.days.insert(day)
            if channel.name.isEmpty { channel.name = name }
            tally[key] = channel
        }

        // Rewatches: a viewing begun after the video had already been finished (by what was watched of
        // it earlier in the period). Coming back to finish something isn't one. Plays are every
        // viewing; the two are different numbers.
        var watchedSoFar: [String: Double] = [:]
        var rewatches = 0, videoViewings = 0
        /// Whether this viewing starts a new watch of its video: its first, or one begun after the
        /// last watch was finished. Coming back to carry on (a long video, over days) is the same watch.
        func startsWatch(_ session: WatchSession, seconds: Double, inApp: Bool) -> Bool {
            let length = Double(session.knownLength ?? 0)
            let before = watchedSoFar[session.videoId] ?? 0
            // Without a length (a live stream, or an import): only a repeated import counts,
            // since coming back to a stream isn't watching it again.
            let again = before > 0 && (length > 0 ? Watched.isFinished(position: before, length: length) : !inApp)
            // Sponsor time skipped was got through too. (Watched at double speed, a video looks
            // half watched here: speed isn't logged, so a rewatch of one can be missed, never invented.)
            // An imported viewing has no time: YouTube's history lists it as watched, so it counts as one.
            let got = inApp || (seconds > 0 && !session.isEstimated) ? seconds + max(0, session.skippedSeconds) : max(length, 1)
            // A new watch starts counting afresh, so the one after it is counted when it too is finished.
            watchedSoFar[session.videoId] = (again ? 0 : before) + got
            return before == 0 || again
        }
        // Who the late nights, early mornings and weekends went on; and (a year) each month's channels.
        typealias Share = (weight: Double, sittings: Int)
        var moments: [String: [String: Share]] = [:]
        var months: [Int: [String: Share]] = [:]
        func tally(_ channel: String, _ weight: Double, into shares: inout [String: Share]) {
            var share = shares[channel] ?? (0, 0)
            share.weight += weight
            share.sittings += 1
            shares[channel] = share
        }
        for (session, kind) in zip(sessions, kinds) {
            let seconds = session.countedSeconds
            if session.isEstimated { estimated += seconds }
            let inApp = session.watchedInKoTube
            let isMusic = kind == WatchKind.music, isPodcast = kind == WatchKind.podcast
            // A viewing without a time counts, for ranking only, as a typical sitting (or the video's
            // length, if shorter); a song without one as a song's length, not a ten-minute sitting.
            let assumedLength = Double(session.knownLength ?? (isMusic ? 210 : .max))
            let weight = seconds > 0 || inApp ? seconds : min(typicalSitting, assumedLength)
            let day = calendar.startOfDay(for: session.startedAt)
            let hasChannel = !(session.channelId ?? "").isEmpty
            allVideos.insert(session.videoId)
            if let channelId = session.channelId, hasChannel {
                allChannels.insert(channelId)
                allWeight += weight
            }
            everyWeight += weight
            if !isMusic, !isPodcast {
                plainWeight += max(weight, 1)
                if let category = WatchKind.category(ofTag: session.kind), category != "Music" {
                    categoryWeight[category, default: 0] += max(weight, 1)
                }
            }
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
            let newWatch = startsWatch(session, seconds: seconds, inApp: inApp)
            if newWatch { if inApp { appWatches += 1 } else { importedWatches += 1 } }
            if session.seconds > 0 { gotThrough[session.videoId, default: 0] += session.seconds + max(0, session.skippedSeconds) }
            if isMusic, musicApart {
                musicSeconds += seconds
                musicWeight += weight
                add(session, seconds: seconds, weight: weight, newWatch: newWatch, to: &songs)
                // By artist: the channel, or (a play with no channel) the name alone.
                let artist = WatchKind.artistName(fromChannel: session.channelName ?? "")
                if let key = hasChannel ? session.channelId : (artist.isEmpty ? nil : "name:" + artist.lowercased()) {
                    add(session, key: key, name: artist, seconds: seconds, weight: weight, day: day, to: &artists)
                }
            } else {
                videoViewings += 1
                if newWatch, videos[session.videoId] != nil { rewatches += 1 }
                add(session, seconds: seconds, weight: weight, newWatch: newWatch, to: &videos)
                if let channelId = session.channelId, hasChannel {
                    add(session, key: channelId, name: session.channelName ?? "", seconds: seconds, weight: weight, day: day, to: &channels)
                    var onDay = channelDays[channelId, default: [:]][day] ?? ([], 0)
                    onDay.videos.insert(session.videoId)
                    onDay.seconds += seconds
                    channelDays[channelId, default: [:]][day] = onDay
                }
            }
            if isPodcast {
                podcastSeconds += seconds
                podcastWeight += weight
                add(session, seconds: seconds, weight: weight, newWatch: newWatch, to: &episodes)
                if let channelId = session.channelId, hasChannel {
                    add(session, key: channelId, name: session.channelName ?? "", seconds: seconds, weight: weight, day: day, to: &shows)
                }
                // (By what was measured: an imported viewing's time is only an estimate.)
                if session.seconds > (longestEpisode?.seconds ?? 0) { longestEpisode = session }
            }
            var dayTotal = days[day] ?? (0, [])
            dayTotal.seconds += seconds
            dayTotal.videos.insert(session.videoId)
            days[day] = dayTotal
            let parts = calendar.dateComponents([.weekday, .hour, .month], from: session.startedAt)
            if let weekday = parts.weekday, let hour = parts.hour { clock[(weekday - 1) * 24 + hour] += 1 }
            if !isMusic, let channelId = session.channelId, hasChannel, let weekday = parts.weekday, let hour = parts.hour {
                let counted = max(weight, 1)
                if Recap.nightHours.contains(hour) { tally(channelId, counted, into: &moments["night", default: [:]]) }
                if Recap.morningHours.contains(hour) { tally(channelId, counted, into: &moments["morning", default: [:]]) }
                if Recap.weekend.contains(weekday) { tally(channelId, counted, into: &moments["weekend", default: [:]]) }
                if period.isYear, let month = parts.month { tally(channelId, counted, into: &months[month, default: [:]]) }
            }
            if session.seconds > (longest?.seconds ?? 0) { longest = session }
        }

        let avatars = subscriptionAvatars(profile: profile)
        func video(_ id: String) -> RecapVideo? {
            guard let tally = videos[id] ?? songs[id] ?? episodes[id], !tally.title.isEmpty else { return nil }
            return RecapVideo(id: id, title: tally.title, channelName: tally.channel, seconds: tally.seconds,
                              sittings: tally.sittings, lengthSeconds: tally.length, weight: tally.weight)
        }
        func topVideo(of channel: String) -> RecapVideo? {
            channelVideos[channel]?.max { ($0.value, $1.key) < ($1.value, $0.key) }.flatMap { video($0.key) }
        }
        func ranked(_ tally: [String: ChannelTally]) -> [RecapChannel] {
            tally
                .map { RecapChannel(id: $0.key, name: $0.value.name, avatarURL: avatars[$0.key], seconds: $0.value.seconds,
                                    videos: $0.value.videos.count, weight: $0.value.weight, days: $0.value.days.count) }
                .filter { !$0.name.isEmpty }
                .sorted { ($0.weight, $0.videos, $1.name) > ($1.weight, $1.videos, $0.name) }
        }
        /// The first few, each with its most-watched video and titles (looked up only for those shown).
        func top(_ channels: [RecapChannel], _ count: Int) -> [RecapChannel] {
            channels.prefix(count).map { channel in
                var channel = channel
                channel.topVideo = topVideo(of: channel.id)
                var titles: [String] = []
                for id in (channelVideos[channel.id] ?? [:]).sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }).map(\.key) {
                    guard titles.count < 3 else { break }
                    if let title = video(id)?.title, !titles.contains(title) { titles.append(title) }
                }
                channel.titles = titles
                return channel
            }
        }
        func ranked(_ tally: [String: VideoTally]) -> [RecapVideo] {
            tally
                .map { RecapVideo(id: $0.key, title: $0.value.title, channelName: $0.value.channel, seconds: $0.value.seconds,
                                  sittings: $0.value.sittings, lengthSeconds: $0.value.length, weight: $0.value.weight) }
                .filter { !$0.title.isEmpty }
                .sorted { ($0.weight, $0.sittings, $1.title) > ($1.weight, $1.sittings, $0.title) }
        }
        let topChannels = ranked(channels)
        let rankedVideos = ranked(videos)

        // Finished: played to its end by where it was left (at any speed, parts skipped or not), or watched
        // to within the last tenth across its sittings (one started again since is left part-way).
        // Only videos whose watching was measured have a say.
        let places = places(profile: profile, since: interval.start)
        func isFinished(_ id: String, _ video: VideoTally) -> Bool {
            let length = Double(video.length ?? 0)
            guard length > 0, let got = gotThrough[id] else { return false }
            return got >= length * 0.9 || places[id].map { Watched.isFinished(position: $0, length: length) } ?? false
        }
        let known = videos.filter { ($0.value.length ?? 0) > 0 && gotThrough[$0.key] != nil }
        let finished = known.filter { isFinished($0.key, $0.value) }.count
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
        let previousTotal = previous.reduce(0) { $0 + $1.countedSeconds }
        let viewings = sessions.count

        // Shares are of everything watched, music included.
        let totalWeight = allWeight
        let music: RecapMusic? = musicApart ? RecapMusic(
            seconds: musicSeconds.rounded(), plays: songPlays.count, songs: songs.count,
            // Songs by how often they were played (a song's weight is its plays, near enough).
            topSongs: Array(ranked(songs).sorted { ($0.sittings, $0.weight) > ($1.sittings, $1.weight) }.prefix(5)),
            topArtists: top(ranked(artists), 5),
            share: everyWeight > 0 ? musicWeight / everyWeight : 0) : nil
        // A couple of episodes with real time in them, or a few: one stray video isn't "your podcasts".
        let hasPodcasts = episodes.count >= 3 || (episodes.count >= 2 && podcastSeconds >= 1800)
        let podcasts: RecapPodcasts? = hasPodcasts ? RecapPodcasts(
            seconds: podcastSeconds.rounded(), episodes: episodes.count, topShows: top(ranked(shows), 3),
            longest: longestEpisode.flatMap { $0.seconds >= 60 ? RecapVideo(
                id: $0.videoId, title: $0.title, channelName: $0.channelName, seconds: $0.seconds, sittings: 1, lengthSeconds: $0.lengthSeconds) : nil },
            share: everyWeight > 0 ? podcastWeight / everyWeight : 0) : nil
        // The day one channel got the most of your attention: four videos or more, most videos first.
        let binge: RecapBinge? = channelDays
            .flatMap { channel, days in days.map { (channel: channel, date: $0.key, videos: $0.value.videos.count, seconds: $0.value.seconds) } }
            .filter { $0.videos >= 4 }
            .max { ($0.videos, $0.seconds, $1.date) < ($1.videos, $1.seconds, $0.date) }
            .flatMap { best in
                guard let tally = channels[best.channel], !tally.name.isEmpty else { return nil }
                return RecapBinge(channel: RecapChannel(id: best.channel, name: tally.name, avatarURL: avatars[best.channel], seconds: tally.seconds,
                                                        videos: tally.videos.count, weight: tally.weight, days: tally.days.count,
                                                        topVideo: topVideo(of: best.channel)),
                                  date: best.date, videos: best.videos, seconds: best.seconds.rounded())
            }

        // Watching again something already finished this period (songs aside: those are meant to repeat).
        // A share of viewings (sittings), since `sittings` on a video now counts its watches.
        let videoSittings = videoViewings
        let repeatShare = videoSittings > 0 ? Double(rewatches) / Double(videoSittings) : 0
        // Shares of what's categorised, once that is most of the watching: a handful of answers out
        // of hundreds of videos says nothing about the rest, and a share of less than most would
        // overstate ("38% of what you watched").
        let categorised = categoryWeight.values.reduce(0, +)
        let categories = plainWeight > 0 && categorised / plainWeight >= 0.6 ? categoryWeight.mapValues { $0 / categorised } : [:]
        let traits = RecapTraits(clock: clock, videoCount: allVideos.count, channelCount: allChannels.count,
                                 averageLength: Self.averageLength(of: Array(videos.values)),
                                 topChannelShare: totalWeight > 0 ? (topChannels.first?.weight ?? 0) / totalWeight : 0,
                                 finishRate: finishRate, longestStreak: best,
                                 biggestDaySeconds: biggest?.seconds ?? 0, bingeVideos: binge?.videos ?? 0, repeatShare: repeatShare,
                                 backlog: library.backlog, musicShare: music?.share ?? 0, podcastShare: podcasts?.share ?? 0,
                                 categories: categories)
        let personalities = traits.ranked()

        var recap = Recap(period: period, totalSeconds: total.rounded(), previousSeconds: previous.isEmpty ? nil : previousTotal,
                     sittings: viewings, videoCount: allVideos.count, channelCount: allChannels.count, daysWatched: days.count,
                     daysInPeriod: daysInPeriod, longestStreak: best, biggestDay: biggest,
                     topChannels: top(topChannels, 5),
                     // Episodes have their own card when there are podcasts to speak of; the shows stay
                     // among the channels, where they belong.
                     topVideos: Array(rankedVideos.filter { podcasts == nil || episodes[$0.id] == nil }.prefix(5)), clock: clock,
                     buckets: buckets(for: period, sessions: sessions, calendar: calendar), finishRate: finishRate,
                     longestSitting: (longestSitting?.seconds ?? 0) >= 60 ? longestSitting : nil,
                     skippedSeconds: skipped.rounded(), estimatedAds: ads,
                     appSeconds: appSeconds.rounded(), appViewings: appViewings, importedViewings: importedViewings,
                     importedVideos: importedVideos.count, kotubeSince: firstAppViewing(profile: profile), totalWeight: totalWeight,
                     newChannels: library.newChannels,
                     likes: library.likes, watchLaterAdded: library.watchLaterAdded,
                     watchLaterBacklog: library.backlog, watchLaterBacklogSeconds: library.backlogSeconds,
                     shortsHidden: !PlaybackPreferences.showShorts, averageLength: traits.averageLength,
                     personality: personalities.first ?? .regular, runnerUp: personalities.dropFirst().first,
                     alsoTrait: personalities.dropFirst(2).first, repeatShare: repeatShare,
                     music: music, podcasts: podcasts, binge: binge, categories: categories, traits: traits)
        recap.estimatedSeconds = estimated.rounded()
        recap.appWatches = appWatches
        recap.importedWatches = importedWatches

        // The channel that clearly led a stretch: a third of it or more, and a few viewings, not one long one.
        func leader(of shares: [String: Share]?) -> String? {
            guard let shares, let best = shares.max(by: { ($0.value.weight, $1.key) < ($1.value.weight, $0.key) }) else { return nil }
            let all = shares.values.reduce(0) { $0 + $1.weight }
            guard best.value.sittings >= 3, all > 0, best.value.weight / all >= 0.34,
                  let name = channels[best.key]?.name, !name.isEmpty else { return nil }
            return name
        }
        recap.momentChannels = moments.compactMapValues { leader(of: $0) }

        // The newest arrival in the top five, when it came in the later part of what's gone of the period.
        let span = elapsedEnd.timeIntervalSince(interval.start)
        if span >= 28 * 86_400,
           let arrival = recap.topChannels.compactMap({ channel in channels[channel.id]?.days.min().map { (channel.name, $0) } }).max(by: { $0.1 < $1.1 }),
           arrival.1.timeIntervalSince(interval.start) >= span * 0.4 {
            recap.newcomer = RecapNewcomer(name: arrival.0, since: arrival.1)
        }

        // Where it began: the first video (not a song) of the period.
        if let opening = zip(sessions, kinds).first(where: { $0.1 != WatchKind.music && !$0.0.title.isEmpty })?.0 {
            recap.first = RecapFirst(video: RecapVideo(id: opening.videoId, title: opening.title, channelName: opening.channelName,
                                                       seconds: opening.seconds, sittings: 1, lengthSeconds: opening.lengthSeconds),
                                     date: opening.startedAt)
        }
        // The longest video watched to the end (twenty minutes or more: anything shorter isn't a feat).
        if let (id, _) = videos.filter({ ($0.value.length ?? 0) >= 1200 && isFinished($0.key, $0.value) })
            .max(by: { (($0.value.length ?? 0), $1.key) < (($1.value.length ?? 0), $0.key) }) {
            recap.longestFinished = video(id)
        }
        if TasteProfile.isEnabled {
            recap.interests = Self.interests(in: videos, removed: TasteSignals.load(profile).removed)
        }
        var reached: Set<String> = []
        for session in sessions where reached.insert(session.videoId).inserted && [100, 250, 500, 1_000, 2_500, 5_000, 10_000].contains(reached.count) {
            recap.milestone = (reached.count, session.startedAt)
        }
        // The period before, led by another channel ("Last year belonged to …"): with enough of it to say.
        if previous.count >= 15 {
            var before: [String: Double] = [:]
            var names: [String: String] = [:]
            for session in previous {
                guard let channel = session.channelId, !channel.isEmpty, let name = session.channelName, !name.isEmpty else { continue }
                before[channel, default: 0] += max(0, session.countedSeconds) + 120
                names[channel] = name
            }
            if let top = before.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), top.key != recap.topChannels.first?.id {
                recap.previousTop = names[top.key]
            }
        }
        // A favourite from long before: the top channel watched longest ago (a few small reads, one each).
        let longAgo = interval.start.addingTimeInterval(period.isYear ? -300 * 86_400 : -180 * 86_400)
        recap.longtime = recap.topChannels.compactMap { channel -> RecapLongtime? in
            let id = channel.id
            var earliest = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile && $0.channelId == id },
                                                         sortBy: [SortDescriptor(\.startedAt)])
            earliest.fetchLimit = 20
            // (Its Shorts aside, as everywhere in Recap.)
            guard let date = (try? modelContext.fetch(earliest))?.first(where: { !$0.isShort })?.startedAt, date < longAgo else { return nil }
            return RecapLongtime(name: channel.name, since: date)
        }.min { $0.since < $1.since }

        // A year: the first two months watched against the last two, each led by a different channel.
        let active = months.keys.sorted()
        if active.count >= 4 {
            func merged(_ keys: ArraySlice<Int>) -> [String: Share] {
                keys.reduce(into: [:]) { result, month in
                    for (channel, share) in months[month] ?? [:] {
                        let sum = result[channel] ?? (0, 0)
                        result[channel] = (sum.weight + share.weight, sum.sittings + share.sittings)
                    }
                }
            }
            if let from = leader(of: merged(active.prefix(2))), let to = leader(of: merged(active.suffix(2))), from != to {
                recap.shift = RecapShift(from: from, to: to)
            }
        }
        return recap
    }

    /// The subjects of the videos that have been read: enough of them, each from several videos, no two
    /// the same videos under another name, and nothing dark (it's a keepsake).
    static func interests(in videos: [String: VideoTally], removed: Set<String> = [], note: (String) -> VideoNote? = VideoNotes.of) -> [RecapInterest] {
        var read = 0
        var subjects: [String: [String]] = [:]
        var spellings: [String: [String: Int]] = [:]
        let removedKeys = Set(removed.map(Topic.key))
        for (id, _) in videos {
            guard let found = note(id) else { continue }
            read += 1
            guard !found.isDark else { continue }
            for topic in Set(found.topics.map(Topic.key)) where !removedKeys.contains(topic) && !Topic.isGeneral(topic) { subjects[topic, default: []].append(id) }
            for topic in found.topics { spellings[Topic.key(topic), default: [:]][topic, default: 0] += 1 }
        }
        guard read >= 10, Double(read) >= Double(videos.count) * 0.3 else { return [] }
        let ranked = subjects.filter { $0.value.count >= 3 }
            .map { name, ids in (name: name, ids: Set(ids), weight: ids.reduce(0) { $0 + max(videos[$1]?.weight ?? 0, 60) }) }
            .sorted { ($0.weight, $1.name) > ($1.weight, $0.name) }
        var chosen: [(name: String, ids: Set<String>, weight: Double)] = []
        for subject in ranked where chosen.count < 5 {
            guard !chosen.contains(where: { Double($0.ids.intersection(subject.ids).count) >= Double(min(subject.ids.count, $0.ids.count)) * 0.7 }) else { continue }
            chosen.append(subject)
        }
        guard chosen.count >= 3, let most = chosen.first?.weight, most > 0 else { return [] }
        return chosen.map { subject in
            // Shown under the subject: the most watched video that's mainly about it (its first topic),
            // so a video that only touches on it doesn't stand for it.
            let mainly = subject.ids.filter { id in note(id)?.topics.first.map(Topic.key) == subject.name }
            let best = (mainly.isEmpty ? subject.ids : mainly).max { (videos[$0]?.weight ?? 0, $1) < (videos[$1]?.weight ?? 0, $0) }
            let name = spellings[subject.name]?.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? subject.name
            return RecapInterest(name: name.prefix(1).uppercased() + name.dropFirst(), weight: subject.weight / most,
                                 video: best.flatMap { videos[$0]?.title } ?? "")
        }
    }

    /// The songs saved in the Music Library (brought in from YouTube Music, or added since).
    private func musicLibrarySongs(profile: String) -> Set<String> {
        let id = Playlist.musicLibraryId
        var descriptor = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.profileId == profile && $0.playlistId == id })
        descriptor.propertiesToFetch = [\.videoId]
        return Set(((try? modelContext.fetch(descriptor)) ?? []).map(\.videoId))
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

    /// How far into each video it was left, for those watched since a date (the furthest of its copies).
    private func places(profile: String, since start: Date) -> [String: Double] {
        var descriptor = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile && $0.lastWatched >= start && $0.position > 0 })
        descriptor.propertiesToFetch = [\.videoId, \.position]
        return Dictionary(((try? modelContext.fetch(descriptor)) ?? []).map { ($0.videoId, $0.position) }, uniquingKeysWith: max)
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
        descriptor.propertiesToFetch = [\.sessionId, \.startedAt, \.seconds, \.lengthSeconds, \.source, \.channelId, \.channelName, \.videoId, \.kind]
        let sessions = Self.counted((try? modelContext.fetch(descriptor)) ?? [])
        let calendar = Calendar.current
        var totals: [RecapPeriod: (seconds: Double, viewings: Int)] = [:]
        // Different videos, as the story counts them (a video watched twice is one video).
        var videos: [RecapPeriod: Set<String>] = [:]
        // Per period, each channel's time (by ID, with a name to show).
        var channelTime: [RecapPeriod: [String: (name: String?, seconds: Double)]] = [:]
        for session in sessions {
            let channel = session.channelId ?? session.channelName
            for period in [RecapPeriod.year(of: session.startedAt, calendar: calendar), .month(of: session.startedAt, calendar: calendar)] {
                var entry = totals[period] ?? (0, 0)
                entry.seconds += session.countedSeconds
                entry.viewings += 1
                totals[period] = entry
                videos[period, default: []].insert(session.videoId)
                if let channel {
                    var time = channelTime[period, default: [:]][channel] ?? (session.channelName, 0)
                    time.seconds += session.countedSeconds
                    if time.name == nil { time.name = session.channelName }
                    channelTime[period, default: [:]][channel] = time
                }
            }
        }
        return totals.map { period, total in
            let channels = channelTime[period] ?? [:]
            let top = channels.values.filter { $0.name != nil && $0.seconds > 0 }.max { $0.seconds < $1.seconds }
            return RecapAvailability(period: period, seconds: total.seconds, viewings: total.viewings,
                                     videos: videos[period]?.count ?? total.viewings,
                                     channels: channels.count, topChannel: top?.name)
        }
        .sorted { $0.period > $1.period }
    }

    /// Every profile's watching time in a period.
    func recapHousehold(for period: RecapPeriod) -> [RecapHouseholdEntry] {
        let interval = period.interval()
        let start = interval.start, end = interval.end
        var descriptor = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.startedAt >= start && $0.startedAt < end })
        descriptor.propertiesToFetch = [\.sessionId, \.profileId, \.seconds, \.videoId, \.kind, \.lengthSeconds, \.source]
        let sessions = Self.counted((try? modelContext.fetch(descriptor)) ?? [])
        let totals = Dictionary(grouping: sessions, by: \.profileId).mapValues { $0.reduce(0) { $0 + $1.countedSeconds } }
        return totals.map { RecapHouseholdEntry(profileId: $0.key, seconds: $0.value) }.sorted { $0.seconds > $1.seconds }
    }

    // MARK: Pieces

    private func sessions(profile: String, in interval: DateInterval) -> [WatchSession] {
        let start = interval.start, end = interval.end
        let descriptor = FetchDescriptor<WatchSession>(
            predicate: #Predicate { $0.profileId == profile && $0.startedAt >= start && $0.startedAt < end },
            sortBy: [SortDescriptor(\.startedAt)])
        return Self.counted((try? modelContext.fetch(descriptor)) ?? [])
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
        return (channels, addedHere(to: liked), addedHere(to: later), backlog.count, backlog.compactMap(\.lengthSeconds).totalLength)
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
            if seconds.indices.contains(index) { seconds[index] += session.countedSeconds }
        }
        let symbols = calendar.veryShortMonthSymbols
        return seconds.enumerated().map { index, value in
            RecapBucket(id: index, label: period.isYear ? symbols[index % symbols.count] : String(index + 1), seconds: value)
        }
    }

    /// Typical length of what you watched, in seconds (only videos whose length is known).
    private static func averageLength(of videos: [VideoTally]) -> Double {
        let lengths = videos.compactMap(\.length).filter { $0 > 0 }
        return lengths.isEmpty ? 0 : Double(lengths.totalLength) / Double(lengths.count)
    }
}

/// The measurements the personality is read from. Each personality scores how far past its own
/// threshold you went (1 = just there); the strongest wins, and "The Regular" is the fallback.
struct RecapTraits: Sendable {
    let clock: [Int]
    let videoCount: Int
    let channelCount: Int
    let averageLength: Double
    let topChannelShare: Double
    let finishRate: Double?
    let longestStreak: Int
    var biggestDaySeconds: Double = 0
    var bingeVideos: Int = 0
    var repeatShare: Double = 0
    /// Videos waiting in Watch Later.
    var backlog: Int = 0
    var musicShare: Double = 0
    var podcastShare: Double = 0
    /// Each YouTube category's share of the ordinary videos (see `Recap.categories`).
    var categories: [String: Double] = [:]

    private func share(hours: [Int], weekdays: [Int] = Array(1...7)) -> Double {
        Recap.share(of: clock, hours: hours, weekdays: weekdays)
    }

    func score(_ personality: RecapPersonality) -> Double {
        switch personality {
        case .nightOwl: share(hours: Recap.nightHours) / 0.3
        case .earlyBird: share(hours: Recap.morningHours) / 0.25
        case .lunchBreaker: share(hours: [11, 12, 13]) / 0.3
        // Mostly videos under about five minutes (and enough of them to say so).
        case .snacker: videoCount >= 15 && averageLength > 0 ? (5 * 60) / averageLength / 1.2 : 0
        case .deepDiver: averageLength / (25 * 60)
        case .loyalist: topChannelShare / 0.35
        case .explorer: videoCount >= 15 ? (Double(channelCount) / Double(videoCount)) / 0.6 : 0
        case .completionist: (finishRate ?? 0) / 0.7
        case .sampler: finishRate.map { (1 - $0) / 0.75 } ?? 0
        case .marathoner: Double(longestStreak) / 10
        case .weekender: share(hours: Array(0..<24), weekdays: Recap.weekend) / 0.5
        // Five hours in a day, or ten videos from one channel in a day.
        case .binger: max(biggestDaySeconds / (5 * 3600), Double(bingeVideos) / 10)
        case .rewatcher: videoCount >= 10 ? repeatShare / 0.25 : 0
        // More saved than could be watched: half again as many waiting as were watched.
        case .collector: backlog >= 30 ? Double(backlog) / Double(max(videoCount, 1)) / 1.5 : 0
        case .musicLover: musicShare / 0.4
        case .podcastListener: podcastShare / 0.3
        // A third of what you watch in one subject. "People & Blogs" is where YouTube files
        // anything, so it takes half.
        case .gamer, .scholar, .technologist, .maker, .comedyFan, .sportsFan, .newsHound, .cinephile, .petrolhead, .traveller, .animalLover:
            (personality.category.flatMap { categories[$0] } ?? 0) / 0.33
        case .peopleWatcher: (categories["People & Blogs"] ?? 0) / 0.5
        // Five subjects or more with a real share each, and none of them most of it.
        case .omnivore: (categories.values.max() ?? 1) < 0.4 ? Double(categories.values.filter { $0 >= 0.1 }.count) / 5 : 0
        case .regular: 1
        }
    }

    /// Only those past their threshold, and The Regular when none is. The strongest about what you
    /// watch leads when there is one, described by the strongest about how ("The Late-Night Gamer");
    /// the rest follow by strength. With only habits, or only subjects, it's simply strongest first.
    func ranked() -> [RecapPersonality] {
        let scored = RecapPersonality.allCases.filter { $0 != .regular }
            .map { ($0, score($0)) }
            .filter { $0.1 >= 1 }
            // Ties broken by name, so the same watching always gives the same title.
            .sorted { ($0.1, $1.0.rawValue) > ($1.1, $0.0.rawValue) }
            .map(\.0)
        guard !scored.isEmpty else { return [.regular] }
        guard let subject = scored.first(where: \.isAboutContent), let habit = scored.first(where: { !$0.isAboutContent }) else { return scored }
        return [subject, habit] + scored.filter { $0 != subject && $0 != habit }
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
