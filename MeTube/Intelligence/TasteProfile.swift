#if !os(macOS)
import AVFAudio
#endif
import Foundation
import KoTubeUnderstanding
import Observation
import os
import SwiftData

/// What a profile likes, as a structured record: each part a list of things with a weight, how much
/// it rests on, whether it's rising, and when it was first and last seen. Built on the device from
/// what was watched (the log), liked and saved, what those videos are (`VideoNotes`), and what was
/// asked for more or less of. Newer counts for more: a thing not watched for a couple of months fades.
struct TasteProfile: Codable, Sendable, Equatable {
    /// 2: from subjects as they're named, and different videos rather than viewings.
    /// 3: fields, with their subjects and what's narrower under each; skills; what stands out.
    /// 4: subjects placed by `InterestGraph` (a record built the old way isn't taken from another device).
    static let version = 4

    struct Entry: Codable, Sendable, Equatable, Identifiable {
        var name: String
        /// 0…1: 1 is the strongest of its kind.
        var weight: Double
        /// How many viewings it rests on.
        var evidence: Int
        /// -1…1: this fortnight against the time before.
        var trend: Double
        var first: Date
        var last: Date
        /// A subject's field ("gaming"), and for something narrower the subject it's part of ("garry's mod").
        var area: String?
        var parent: String?
        /// Other fields a subject is really in too ("AI" joked about as well as explained).
        var alsoIn: [String]?
        var id: String { name }
    }

    /// Something that stands out, worked out by counting: each can be checked against what it names.
    struct Insight: Codable, Sendable, Equatable, Identifiable {
        var title: String
        var detail: String
        var symbol: String
        var id: String { title }
    }

    struct Music: Codable, Sendable, Equatable {
        var artists: [Entry] = []
        var genres: [Entry] = []
        /// Decades ("1980s").
        var eras: [Entry] = []
        /// The usual length of a sitting with music, in minutes.
        var sittingMinutes = 0

        fileprivate enum CodingKeys: String, CodingKey { case artists, genres, eras, sittingMinutes }
    }

    /// A round number reached, or a long attachment.
    struct Milestone: Codable, Sendable, Equatable, Identifiable {
        var text: String
        var date: Date
        var id: String { text }
    }

    struct Rhythm: Codable, Sendable, Equatable {
        /// morning, afternoon, evening or night.
        var part: String
        var kinds: [Entry]
    }

    private enum CodingKeys: String, CodingKey {
        case version, built, viewings, understood, music, areas, insights, topics, formats, channels, channelIds, people, moods, lengths, rhythms, avoid, current, themes, languages, places, milestones, habits, channelHints
    }

    init() {}

    /// (An earlier version's record has no themes.)
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        built = try values.decode(Date.self, forKey: .built)
        viewings = try values.decode(Int.self, forKey: .viewings)
        understood = try values.decode(Int.self, forKey: .understood)
        music = try values.decode(Music.self, forKey: .music)
        topics = try values.decode([Entry].self, forKey: .topics)
        formats = try values.decode([Entry].self, forKey: .formats)
        channels = try values.decode([Entry].self, forKey: .channels)
        channelIds = try values.decode([String].self, forKey: .channelIds)
        people = try values.decode([Entry].self, forKey: .people)
        moods = try values.decode([Entry].self, forKey: .moods)
        lengths = try values.decode([String: Double].self, forKey: .lengths)
        rhythms = try values.decode([Rhythm].self, forKey: .rhythms)
        avoid = try values.decode([Entry].self, forKey: .avoid)
        current = try values.decode([Entry].self, forKey: .current)
        themes = try values.decodeIfPresent([Theme].self, forKey: .themes) ?? []
        languages = try values.decodeIfPresent([Entry].self, forKey: .languages) ?? []
        places = try values.decodeIfPresent([Rhythm].self, forKey: .places) ?? []
        milestones = try values.decodeIfPresent([Milestone].self, forKey: .milestones) ?? []
        habits = try values.decodeIfPresent(TasteHabits.self, forKey: .habits) ?? TasteHabits()
        areas = try values.decodeIfPresent([Entry].self, forKey: .areas) ?? []
        insights = try values.decodeIfPresent([Insight].self, forKey: .insights) ?? []
        channelHints = try values.decodeIfPresent([String: String].self, forKey: .channelHints)
    }

    /// Which of two records every device keeps: the one built from more read videos, then from more
    /// viewings, then from more of what only some devices can add (an Apple Music library, Apple
    /// Intelligence's themes). On a tie the shared one stays, so devices don't take turns.
    func ranks(above other: TasteProfile) -> Bool {
        if understood != other.understood { return understood > other.understood }
        if viewings != other.viewings { return viewings > other.viewings }
        return richness > other.richness
    }

    /// What only some devices can add to a record.
    var richness: Int { (music.artists.isEmpty ? 0 : 1) + (themes.isEmpty ? 0 : 1) }

    var version = TasteProfile.version
    var built = Date.now
    /// Viewings it was built from.
    var viewings = 0
    /// Of those, how many had a note.
    var understood = 0
    var music = Music()
    /// Fields: gaming, science, food… (`VideoNotes.Area`), each holding the topics filed under it.
    var areas: [Entry] = []
    var insights: [Insight] = []
    var topics: [Entry] = []
    /// Kinds of video: documentary, comedy, tutorial…
    var formats: [Entry] = []
    var channels: [Entry] = []
    /// Their IDs, in the same order.
    var channelIds: [String] = []
    var people: [Entry] = []
    var moods: [Entry] = []
    /// The share of viewings that are short (under 8 minutes), medium and long (over 30).
    var lengths: [String: Double] = [:]
    var rhythms: [Rhythm] = []
    /// What was asked for less of, or is left almost at once again and again.
    var avoid: [Entry] = []
    /// What's rising just now.
    var current: [Entry] = []
    /// The topics gathered under a few names (Apple Intelligence's wording; the topics are always this record's own).
    var themes: [Theme] = []
    /// What each channel's videos usually are, by channel name ("mostly gameplay: Garry's Mod and Minecraft"):
    /// a hint for reading the next one (see `ChannelHints`).
    var channelHints: [String: String]?
    /// Languages, by code.
    var languages: [Entry] = []
    /// What's played where: through headphones, a speaker, the car, a TV (`Rhythm.part`).
    var places: [Rhythm] = []
    var milestones: [Milestone] = []
    /// How it's watched.
    var habits = TasteHabits()

    struct Theme: Codable, Sendable, Equatable, Identifiable {
        var name: String
        var topics: [String]
        var id: String { name }
    }

    var isEmpty: Bool { viewings == 0 }

    // MARK: Using it

    /// How much a video is this person's, from -1 to 1: its channel, what it's about, its kind.
    /// 0 for a video nothing is known about.
    func fit(_ video: VideoSummary, now: Date = .now) -> Double {
        var score = 0.0
        if let id = video.channelId, let at = channelIds.firstIndex(of: id), channels.indices.contains(at) { score += channels[at].weight * 0.25 }
        let note = VideoNotes.of(video.id)
        let title = Set(TitleWords.of(video.title)), subjects = Set((note?.topics ?? []).map(Topic.key))
        func about(_ topic: String) -> Bool { Topic.fits(topic, title: title, subjects: subjects) }
        score += min(0.45, topics.filter { about($0.name) }.reduce(0) { $0 + $1.weight * 0.25 * (1 + max(0, $1.trend) * 0.4) })
        if let note {
            // Its field: something new in a field that's watched a lot is likelier wanted than something from nowhere.
            if let area = note.area, let field = areas.first(where: { $0.name == area }) { score += field.weight * 0.1 }
            if let kind = formats.first(where: { $0.name == note.kind }) { score += kind.weight * 0.15 }
            // What's usually watched at this time of day.
            if let usual = rhythms.first(where: { $0.part == Self.part(of: now) })?.kinds.first(where: { $0.name == note.kind }) { score += usual.weight * 0.08 }
            if let place = ListeningPlace.current, let usual = places.first(where: { $0.part == place })?.kinds.first(where: { $0.name == note.kind }) { score += usual.weight * 0.05 }
            // A language hardly ever watched counts a little against it.
            if let language = note.language, languages.reduce(0, { $0 + $1.evidence }) >= 30, !languages.contains(where: { $0.name == language }) { score -= 0.08 }
            score += min(0.15, moods.filter { note.moods.contains($0.name) }.reduce(0) { $0 + $1.weight * 0.08 })
        }
        score += habits.fit(video, note: note, now: now, after: TasteMoment.kind)
        let avoided = avoid.filter { about($0.name) || $0.name == note?.kind || $0.name == video.author?.lowercased() }
        score -= min(1, avoided.reduce(0) { $0 + $1.weight * 0.6 })
        return max(-1, min(1, score))
    }

    static func part(of date: Date) -> String {
        let hour = Calendar.current.component(.hour, from: date)
        return hour < 5 ? "night" : hour < 12 ? "morning" : hour < 18 ? "afternoon" : "evening"
    }

    /// Why a video fits, the strongest first: "You watch a lot about chess". Empty when nothing says so.
    func reasons(for video: VideoSummary) -> [String] {
        var found: [(String, Double)] = []
        if let id = video.channelId, let at = channelIds.firstIndex(of: id), channels.indices.contains(at), channels[at].weight > 0.15 {
            found.append(("You watch \(channels[at].name)", channels[at].weight))
        }
        let note = VideoNotes.of(video.id)
        let title = Set(TitleWords.of(video.title)), subjects = Set((note?.topics ?? []).map(Topic.key))
        func about(_ topic: String) -> Bool { Topic.fits(topic, title: title, subjects: subjects) }
        let shared = topics.filter { $0.weight > 0.15 && about($0.name) }.prefix(2)
        for topic in shared { found.append((topic.trend > 0.3 ? "You've been watching more about \(topic.name)" : "You watch videos about \(topic.name)", topic.weight)) }
        if let note, let kind = formats.first(where: { $0.name == note.kind }), kind.weight > 0.3 {
            found.append(("You often watch this kind of video", kind.weight * 0.6))
        }
        if shared.isEmpty, let area = note?.area, let field = areas.first(where: { $0.name == area }), field.weight > 0.4 {
            found.append(("You watch a lot of \(Self.areaName(area).lowercased())", field.weight * 0.5))
        }
        let artist = artist(video.author.map(WatchKind.artistName(fromChannel:)))
        if artist > 0.15, let author = video.author { found.append(("You listen to \(WatchKind.artistName(fromChannel: author))", artist)) }
        return found.sorted { $0.1 > $1.1 }.prefix(3).map(\.0)
    }

    /// How much an artist is this person's, 0…1.
    func artist(_ name: String?) -> Double {
        guard let name, !name.isEmpty else { return 0 }
        return music.artists.first { AppleMusic.sameArtist($0.name, name) }?.weight ?? 0
    }

    /// What's strongest, for the model's benefit and the Settings page: never sentences.
    var isWorthUsing: Bool { viewings >= 10 }
}

// MARK: - Keeping

extension TasteProfile {
    static let enabledKey = "personalisation.enabled"
    /// Settings › Personalisation (on unless turned off).
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Beside the library, readable only after the device has been unlocked once since it started.
    static var folder: URL {
        #if os(tvOS)
        let base = URL.cachesDirectory
        #else
        let base = URL.applicationSupportDirectory
        #endif
        let url = base.appending(path: "MeTube/Taste", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func write(_ data: Data, to file: URL) {
        #if os(macOS)
        try? data.write(to: file, options: .atomic)
        #else
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #endif
        // Worked out again from the library when it's needed: not worth a place in backups.
        var file = file
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    static func file(_ profile: String) -> URL { folder.appending(path: "profile-\(profile.isEmpty ? "main" : profile).json") }

    private static let cache = OSAllocatedUnfairLock<[String: TasteProfile]>(initialState: [:])

    /// The profile showing's record; empty when there's none, or Personalisation is off.
    static func current(_ profile: String = Profiles.currentId) -> TasteProfile {
        guard isEnabled else { return TasteProfile() }
        return saved(profile)
    }

    static func saved(_ profile: String = Profiles.currentId) -> TasteProfile {
        if let known = cache.withLock({ $0[profile] }) { return known }
        let read = (try? Data(contentsOf: file(profile))).flatMap { try? JSONDecoder().decode(TasteProfile.self, from: $0) }
        let record = read.flatMap { $0.version == version ? $0 : nil } ?? TasteProfile()
        cache.withLock { $0[profile] = record }
        return record
    }

    func save(_ profile: String) {
        Self.cache.withLock { $0[profile] = self }
        if let data = try? JSONEncoder().encode(self) { Self.write(data, to: Self.file(profile)) }
    }

    /// Clear History, Erase, or the profile deleted.
    static func erase(_ profile: String) {
        cache.withLock { $0[profile] = TasteProfile() }
        try? FileManager.default.removeItem(at: file(profile))
        TasteSignals.erase(profile)
        TastePassedOver.erase(profile)
    }
}

// MARK: - What was said outright

/// "More Like This", "Less Like This", what was taken off the profile by hand, and the small signs of
/// interest that watching alone doesn't show (shared, downloaded, searched for, gone back over).
enum TasteSignals {
    struct Said: Codable, Sendable, Equatable {
        var videoId: String
        var title: String
        var author: String?
        var channelId: String?
        var more: Bool
        var at: Date
    }

    enum Act: String, Codable, Sendable {
        case shared, downloaded, searched, rewound, watchedTogether
        /// Jumped to a chapter or turned captions on by hand; skipped forward through most of it.
        case chapter, captioned, skippedThrough
        /// Went back over a part; left for good part-way.
        case replayedPart, leftAt
        /// Played faster or slower than usual (`Sign.rate`): says how it's watched, not whether it's liked.
        case sped
        /// A notification of a new video: opened, or swiped away.
        case openedAlert, dismissedAlert
        /// Started again from the beginning: wanted again.
        case restarted
        /// A video not seen before, jumped to its end after little of it: not for them.
        case skimmedToEnd
        /// One seen before, moved through quickly: looking for a part, which says nothing either way.
        case searchedWithin
        /// Playing as the sleep timer ran (or stopped it): half heard at most, and leaving it says nothing.
        case asleep

        /// Towards liking it: far less than saying so.
        var weight: Double {
            switch self {
            case .shared, .watchedTogether: 0.8
            case .downloaded: 0.6
            case .rewound: 0.35
            case .searched: 0.3
            case .chapter: 0.25
            case .captioned: 0.2
            case .skippedThrough: -0.4
            case .replayedPart: 0.5
            case .leftAt: -0.25
            case .sped: 0
            case .openedAlert: 0.4
            case .dismissedAlert: -0.15
            case .restarted: 0.4
            case .skimmedToEnd: -0.3
            case .searchedWithin, .asleep: 0
            }
        }
    }

    struct Sign: Codable, Sendable, Equatable {
        var act: Act
        /// Empty for a search.
        var videoId: String
        /// The video's title, or what was searched for.
        var text: String
        var at: Date
        /// Where in it, and how long it is.
        var seconds: Double?
        var length: Double?
        /// The speed it was played at, and the channel a notification was from.
        var rate: Double?
        var channelId: String?
    }

    struct Found: Codable, Sendable, Equatable {
        var videoId: String
        /// `FoundWay`.
        var how: String
        var at: Date
    }

    struct Forgotten: Codable, Sendable, Equatable {
        var videoId: String
        var from: Date
        var to: Date

        func covers(_ id: String, _ date: Date) -> Bool { id == videoId && date >= from && date < to }
    }

    struct Play: Codable, Sendable, Equatable {
        var videoId: String
        var place: String
        var at: Date
    }

    struct Store: Codable, Sendable, Equatable {
        var said: [Said] = []
        /// Names removed in Settings: never put back.
        var removed: Set<String> = []
        var signs: [Sign] = []
        /// Where videos were played (the last few hundred).
        var plays: [Play] = []
        /// How videos were come to (the last few hundred).
        var found: [Found] = []
        /// When it was all erased: anything older, from any device, stays gone.
        var erased: Date?
        /// Videos not to be counted ("Don't Count This Video").
        var ignored: Set<String> = []
        /// When each name or video was taken out, and when it was put back: the later word holds, on every device.
        var removedAt: [String: Date] = [:]
        var restoredAt: [String: Date] = [:]

        /// Where "More Like This" or "Less Like This" being taken back is kept (among `removedAt`).
        static func saidKey(_ videoId: String) -> String { "said:\(videoId)" }

        /// What's been put back since it was taken out is in again.
        mutating func settle() {
            for (key, back) in restoredAt where back >= (removedAt[key] ?? .distantPast) {
                removed.remove(key)
                ignored.remove(key)
            }
            // What was said of a video and taken back since stays taken back, on every device (said again later, it stands).
            said.removeAll { word in removedAt[Self.saidKey(word.videoId)].map { $0 >= word.at } ?? false }
        }
        /// Videos taken out of History: their signs from then (all of them up to `to`, or one day's) stay gone on every device.
        var forgotten: [Forgotten] = []

        init() {}

        /// (Written by an earlier version: no signs.)
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            said = try values.decodeIfPresent([Said].self, forKey: .said) ?? []
            removed = try values.decodeIfPresent(Set<String>.self, forKey: .removed) ?? []
            // (One from a newer version, of a kind this one doesn't know, is passed over.)
            signs = try values.decodeIfPresent([Known<Sign>].self, forKey: .signs)?.compactMap(\.value) ?? []
            plays = try values.decodeIfPresent([Play].self, forKey: .plays) ?? []
            found = try values.decodeIfPresent([Found].self, forKey: .found) ?? []
            erased = try values.decodeIfPresent(Date.self, forKey: .erased)
            forgotten = try values.decodeIfPresent([Forgotten].self, forKey: .forgotten) ?? []
            ignored = try values.decodeIfPresent(Set<String>.self, forKey: .ignored) ?? []
            removedAt = try values.decodeIfPresent([String: Date].self, forKey: .removedAt) ?? [:]
            restoredAt = try values.decodeIfPresent([String: Date].self, forKey: .restoredAt) ?? [:]
        }

        private enum CodingKeys: String, CodingKey { case said, removed, signs, plays, found, erased, forgotten, ignored, removedAt, restoredAt }

        /// Without what was taken out of History.
        mutating func dropForgotten() {
            guard !forgotten.isEmpty else { return }
            let byVideo = Dictionary(grouping: forgotten, by: \.videoId)
            func gone(_ id: String, _ at: Date) -> Bool { byVideo[id]?.contains { $0.covers(id, at) } ?? false }
            signs.removeAll { gone($0.videoId, $0.at) }
            plays.removeAll { gone($0.videoId, $0.at) }
            found.removeAll { gone($0.videoId, $0.at) }
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(said, forKey: .said)
            // In order, so the same thing is always the same bytes.
            try values.encode(removed.sorted(), forKey: .removed)
            try values.encode(signs, forKey: .signs)
            try values.encode(plays, forKey: .plays)
            try values.encode(found, forKey: .found)
            try values.encodeIfPresent(erased, forKey: .erased)
            if !forgotten.isEmpty { try values.encode(forgotten, forKey: .forgotten) }
            if !ignored.isEmpty { try values.encode(ignored.sorted(), forKey: .ignored) }
            if !removedAt.isEmpty { try values.encode(removedAt, forKey: .removedAt) }
            if !restoredAt.isEmpty { try values.encode(restoredAt, forKey: .restoredAt) }
        }

        var isEmpty: Bool { said.isEmpty && removed.isEmpty && signs.isEmpty && plays.isEmpty && found.isEmpty && erased == nil && forgotten.isEmpty && ignored.isEmpty }
    }

    private struct Known<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    private static let lock = OSAllocatedUnfairLock()

    private static func file(_ profile: String) -> URL { TasteProfile.folder.appending(path: "signals-\(profile.isEmpty ? "main" : profile).json") }

    /// As last read or written (only ever touched inside `lock`): asked for by every video's buttons,
    /// which shouldn't each open and decode a file on the main thread.
    nonisolated(unsafe) private static var known: [String: Store] = [:]

    /// Its file was changed or removed from outside (a check does): read again next time.
    static func reread(_ profile: String) { lock.withLock { known[profile] = nil } }

    private static func read(_ profile: String) -> Store {
        if let store = known[profile] { return store }
        let store = (try? Data(contentsOf: file(profile))).flatMap { try? JSONDecoder().decode(Store.self, from: $0) } ?? Store()
        known[profile] = store
        return store
    }

    static func load(_ profile: String) -> Store { lock.withLock { read(profile) } }

    /// One change at a time: these come from the main thread and the background worker.
    private static func change(_ profile: String, _ body: @Sendable (inout Store) -> Void) {
        lock.withLock {
            var store = read(profile)
            body(&store)
            store.said = Array(store.said.sorted { $0.at < $1.at }.suffix(300))
            store.signs = Array(store.signs.sorted { $0.at < $1.at }.suffix(400))
            store.plays = Array(store.plays.sorted { $0.at < $1.at }.suffix(300))
            store.found = Array(store.found.sorted { $0.at < $1.at }.suffix(300))
            store.forgotten = Array(store.forgotten.sorted { $0.to < $1.to }.suffix(400))
            for keep in [\Store.removedAt, \Store.restoredAt] where store[keyPath: keep].count > 800 {
                store[keyPath: keep] = Dictionary(uniqueKeysWithValues: store[keyPath: keep].sorted { $0.value > $1.value }.prefix(600).map { ($0.key, $0.value) })
            }
            store.settle()
            store.dropForgotten()
            known[profile] = store
            if let data = try? JSONEncoder().encode(store) { TasteProfile.write(data, to: file(profile)) }
        }
    }

    static func say(more: Bool, _ video: VideoSummary, profile: String = Profiles.currentId) {
        let said = Said(videoId: video.id, title: video.title, author: video.author, channelId: video.channelId, more: more, at: .now)
        change(profile) { store in
            store.said.removeAll { $0.videoId == said.videoId }
            store.said.append(said)
        }
    }

    /// A small sign, at most once a day for the same thing. Off the main thread: it's a file.
    static func note(_ act: Act, videoId: String = "", text: String, seconds: Double? = nil, length: Double? = nil, rate: Double? = nil, channelId: String? = nil,
                     profile: String = Profiles.currentId) {
        guard TasteProfile.isEnabled, !text.isEmpty else { return }
        let sign = Sign(act: act, videoId: videoId, text: String(text.prefix(120)), at: .now, seconds: seconds?.rounded(), length: length?.rounded(), rate: rate, channelId: channelId)
        Task.detached(priority: .utility) {
            change(profile) { store in
                guard !store.signs.contains(where: { $0.act == sign.act && $0.videoId == sign.videoId && $0.text == sign.text
                    && abs(($0.seconds ?? 0) - (sign.seconds ?? 0)) < 60 && sign.at.timeIntervalSince($0.at) < 86_400 }) else { return }
                store.signs.append(sign)
            }
        }
    }

    /// Where a video was played, once a day for each video and place.
    static func played(_ videoId: String, at place: String, profile: String = Profiles.currentId) {
        guard TasteProfile.isEnabled, WatchLog.isEnabled else { return }
        let play = Play(videoId: videoId, place: place, at: .now)
        Task.detached(priority: .utility) {
            change(profile) { store in
                guard !store.plays.contains(where: { $0.videoId == videoId && $0.place == place && play.at.timeIntervalSince($0.at) < 86_400 }) else { return }
                store.plays.append(play)
            }
        }
    }

    static func came(to videoId: String, by way: FoundWay, profile: String = Profiles.currentId) {
        guard TasteProfile.isEnabled, WatchLog.isEnabled else { return }
        let found = Found(videoId: videoId, how: way.rawValue, at: .now)
        Task.detached(priority: .utility) { change(profile) { $0.found.append(found) } }
    }

    /// Taken out of History: the small signs from its watching go too (what was said outright stays, until
    /// it's taken back). `days` nil: all of it, up to now.
    static func forget(_ videoId: String, days: Set<Date>?, profile: String = Profiles.currentId) async {
        let spans: [Forgotten] = days.map { days in
            days.map { Forgotten(videoId: videoId, from: $0, to: Calendar.current.date(byAdding: .day, value: 1, to: $0) ?? $0.addingTimeInterval(86_400)) }
        } ?? [Forgotten(videoId: videoId, from: .distantPast, to: .now)]
        // (A file: off the main thread, and done before the record is made again.)
        await Task.detached(priority: .userInitiated) {
            change(profile) { store in
                if days == nil { store.forgotten.removeAll { $0.videoId == videoId } }
                store.forgotten += spans
            }
        }.value
    }

    /// "Don't Count This Video": out of the record, and what was said of it with it.
    static func ignore(_ videoId: String, profile: String = Profiles.currentId) async {
        await Task.detached(priority: .userInitiated) {
            change(profile) { store in
                store.ignored.insert(videoId)
                store.removedAt[videoId] = .now
                store.said.removeAll { $0.videoId == videoId }
                store.signs.removeAll { $0.videoId == videoId }
            }
        }.value
    }

    static func remove(_ name: String, profile: String = Profiles.currentId) {
        change(profile) { store in
            store.removed.insert(name)
            store.removedAt[name] = .now
        }
    }

    /// "More Like This" or "Less Like This" taken back: as if nothing had been said of it.
    static func unsay(_ videoId: String, profile: String = Profiles.currentId) {
        change(profile) { store in
            store.said.removeAll { $0.videoId == videoId }
            store.removedAt[Store.saidKey(videoId)] = .now
        }
    }

    /// Put back: a name taken out of the record, or a video told not to count.
    static func restore(_ key: String, profile: String = Profiles.currentId) {
        change(profile) { $0.restoredAt[key] = .now }
    }

    /// Everything both this device and another know; the newest word on a video wins.
    static func merge(_ theirs: Store?, profile: String) -> Store {
        change(profile) { store in
            guard let theirs else { return }
            let erased = [store.erased, theirs.erased].compactMap { $0 }.max()
            // Erased on one device: what the other took out before that goes too, whichever it was (one that
            // hadn't heard of it yet sends what it still has). What was taken out since stays out.
            func since(_ names: Set<String>, in side: Store) -> Set<String> {
                guard let erased, side.erased != erased else { return names }
                return names.filter { (side.removedAt[$0] ?? .distantPast) > erased }
            }
            let removed = since(store.removed, in: store).union(since(theirs.removed, in: theirs))
            let ignored = since(store.ignored, in: store).union(since(theirs.ignored, in: theirs))
            store.erased = erased
            var words: [String: Said] = [:]
            for said in (store.said + theirs.said).sorted(by: { $0.at < $1.at }) { words[said.videoId] = said }
            store.said = Array(words.values)
            store.removed = removed
            for sign in theirs.signs where !store.signs.contains(sign) { store.signs.append(sign) }
            for play in theirs.plays where !store.plays.contains(play) { store.plays.append(play) }
            for way in theirs.found where !store.found.contains(way) { store.found.append(way) }
            for span in theirs.forgotten where !store.forgotten.contains(span) { store.forgotten.append(span) }
            store.ignored = ignored
            store.removedAt.merge(theirs.removedAt) { max($0, $1) }
            store.restoredAt.merge(theirs.restoredAt) { max($0, $1) }
            if let erased { store.removedAt = store.removedAt.filter { $0.value > erased }; store.restoredAt = store.restoredAt.filter { $0.value > erased } }
            store.settle()
            store.said.removeAll { store.ignored.contains($0.videoId) }
            store.signs.removeAll { store.ignored.contains($0.videoId) }
            // (Forgotten before everything was erased: nothing left for it to cover.)
            if let erased { store.forgotten.removeAll { $0.to < erased } }
            if let erased {
                store.said.removeAll { $0.at < erased }
                store.signs.removeAll { $0.at < erased }
                store.plays.removeAll { $0.at < erased }
                store.found.removeAll { $0.at < erased }
            }
        }
        return load(profile)
    }

    /// Forgotten here, and (through the sync) everywhere.
    static func erase(_ profile: String) {
        lock.withLock {
            var store = Store()
            store.erased = .now
            known[profile] = store
            if let data = try? JSONEncoder().encode(store) { TasteProfile.write(data, to: file(profile)) }
        }
    }
}

// MARK: - Building it

extension TasteProfile {
    /// A viewing, as the builder sees it.
    struct Viewing: Sendable {
        var videoId: String
        var title: String
        var channelId: String?
        var channelName: String?
        var startedAt: Date
        var seconds: Double
        var length: Int?
        var isMusic: Bool
        /// Liked or saved on purpose, not only watched.
        var liked = false
        /// Its time was measured, not guessed at.
        var isMeasured = true
        /// How much it says: 1 for a like; less for a video kept in a playlist, less again for one put by for later.
        var worth = 1.0
    }

    /// A channel subscribed to: chosen, whatever's been watched of it.
    struct Followed: Sendable {
        var channelId: String
        var name: String
        var at: Date
    }

    private static let halfLife: TimeInterval = 45 * 86_400

    /// Pure: the same viewings always make the same record.
    static func build(from viewings: [Viewing], said: [TasteSignals.Said] = [], signs: [TasteSignals.Sign] = [], plays: [TasteSignals.Play] = [], found ways: [TasteSignals.Found] = [], passedOver: [String: Date] = [:], artists library: [String: Double] = [:],
                      following: [Followed] = [], removed: Set<String> = [], now: Date = .now,
                      note read: (String) -> VideoNote? = VideoNotes.of, checks: CloudCheck.Kept = CloudChecks.kept) -> TasteProfile {
        // Each video as it was read, but for the kind of an odd one out (see `kinds`).
        let usual = kinds(of: viewings, note: read)
        func note(_ id: String) -> VideoNote? {
            guard var found = read(id) else { return nil }
            if let kind = usual[id] { found.kind = kind }
            // Read before kinds and fields were told apart, and not yet read again: its "kind" may be a field.
            if found.version < 3, Self.onceKinds.contains(found.kind) { found.kind = "other" }
            // Checked by the larger model: what it's of and about, and what it's only set in, as it found.
            if let checked = checks.checked[id] { found.take(checked) }
            return found
        }
        struct Tally { var weight = 0.0, recent = 0.0, before = 0.0, count = 0, first = Date.distantFuture, last = Date.distantPast, videos: [String: Int] = [:] }
        /// Tallies under names now kept as one, added together: a video both were seen in counts once.
        func merging(_ tallies: [String: Tally], _ names: [String: String]) -> [String: Tally] {
            var merged: [String: Tally] = [:]
            for (name, tally) in tallies {
                let key = names[name] ?? name
                guard var kept = merged[key] else { merged[key] = tally; continue }
                let both = Set(kept.videos.keys).intersection(tally.videos.keys).count
                kept.weight += tally.weight
                kept.recent += tally.recent
                kept.before += tally.before
                kept.count += tally.count - both
                kept.first = min(kept.first, tally.first)
                kept.last = max(kept.last, tally.last)
                kept.videos.merge(tally.videos, uniquingKeysWith: +)
                merged[key] = kept
            }
            return merged
        }
        var topics: [String: Tally] = [:], formats: [String: Tally] = [:], channels: [String: Tally] = [:], people: [String: Tally] = [:]
        var moods: [String: Tally] = [:], artists: [String: Tally] = [:], genres: [String: Tally] = [:], avoid: [String: Tally] = [:]
        var parts: [String: [String: Tally]] = [:], places: [String: [String: Tally]] = [:]
        var eras: [String: Tally] = [:], languages: [String: Tally] = [:], areas: [String: Tally] = [:]
        // What each video said about where its subjects belong (see `InterestGraph`), and what its channel is.
        var sightings: [InterestGraph.Sighting] = []
        var channelSightings: [ChannelHints.Sighting] = []
        var names: [String: String] = [:]
        var lengths = ["short": 0.0, "medium": 0.0, "long": 0.0]
        var musicSittings: [Double] = []
        let fortnight = now.addingTimeInterval(-14 * 86_400)
        // With nothing older to compare with, nothing is rising.
        let hasPast = viewings.contains { $0.startedAt < fortnight }

        // `video`: told apart by video. The same one again counts for less each time, and is no more evidence.
        func add(_ name: String, _ weight: Double, at date: Date, to tallies: inout [String: Tally], video: String? = nil) {
            guard !name.isEmpty, !removed.contains(name) else { return }
            var tally = tallies[name] ?? Tally()
            var again = 0
            if let video {
                again = tally.videos[video] ?? 0
                tally.videos[video] = again + 1
            }
            tally.weight += weight / Double(again + 1)
            if again == 0 {
                if date >= fortnight { tally.recent += 1 } else if date >= now.addingTimeInterval(-70 * 86_400) { tally.before += 1 }
                tally.count += 1
            }
            tally.first = min(tally.first, date)
            tally.last = max(tally.last, date)
            tallies[name] = tally
        }

        // A subject under whichever way of writing it is commonest.
        var spellings: [String: [String: Int]] = [:]
        let removedTopics = Set(removed.map(Topic.key))
        /// `field`: the video's own field, where known (a subject that's only that field again adds nothing).
        func addTopic(_ topic: String, _ weight: Double, at date: Date, to tallies: inout [String: Tally], video: String? = nil, field: String? = nil) {
            let key = Topic.key(topic)
            guard !Topic.isGeneral(topic), !Vocabulary.isNoise(topic, field: field), !removedTopics.contains(key) else { return }
            spellings[key, default: [:]][topic, default: 0] += 1
            add(key, weight, at: date, to: &tallies, video: video)
        }
        func spelled(_ key: String) -> String { spellings[key]?.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? key }
        // A person under one name however it's capitalised, and never a channel in its own videos.
        var written: [String: [String: Int]] = [:]
        func addPerson(_ name: String, _ weight: Double, at date: Date, video: String, channel: String?) {
            let key = Self.personKey(name)
            guard key.count >= 2, !removed.contains(where: { Self.personKey($0) == key }), !Self.isChannel(name, channel) else { return }
            written[key, default: [:]][name, default: 0] += 1
            add(key, weight, at: date, to: &people, video: video)
        }
        let musicIds = Set(viewings.filter(\.isMusic).map(\.videoId))
        func isMusic(_ id: String, _ found: VideoNote?) -> Bool { musicIds.contains(id) || found?.genre != nil || ["music", "musicLive"].contains(found?.kind ?? "") }
        let spoken = Self.languages(of: viewings, note: read)

        let cameBy = Dictionary(ways.map { ($0.videoId, $0.how) }, uniquingKeysWith: { _, last in last })
        // Played as a sleep timer ran: within half a day of that sign, a viewing counts for a third, and
        // anything against it (left, skipped) is no sign at all.
        let asleep = Dictionary(grouping: signs.filter { $0.act == .asleep }, by: \.videoId).mapValues { $0.map(\.at) }
        func wasAsleep(_ id: String, _ date: Date) -> Bool { asleep[id]?.contains { abs($0.timeIntervalSince(date)) < 12 * 3600 } ?? false }
        var record = TasteProfile()
        record.built = now
        for viewing in viewings where viewing.startedAt <= now.addingTimeInterval(60) {
            let age = now.timeIntervalSince(viewing.startedAt)
            let fade = pow(0.5, age / halfLife)
            // How much of it was watched; an import says only that it was.
            let share = viewing.seconds <= 0 ? 0.5 : min(1, viewing.seconds / max(60, Double(viewing.length ?? 600)))
            // Looked for, or only what came next.
            let how = viewing.liked ? 1 : cameBy[viewing.videoId].flatMap(FoundWay.worth) ?? 1
            let drowsy = !viewing.liked && wasAsleep(viewing.videoId, viewing.startedAt) ? 0.35 : 1
            let weight = fade * ((viewing.liked ? 1.2 : 0.25) + share) * how * viewing.worth * drowsy
            record.viewings += 1
            let found = note(viewing.videoId)
            if let found, !found.topics.isEmpty || found.genre != nil { record.understood += 1 }

            if let id = viewing.channelId, !id.isEmpty, let name = viewing.channelName {
                names[id] = name
                if !removed.contains(name) { add(id, weight, at: viewing.startedAt, to: &channels) }
            }
            if viewing.isMusic {
                let artist = WatchKind.artistName(fromChannel: viewing.channelName ?? "")
                add(artist, weight, at: viewing.startedAt, to: &artists)
                if let genre = found?.genre { add(genre, weight, at: viewing.startedAt, to: &genres) }
                if let era = found?.era { add("\(era)s", weight, at: viewing.startedAt, to: &eras) }
                if viewing.seconds > 60 { musicSittings.append(viewing.seconds / 60) }
            } else {
                let id = viewing.videoId
                for topic in found?.topics ?? [] { addTopic(topic, weight, at: viewing.startedAt, to: &topics, video: id, field: found?.area) }
                if let area = found?.area, area != "other" { add(area, weight, at: viewing.startedAt, to: &areas, video: id) }
                if let found {
                    sightings.append(InterestGraph.Sighting(video: id, subjects: found.topics.map(Topic.key), field: found.area,
                                                            narrower: found.specific.map(Topic.key)))
                    if let channel = viewing.channelName, !channel.isEmpty {
                        channelSightings.append(ChannelHints.Sighting(channel: channel, kind: found.kind, subject: found.work ?? found.topics.first))
                    }
                }
                if let found, found.kind != "other" { add(found.kind, weight, at: viewing.startedAt, to: &formats, video: id) }
                for mood in found?.moods ?? [] { add(mood, weight, at: viewing.startedAt, to: &moods, video: id) }
                for person in found?.people ?? [] { addPerson(person, weight, at: viewing.startedAt, video: id, channel: viewing.channelName) }
                if let length = viewing.length, length > 0 { lengths[length < 480 ? "short" : length < 1800 ? "medium" : "long", default: 0] += weight }
                // Opened and left almost at once: a little towards avoiding it, when it keeps happening.
                if viewing.seconds > 0, viewing.seconds < 45, (viewing.length ?? 0) > 300 {
                    for topic in found?.topics ?? [] { addTopic(topic, 0.25 * fade, at: viewing.startedAt, to: &avoid, video: id) }
                }
            }
            if let language = spoken[viewing.videoId] { add(language, weight, at: viewing.startedAt, to: &languages, video: viewing.videoId) }
            if let found, viewing.isMusic || found.kind != "other" {
                add(viewing.isMusic ? "music" : found.kind, weight, at: viewing.startedAt, to: &parts[part(of: viewing.startedAt), default: [:]])
            }
        }
        // What was said outright counts for far more than any one viewing.
        for word in said {
            let found = note(word.videoId)
            if isMusic(word.videoId, found) {
                // A song: more of who it's by and its kind of music, not of what it happens to mention.
                let artist = WatchKind.artistName(fromChannel: word.author ?? "")
                if word.more {
                    for _ in 0..<2 { add(artist, 1, at: word.at, to: &artists) }
                    if let genre = found?.genre { add(genre, 1, at: word.at, to: &genres) }
                } else if !artist.isEmpty {
                    add(artist.lowercased(), 0.6, at: word.at, to: &avoid)
                }
                continue
            }
            // (Not read yet: it's read first, never guessed at from single words of its title.)
            for topic in found?.topics ?? [] {
                // (Twice: said outright, it stands on its own.)
                if word.more { for _ in 0..<2 { addTopic(topic, 1, at: word.at, to: &topics) } } else { addTopic(topic, 1.5, at: word.at, to: &avoid) }
            }
            if !word.more, let author = word.author { add(author.lowercased(), 0.6, at: word.at, to: &avoid) }
            if word.more, let id = word.channelId, let author = word.author, !removed.contains(author) { names[id] = author; add(id, 1, at: word.at, to: &channels) }
        }

        // Small signs: shared, downloaded, searched for, gone back over.
        let returned = Dictionary(viewings.filter { !$0.liked }.map { ($0.videoId, $0.startedAt) }, uniquingKeysWith: max)
        // The speed each kind is played at, where it isn't the usual one.
        var speeds: [String: (sum: Double, count: Int)] = [:]
        for sign in signs where sign.at <= now {
            let fade = pow(0.5, now.timeIntervalSince(sign.at) / halfLife)
            // Context only: how a sitting went, not a word for or against what's in it.
            if sign.act == .searchedWithin || sign.act == .asleep { continue }
            if sign.act.weight < 0, wasAsleep(sign.videoId, sign.at) { continue }
            if sign.act == .sped {
                if let rate = sign.rate, let kind = note(sign.videoId)?.kind, kind != "other", !isMusic(sign.videoId, note(sign.videoId)) {
                    speeds[kind] = ((speeds[kind]?.sum ?? 0) + rate, (speeds[kind]?.count ?? 0) + 1)
                }
                continue
            }
            // A notification opened: a word for its channel too.
            if sign.act == .openedAlert, let id = sign.channelId, !id.isEmpty, let name = names[id], !removed.contains(name) { add(id, 0.4 * fade, at: sign.at, to: &channels) }
            if let seconds = sign.seconds, let length = sign.length {
                // Come back to since: it wasn't left for good.
                if sign.act == .leftAt, returned[sign.videoId].map({ $0 > sign.at.addingTimeInterval(600) }) ?? false { continue }
                // That part of it: what's named there.
                for subject in (isMusic(sign.videoId, note(sign.videoId)) ? nil : note(sign.videoId)?.subjects(at: seconds, of: length)) ?? [] {
                    if sign.act.weight >= 0 {
                        addTopic(subject, sign.act.weight * fade, at: sign.at, to: &topics, video: sign.videoId)
                    } else {
                        addTopic(subject, -sign.act.weight * fade, at: sign.at, to: &avoid, video: sign.videoId)
                    }
                }
                if sign.act == .leftAt { continue }
            }
            // A video's own subjects; a search, as it was typed.
            let about = sign.videoId.isEmpty ? nil : note(sign.videoId)
            if isMusic(sign.videoId, about) { continue }
            let subjects = about?.topics ?? (sign.videoId.isEmpty ? Topic.tidy([sign.text]) : [])
            for topic in subjects.prefix(6) {
                if sign.act.weight >= 0 { addTopic(topic, sign.act.weight * fade, at: sign.at, to: &topics) } else { addTopic(topic, -sign.act.weight * fade, at: sign.at, to: &avoid) }
            }
        }
        for play in plays where play.at <= now {
            guard let found = note(play.videoId), found.kind != "other" else { continue }
            add(found.kind, pow(0.5, now.timeIntervalSince(play.at) / halfLife), at: play.at, to: &places[play.place, default: [:]])
        }
        // Shown for days and never opened: a little against what they're about.
        let opened = Set(viewings.map(\.videoId))
        for (id, since) in passedOver where !opened.contains(id) {
            for topic in note(id)?.topics ?? [] { addTopic(topic, 0.2, at: since, to: &avoid, video: id) }
        }
        // Subscribed to: a steady word for the channel, however lately it was watched.
        for channel in following where !channel.channelId.isEmpty && !removed.contains(channel.name) {
            names[channel.channelId] = names[channel.channelId] ?? channel.name
            add(channel.channelId, 0.5, at: min(channel.at, now), to: &channels)
        }
        // The Apple Music library, where it was allowed: artists someone chose to keep.
        for (artist, weight) in library { add(artist, weight, at: now.addingTimeInterval(-15 * 86_400), to: &artists) }

        func entries(_ tallies: [String: Tally], limit: Int, least: Int = 1) -> [Entry] {
            let kept = tallies.filter { $0.value.count >= least }
            let most = kept.values.map(\.weight).max() ?? 1
            return kept.map { name, tally in
                // The fortnight's rate against the eight weeks before it.
                let rate = tally.recent / 14, earlier = tally.before / 56
                let trend = hasPast && rate + earlier > 0 ? (rate - earlier) / (rate + earlier) : 0
                return Entry(name: spelled(name), weight: most > 0 ? (tally.weight / most).squareRoot() : 0, evidence: tally.count, trend: trend, first: tally.first, last: tally.last)
            }
            .sorted { ($0.weight, $1.name) > ($1.weight, $0.name) }
            .prefix(limit).map { $0 }
        }

        record.music = Music(artists: entries(artists, limit: 60), genres: entries(genres, limit: 15), eras: entries(eras, limit: 8),
                             sittingMinutes: musicSittings.isEmpty ? 0 : Int(musicSittings.sorted()[musicSittings.count / 2]))
        // Taken out under one spelling: out under every other too ("open source" and "opensource").
        let removedCompact = Set(removedTopics.map(Vocabulary.compact))
        if !removedCompact.isEmpty { topics = topics.filter { !removedCompact.contains(Vocabulary.compact($0.key)) } }
        // One subject however it's spelt ("death run" and "deathrun"), under the spelling used most.
        let respelt = Vocabulary.spellings(topics.mapValues(\.weight))
        if !respelt.isEmpty {
            topics = merging(topics, respelt)
            avoid = merging(avoid, respelt)
            for (from, to) in respelt { spellings[to, default: [:]].merge(spellings[from] ?? [:], uniquingKeysWith: +) }
            sightings = sightings.map { sighting in
                var sighting = sighting
                sighting.subjects = sighting.subjects.map { respelt[$0] ?? $0 }
                sighting.narrower = sighting.narrower.map { respelt[$0] ?? $0 }
                return sighting
            }
        }
        let keptTopics = entries(topics, limit: 120, least: 2)
        let graph = InterestGraph(sightings: sightings, subjects: Set(keptTopics.map { Topic.key($0.name) }), confirmed: checks.confirmed, rejected: checks.rejected)
        record.topics = keptTopics.map { entry in
            var entry = entry
            let placement = graph[Topic.key(entry.name)]
            entry.area = placement?.field
            entry.alsoIn = placement.flatMap { $0.alsoIn.isEmpty ? nil : $0.alsoIn }
            entry.parent = placement?.parent.map(spelled)
            return entry
        }
        let hints = ChannelHints.build(channelSightings)
        record.channelHints = hints.isEmpty ? nil : hints
        record.areas = entries(areas, limit: 24)
        record.formats = entries(formats, limit: 20)
        let ranked = entries(channels, limit: 60)
        record.channelIds = ranked.map(\.name)
        record.channels = ranked.map { entry in
            var entry = entry
            entry.name = names[entry.name] ?? entry.name
            return entry
        }
        record.people = entries(people, limit: 30, least: 2).map { entry in
            var entry = entry
            entry.name = written[entry.name]?.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? entry.name
            return entry
        }
        record.moods = entries(moods, limit: 16)
        let total = lengths.values.reduce(0, +)
        record.lengths = total > 0 ? lengths.mapValues { $0 / total } : [:]
        record.rhythms = ["morning", "afternoon", "evening", "night"].compactMap { part in
            parts[part].map { Rhythm(part: part, kinds: entries($0, limit: 4)) }
        }
        record.languages = entries(languages, limit: 8, least: 2)
        record.places = places.keys.sorted().map { Rhythm(part: $0, kinds: entries(places[$0] ?? [:], limit: 4)) }
        record.habits = TasteHabits.build(from: viewings, found: ways, removed: removed, now: now, note: { note($0) })
        record.milestones = milestones(in: viewings, names: names.filter { !removed.contains($0.value) }, now: now)
        // Avoided only when it's plainly more than it's watched.
        let wanted = Dictionary(record.topics.map { ($0.name, $0.weight) }, uniquingKeysWith: { first, _ in first })
        record.avoid = avoid.filter { $0.value.weight >= 1 && $0.value.weight > (topics[$0.key]?.weight ?? 0) }
            .map { name, tally in
                Entry(name: spelled(name), weight: min(1, tally.weight / 2), evidence: tally.count, trend: 0, first: tally.first, last: tally.last)
            }
            .sorted { ($0.weight, $1.name) > ($1.weight, $0.name) }
        record.current = record.topics.filter { $0.trend > 0.25 && $0.last >= fortnight && (wanted[$0.name] ?? 0) > 0.15 }.prefix(10).map { $0 }
        record.insights = insights(in: record, now: now)
        // Gone back to again and again: on days of their own, so a video left and picked up isn't one.
        var days: [String: (title: String, days: Set<Int>)] = [:]
        for viewing in viewings where !viewing.liked && !viewing.isMusic && viewing.seconds >= 60 && !viewing.title.isEmpty {
            days[viewing.videoId, default: (viewing.title, [])].days.insert(Int(viewing.startedAt.timeIntervalSince1970 / 86_400))
        }
        if let fast = speeds.filter({ $0.value.count >= 3 }).map({ (kind: $0.key, rate: $0.value.sum / Double($0.value.count), count: $0.value.count) })
            .filter({ abs($0.rate - 1) >= 0.2 }).max(by: { ($0.count, $1.kind) < ($1.count, $0.kind) }), record.insights.count < 8 {
            let speed = (fast.rate * 4).rounded() / 4
            record.insights.append(Insight(title: "\(kindName(fast.kind)) at \(speed.formatted())×", detail: "The speed you usually play it at", symbol: "gauge.with.needle"))
        }
        if let again = days.values.filter({ $0.days.count >= 3 }).max(by: { ($0.days.count, $1.title) < ($1.days.count, $0.title) }), record.insights.count < 8 {
            record.insights.append(Insight(title: "Watched on \(again.days.count) Days", detail: again.title, symbol: "arrow.counterclockwise"))
        }
        return record
    }
}

extension TasteProfile.Music {
    /// (An earlier version's has no eras.)
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(artists: try values.decode([TasteProfile.Entry].self, forKey: .artists), genres: try values.decode([TasteProfile.Entry].self, forKey: .genres),
                  eras: try values.decodeIfPresent([TasteProfile.Entry].self, forKey: .eras) ?? [], sittingMinutes: try values.decode(Int.self, forKey: .sittingMinutes))
    }
}

extension TasteProfile {
    /// The subjects filed under a field, or (given a subject) what's narrower under it.
    func topics(in area: String) -> [Entry] { topics.filter { ($0.area == area || $0.alsoIn?.contains(area) == true) && $0.parent == nil } }
    func topics(under subject: String) -> [Entry] { topics.filter { $0.parent == subject } }

    /// What stands out, the most telling first. Counting only: every one names what it rests on.
    static func insights(in record: TasteProfile, now: Date) -> [Insight] {
        var found: [Insight] = []
        func name(_ area: String) -> String { areaName(area) }
        func percent(_ share: Double) -> String { share.formatted(.percent.precision(.fractionLength(0))) }
        let all = record.areas.reduce(0) { $0 + $1.evidence }
        if let top = record.areas.max(by: { $0.evidence < $1.evidence }), all >= 20, Double(top.evidence) / Double(all) >= 0.3 {
            found.append(Insight(title: "Mostly \(name(top.name))", detail: "\(percent(Double(top.evidence) / Double(all))) of the videos you watch", symbol: "chart.pie"))
        }
        let wide = record.areas.filter { $0.evidence >= 3 }.count
        if wide >= 6 { found.append(Insight(title: "\(wide) Fields", detail: record.areas.filter { $0.evidence >= 3 }.prefix(4).map { name($0.name) }.joined(separator: ", ") + " and more", symbol: "square.grid.2x2")) }
        if let rising = record.current.first {
            found.append(Insight(title: "More \(Topic.display(rising.name)) Lately", detail: "\(rising.evidence) videos, more often in the last two weeks", symbol: "arrow.up.right"))
        }
        let fresh = record.topics.filter { now.timeIntervalSince($0.first) < 21 * 86_400 && $0.evidence >= 3 && $0.parent == nil }
        if let new = fresh.first, new.name != record.current.first?.name {
            found.append(Insight(title: "New: \(Topic.display(new.name))", detail: "First watched \(new.first.formatted(.dateTime.day().month(.wide)))", symbol: "sparkles"))
        }
        if let gone = record.topics.first(where: { $0.evidence >= 5 && now.timeIntervalSince($0.last) > 60 * 86_400 && $0.parent == nil }) {
            found.append(Insight(title: "Less \(Topic.display(gone.name))", detail: "\(gone.evidence) videos, none since \(gone.last.formatted(.dateTime.month(.wide)))", symbol: "arrow.down.right"))
        }
        let kinds = record.habits.finishes.filter { $0.part == .kind && $0.videos >= 5 }
        if let most = kinds.max(by: { $0.share < $1.share }), let least = kinds.min(by: { $0.share < $1.share }), most.share - least.share >= 0.3 {
            found.append(Insight(title: "You Finish \(kindName(most.name))", detail: "\(percent(most.share)) seen through, and \(percent(least.share)) of \(kindName(least.name).lowercased())", symbol: "checkmark.circle"))
        }
        if let length = record.lengths.max(by: { $0.value < $1.value }), length.value >= 0.55 {
            let words = ["short": "Under 8 Minutes", "medium": "8 to 30 Minutes", "long": "Over 30 Minutes"][length.key] ?? length.key
            found.append(Insight(title: "Mostly \(words)", detail: "\(percent(length.value)) of what you watch", symbol: "timer"))
        }
        if let evening = record.rhythms.compactMap({ rhythm in rhythm.kinds.first.map { (rhythm.part, $0) } }).max(by: { $0.1.evidence < $1.1.evidence }), evening.1.evidence >= 8,
           Set(record.rhythms.compactMap { $0.kinds.first?.name }).count > 1 {
            found.append(Insight(title: "\(evening.0.capitalized)s: \(kindName(evening.1.name))", detail: "What you watch most at that time of day", symbol: "clock"))
        }
        if let skill = record.habits.levels.first(where: { ($0.recent ?? $0.level) - $0.level >= 0.4 && $0.videos >= 5 }) {
            found.append(Insight(title: "Going Deeper into \(Topic.display(skill.topic))", detail: "Lately more advanced than before", symbol: "graduationcap"))
        }
        if let channel = record.channels.first, channel.evidence >= 20 {
            found.append(Insight(title: channel.name, detail: "\(channel.evidence) videos: the channel you watch most", symbol: "person.crop.rectangle.stack"))
        }
        if record.languages.count >= 2, let second = record.languages.dropFirst().first, second.evidence >= 5 {
            let named = record.languages.prefix(3).map { Locale.current.localizedString(forIdentifier: $0.name) ?? $0.name }
            found.append(Insight(title: "\(record.languages.count) Languages", detail: named.joined(separator: ", "), symbol: "globe"))
        }
        return Array(found.prefix(8))
    }

    /// "filmAndTV" as "Film & TV".
    /// A name of the record's as it's read: a field, kind or language by its own name, one with capitals of its own (a
    /// channel's, an artist's) as it is, and anything else as a topic.
    static func shownName(_ name: String) -> String {
        // ("filmAndTV", "musicLive": the record's own words.)
        if name.first?.isLowercase == true, name.contains(where: \.isUppercase), !name.contains(" ") { return areaName(name) == name ? kindName(name) : areaName(name) }
        // (Two letters: with three, "cat" would be Catalan.)
        if name.count == 2, let language = Locale.current.localizedString(forLanguageCode: name) { return language }
        return name.contains(where: \.isUppercase) ? name : Topic.display(name)
    }

    static func areaName(_ area: String) -> String {
        switch area {
        case "boardGames": "Board Games"
        case "filmAndTV": "Film & TV"
        case "worldNews": "World News"
        case "internetCulture": "Internet Culture"
        case "trueCrime": "True Crime"
        default: area.prefix(1).uppercased() + area.dropFirst()
        }
    }

    /// "musicLive" as "Music Live".
    static func kindName(_ kind: String) -> String {
        var name = ""
        for letter in kind {
            if letter.isUppercase { name.append(" ") }
            name.append(letter)
        }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// One person, however their name is written.
    static func personKey(_ name: String) -> String { AppleMusic.plain(name) }

    /// The channel itself ("PixelHarbor" in PixelHarbor's videos): who it's by, not who it's about.
    static func isChannel(_ person: String, _ channel: String?) -> Bool {
        guard let channel, !channel.isEmpty else { return false }
        let key = personKey(person)
        return key == personKey(channel) || key == personKey(WatchKind.artistName(fromChannel: channel))
    }

    /// What an earlier version called kinds, and are fields now.
    private static let onceKinds: Set<String> = ["sport", "fitness", "cooking", "travel", "nature", "science", "technology", "history", "art", "craft", "trueCrime",
                                                 "horror", "motivation", "business", "spirituality", "kids", "gamingTalk"]

    /// The kind of a video that's unlike the rest of its channel's. A channel that's nearly all one kind
    /// (commentary, say) is taken to be that for the odd video read as nothing in particular, or as a kind
    /// it has made once in a long while.
    static func kinds(of viewings: [Viewing], note: (String) -> VideoNote?) -> [String: String] {
        var byChannel: [String: [String: String]] = [:]
        for viewing in viewings where !viewing.isMusic {
            guard let id = viewing.channelId, !id.isEmpty, byChannel[id]?[viewing.videoId] == nil, let kind = note(viewing.videoId)?.kind else { continue }
            byChannel[id, default: [:]][viewing.videoId] = kind
        }
        var fixed: [String: String] = [:]
        for videos in byChannel.values where videos.count >= 5 {
            var counts: [String: Int] = [:]
            for kind in videos.values where kind != "other" { counts[kind, default: 0] += 1 }
            guard let most = counts.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), Double(most.value) / Double(videos.count) >= 0.6 else { continue }
            for (video, kind) in videos where kind != most.key && (kind == "other" || (counts[kind] ?? 0) == 1 && videos.count >= 8) { fixed[video] = most.key }
        }
        return fixed
    }

    /// The language each video is in. A title alone can be misread (a few made-up words look Dutch): where
    /// most of a channel's videos are in one language, the odd one out is taken to be in it too.
    static func languages(of viewings: [Viewing], note: (String) -> VideoNote?) -> [String: String] {
        var read: [String: String] = [:], channel: [String: String] = [:]
        var counts: [String: [String: Int]] = [:]
        for viewing in viewings where read[viewing.videoId] == nil {
            guard let language = note(viewing.videoId)?.language else { continue }
            read[viewing.videoId] = language
            if let id = viewing.channelId, !id.isEmpty {
                channel[viewing.videoId] = id
                counts[id, default: [:]][language, default: 0] += 1
            }
        }
        var usual: [String: String] = [:]
        for (id, found) in counts {
            let all = found.values.reduce(0, +)
            if all >= 3, let most = found.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), Double(most.value) / Double(all) >= 0.6 { usual[id] = most.key }
        }
        // One video in a language, from a channel with too few to tell: not enough to say so.
        return read.reduce(into: [:]) { result, entry in
            if let id = channel[entry.key], let most = usual[id] { result[entry.key] = most } else { result[entry.key] = entry.value }
        }
    }

    /// Round numbers reached in the last year, newest first: viewings in all, and of one channel or artist.
    static func milestones(in viewings: [Viewing], names: [String: String], now: Date) -> [Milestone] {
        var found: [Milestone] = []
        let watched = viewings.filter { !$0.liked && $0.startedAt <= now }.sorted { $0.startedAt < $1.startedAt }
        for count in [100, 500, 1_000, 2_500, 5_000] where watched.count >= count {
            found.append(Milestone(text: "\(count.formatted()) videos in a year", date: watched[count - 1].startedAt))
        }
        var counts: [String: Int] = [:]
        for viewing in watched {
            guard let id = viewing.channelId, !id.isEmpty, let name = names[id] else { continue }
            counts[id, default: 0] += 1
            if [50, 100, 250, 500].contains(counts[id] ?? 0) {
                let who = viewing.isMusic ? WatchKind.artistName(fromChannel: name) : name
                found.append(Milestone(text: viewing.isMusic ? "\(counts[id] ?? 0) plays of \(who)" : "\(counts[id] ?? 0) videos from \(who)", date: viewing.startedAt))
            }
        }
        return Array(found.sorted { $0.date > $1.date }.prefix(8))
    }
}

/// Where the sound is going just now: headphones, the device's speaker, the car, a TV. Nil where that
/// can't be told.
enum ListeningPlace {
    static var current: String? {
        #if os(tvOS)
        return "tv"
        #elseif os(macOS)
        return nil
        #else
        guard let port = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType else { return nil }
        switch port {
        case .headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: return "headphones"
        case .builtInSpeaker, .builtInReceiver: return "speaker"
        case .carAudio: return "car"
        case .airPlay, .HDMI: return "tv"
        default: return nil
        }
        #endif
    }

    static func name(_ place: String) -> String {
        switch place {
        case "headphones": "Headphones"
        case "speaker": "Speaker"
        case "car": "Car"
        default: "TV"
        }
    }
}

extension LibraryMaintenance {
    /// The last year's viewings, likes and Watch Later, for the profile's record.
    func tasteViewings(profile: String, now: Date = .now) -> [TasteProfile.Viewing] {
        let since = now.addingTimeInterval(-365 * 86_400)
        var sessions = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile && $0.startedAt >= since },
                                                     sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        sessions.fetchLimit = 6_000
        // (Shorts left out: a glance says little of what you like.)
        let log = LibraryMaintenance.counted((try? modelContext.fetch(sessions)) ?? [])
        let classifier = WatchKind.Classifier(viewings: log.map(\.viewing))
        var viewings = log.map { session in
            TasteProfile.Viewing(videoId: session.videoId, title: session.title, channelId: session.channelId, channelName: session.channelName,
                                 startedAt: session.startedAt, seconds: session.countedSeconds, length: session.knownLength,
                                 isMusic: classifier.kind(of: session.viewing) == WatchKind.music, isMeasured: !session.isEstimated && session.seconds > 0)
        }
        // Liked, kept in a playlist, or put by for later: each chosen, in its measure.
        let liked = Playlist.likedId, later = Playlist.watchLaterId
        var kept = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.profileId == profile }, sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        kept.fetchLimit = 1_500
        var counted = Set<String>()
        for item in ((try? modelContext.fetch(kept)) ?? []).sorted(by: { ($0.playlistId == liked ? 0 : 1, $1.addedAt) < ($1.playlistId == liked ? 0 : 1, $0.addedAt) })
        where counted.insert(item.videoId).inserted {
            let music = classifier.kind(of: WatchKind.Viewing(videoId: item.videoId, title: item.title, channelId: item.channelId,
                                                              channelName: item.author, length: item.lengthSeconds, tagged: nil)) == WatchKind.music
            viewings.append(TasteProfile.Viewing(videoId: item.videoId, title: item.title, channelId: item.channelId, channelName: item.author,
                                                 startedAt: item.addedAt, seconds: 0, length: item.lengthSeconds, isMusic: music, liked: true,
                                                 worth: item.playlistId == liked ? 1 : item.playlistId == later ? 0.3 : 0.6))
        }
        return viewings
    }

    private func following(profile: String) -> [TasteProfile.Followed] {
        ((try? modelContext.fetch(FetchDescriptor<Subscription>(predicate: #Predicate { $0.profileId == profile }))) ?? [])
            .map { TasteProfile.Followed(channelId: $0.channelId, name: $0.name, at: $0.subscribedAt) }
    }

    /// Over all the years there are.
    private func seasons(profile: String) -> [TasteHabits.Season] {
        // (Years of viewings, and nothing in them changes by the hour: worked out once a day, not at every word.)
        let day = Int(Date.now.timeIntervalSince1970 / 86_400)
        let count = (try? modelContext.fetchCount(FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile }))) ?? 0
        if let known = Self.knownSeasons.withLock({ $0[profile] }), known.day == day, count >= known.count, count - known.count < 50 { return known.seasons }
        var all = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile && $0.channelId != nil }, sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        all.fetchLimit = 20_000
        all.propertiesToFetch = [\.channelId, \.channelName, \.startedAt, \.videoId, \.kind]
        let found = TasteHabits.seasons(((try? modelContext.fetch(all)) ?? []).compactMap { session in
            session.isShort ? nil : session.channelId.map { ($0, session.channelName ?? "", session.startedAt) }
        }.filter { !$0.0.isEmpty && !$0.1.isEmpty })
        Self.knownSeasons.withLock { $0[profile] = (day, count, found) }
        return found
    }

    private static let knownSeasons = OSAllocatedUnfairLock<[String: (day: Int, count: Int, seasons: [TasteHabits.Season])]>(initialState: [:])

    /// Builds and saves the record. Plain arithmetic: well under a second, on this background worker.
    func buildTasteProfile(profile: String) -> TasteProfile {
        syncSignals(profile: profile)
        let ids = readableIds(profile: profile)
        syncNotes(profile: profile, ids: ids)
        syncChecks(profile: profile, ids: ids, subjects: Set(TasteProfile.saved(profile).topics.map { Topic.key($0.name) }))
        let signals = TasteSignals.load(profile)
        var record = TasteProfile.build(from: tasteViewings(profile: profile).filter { !signals.ignored.contains($0.videoId) }, said: signals.said, signs: signals.signs, plays: signals.plays, found: signals.found,
                                        passedOver: TastePassedOver.left(profile),
                                        artists: AppleMusicLibrary.artists(profile), following: following(profile: profile), removed: signals.removed)
        record.habits.seasons = seasons(profile: profile)
        record.themes = TasteProfile.saved(profile).themes.filter { theme in theme.topics.contains { name in record.topics.contains { $0.name == name } } }
        if let theirs = syncedTaste(profile: profile, over: record) {
            // Another device has read more of the videos: its record is used here, as it is.
            record = theirs
        } else if record.isWorthUsing {
            publishTaste(record, profile: profile)
        }
        record.save(profile)
        return record
    }
}
