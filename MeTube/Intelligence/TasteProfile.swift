import Foundation
import Observation
import os
import SwiftData

/// What a profile likes, as a structured record: each part a list of things with a weight, how much
/// it rests on, whether it's rising, and when it was first and last seen. Built on the device from
/// what was watched (the log), liked and saved, what those videos are (`VideoNotes`), and what was
/// asked for more or less of. Newer counts for more: a thing not watched for a couple of months fades.
struct TasteProfile: Codable, Sendable, Equatable {
    static let version = 1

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
        var id: String { name }
    }

    struct Music: Codable, Sendable, Equatable {
        var artists: [Entry] = []
        var genres: [Entry] = []
        /// The usual length of a sitting with music, in minutes.
        var sittingMinutes = 0
    }

    struct Rhythm: Codable, Sendable, Equatable {
        /// morning, afternoon, evening or night.
        var part: String
        var kinds: [Entry]
    }

    var version = TasteProfile.version
    var built = Date.now
    /// Viewings it was built from.
    var viewings = 0
    /// Of those, how many had a note.
    var understood = 0
    var music = Music()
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

    var isEmpty: Bool { viewings == 0 }

    // MARK: Using it

    /// How much a video is this person's, from -1 to 1: its channel, what it's about, its kind.
    /// 0 for a video nothing is known about.
    func fit(_ video: VideoSummary) -> Double {
        var score = 0.0
        if let id = video.channelId, let at = channelIds.firstIndex(of: id), channels.indices.contains(at) { score += channels[at].weight * 0.25 }
        let note = VideoNotes.of(video.id)
        let words = Set(TitleWords.of(video.title)).union(note?.topics ?? [])
        score += min(0.45, topics.filter { words.contains($0.name) }.reduce(0) { $0 + $1.weight * 0.25 * (1 + max(0, $1.trend) * 0.4) })
        if let note {
            if let kind = formats.first(where: { $0.name == note.kind }) { score += kind.weight * 0.15 }
            score += min(0.15, moods.filter { note.moods.contains($0.name) }.reduce(0) { $0 + $1.weight * 0.08 })
        }
        let avoided = avoid.filter { words.contains($0.name) || $0.name == note?.kind || $0.name == video.author?.lowercased() }
        score -= min(1, avoided.reduce(0) { $0 + $1.weight * 0.6 })
        return max(-1, min(1, score))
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
    }
}

// MARK: - What was said outright

/// "More Like This", "Less Like This", and what was taken off the profile by hand.
enum TasteSignals {
    struct Said: Codable, Sendable {
        var videoId: String
        var title: String
        var author: String?
        var channelId: String?
        var more: Bool
        var at: Date
    }

    private struct Store: Codable {
        var said: [Said] = []
        /// Names removed in Settings: never put back.
        var removed: Set<String> = []
    }

    private static func file(_ profile: String) -> URL { TasteProfile.folder.appending(path: "signals-\(profile.isEmpty ? "main" : profile).json") }

    private static func load(_ profile: String) -> Store {
        (try? Data(contentsOf: file(profile))).flatMap { try? JSONDecoder().decode(Store.self, from: $0) } ?? Store()
    }

    private static func save(_ store: Store, _ profile: String) {
        if let data = try? JSONEncoder().encode(store) { TasteProfile.write(data, to: file(profile)) }
    }

    static func said(_ profile: String) -> [Said] { load(profile).said }
    static func removed(_ profile: String) -> Set<String> { load(profile).removed }

    static func say(more: Bool, _ video: VideoSummary, profile: String = Profiles.currentId) {
        var store = load(profile)
        store.said.removeAll { $0.videoId == video.id }
        store.said.append(Said(videoId: video.id, title: video.title, author: video.author, channelId: video.channelId, more: more, at: .now))
        if store.said.count > 300 { store.said.removeFirst(store.said.count - 300) }
        save(store, profile)
    }

    static func remove(_ name: String, profile: String = Profiles.currentId) {
        var store = load(profile)
        store.removed.insert(name)
        save(store, profile)
    }

    static func erase(_ profile: String) { try? FileManager.default.removeItem(at: file(profile)) }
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
    }

    private static let halfLife: TimeInterval = 45 * 86_400

    /// Pure: the same viewings always make the same record.
    static func build(from viewings: [Viewing], said: [TasteSignals.Said] = [], removed: Set<String> = [], now: Date = .now,
                      note: (String) -> VideoNote? = VideoNotes.of) -> TasteProfile {
        struct Tally { var weight = 0.0, recent = 0.0, before = 0.0, count = 0, first = Date.distantFuture, last = Date.distantPast }
        var topics: [String: Tally] = [:], formats: [String: Tally] = [:], channels: [String: Tally] = [:], people: [String: Tally] = [:]
        var moods: [String: Tally] = [:], artists: [String: Tally] = [:], genres: [String: Tally] = [:], avoid: [String: Tally] = [:]
        var parts: [String: [String: Tally]] = [:]
        var names: [String: String] = [:]
        var lengths = ["short": 0.0, "medium": 0.0, "long": 0.0]
        var musicSittings: [Double] = []
        let fortnight = now.addingTimeInterval(-14 * 86_400)
        // With nothing older to compare with, nothing is rising.
        let hasPast = viewings.contains { $0.startedAt < fortnight }

        func add(_ name: String, _ weight: Double, at date: Date, to tallies: inout [String: Tally]) {
            guard !name.isEmpty, !removed.contains(name) else { return }
            var tally = tallies[name] ?? Tally()
            tally.weight += weight
            if date >= fortnight { tally.recent += 1 } else if date >= now.addingTimeInterval(-70 * 86_400) { tally.before += 1 }
            tally.count += 1
            tally.first = min(tally.first, date)
            tally.last = max(tally.last, date)
            tallies[name] = tally
        }

        var record = TasteProfile()
        record.built = now
        for viewing in viewings where viewing.startedAt <= now.addingTimeInterval(60) {
            let age = now.timeIntervalSince(viewing.startedAt)
            let fade = pow(0.5, age / halfLife)
            // How much of it was watched; an import says only that it was.
            let share = viewing.seconds <= 0 ? 0.5 : min(1, viewing.seconds / max(60, Double(viewing.length ?? 600)))
            let weight = fade * ((viewing.liked ? 1.2 : 0.25) + share)
            record.viewings += 1
            let found = note(viewing.videoId)
            if found != nil { record.understood += 1 }

            if let id = viewing.channelId, !id.isEmpty, let name = viewing.channelName {
                names[id] = name
                if !removed.contains(name) { add(id, weight, at: viewing.startedAt, to: &channels) }
            }
            if viewing.isMusic {
                let artist = WatchKind.artistName(fromChannel: viewing.channelName ?? "")
                add(artist, weight, at: viewing.startedAt, to: &artists)
                if let genre = found?.genre { add(genre, weight, at: viewing.startedAt, to: &genres) }
                if viewing.seconds > 60 { musicSittings.append(viewing.seconds / 60) }
            } else {
                for topic in found?.topics ?? [] { add(topic, weight, at: viewing.startedAt, to: &topics) }
                if let found { add(found.kind, weight, at: viewing.startedAt, to: &formats) }
                for mood in found?.moods ?? [] { add(mood, weight, at: viewing.startedAt, to: &moods) }
                for person in found?.people ?? [] { add(person, weight, at: viewing.startedAt, to: &people) }
                if let length = viewing.length, length > 0 { lengths[length < 480 ? "short" : length < 1800 ? "medium" : "long", default: 0] += weight }
                // Opened and left almost at once: a little towards avoiding it, when it keeps happening.
                if viewing.seconds > 0, viewing.seconds < 45, (viewing.length ?? 0) > 300 {
                    for topic in found?.topics ?? [] { add(topic, 0.25 * fade, at: viewing.startedAt, to: &avoid) }
                }
            }
            if let found {
                let hour = Calendar.current.component(.hour, from: viewing.startedAt)
                let part = hour < 5 ? "night" : hour < 12 ? "morning" : hour < 18 ? "afternoon" : "evening"
                add(viewing.isMusic ? "music" : found.kind, weight, at: viewing.startedAt, to: &parts[part, default: [:]])
            }
        }
        // What was said outright counts for far more than any one viewing.
        for word in said {
            let found = note(word.videoId)
            let subjects = found?.topics ?? TitleWords.of(word.title).filter { $0.count >= 4 && !TitleWords.common.contains($0) }
            for topic in subjects {
                if word.more { add(topic, 2, at: word.at, to: &topics) } else { add(topic, 1.5, at: word.at, to: &avoid) }
            }
            if !word.more, let author = word.author { add(author.lowercased(), 0.6, at: word.at, to: &avoid) }
            if word.more, let id = word.channelId, let author = word.author { names[id] = author; add(id, 1, at: word.at, to: &channels) }
        }

        func entries(_ tallies: [String: Tally], limit: Int, least: Int = 1) -> [Entry] {
            let kept = tallies.filter { $0.value.count >= least }
            let most = kept.values.map(\.weight).max() ?? 1
            return kept.map { name, tally in
                // The fortnight's rate against the eight weeks before it.
                let rate = tally.recent / 14, earlier = tally.before / 56
                let trend = hasPast && rate + earlier > 0 ? (rate - earlier) / (rate + earlier) : 0
                return Entry(name: name, weight: most > 0 ? (tally.weight / most).squareRoot() : 0, evidence: tally.count, trend: trend, first: tally.first, last: tally.last)
            }
            .sorted { ($0.weight, $1.name) > ($1.weight, $0.name) }
            .prefix(limit).map { $0 }
        }

        record.music = Music(artists: entries(artists, limit: 60), genres: entries(genres, limit: 15),
                             sittingMinutes: musicSittings.isEmpty ? 0 : Int(musicSittings.sorted()[musicSittings.count / 2]))
        record.topics = entries(topics, limit: 80, least: 2)
        record.formats = entries(formats, limit: 20)
        let ranked = entries(channels, limit: 60)
        record.channelIds = ranked.map(\.name)
        record.channels = ranked.map { entry in
            var entry = entry
            entry.name = names[entry.name] ?? entry.name
            return entry
        }
        record.people = entries(people, limit: 30, least: 2)
        record.moods = entries(moods, limit: 16)
        let total = lengths.values.reduce(0, +)
        record.lengths = total > 0 ? lengths.mapValues { $0 / total } : [:]
        record.rhythms = ["morning", "afternoon", "evening", "night"].compactMap { part in
            parts[part].map { Rhythm(part: part, kinds: entries($0, limit: 4)) }
        }
        // Avoided only when it's plainly more than it's watched.
        let wanted = Dictionary(record.topics.map { ($0.name, $0.weight) }, uniquingKeysWith: { first, _ in first })
        record.avoid = avoid.filter { $0.value.weight >= 1 && $0.value.weight > (topics[$0.key]?.weight ?? 0) }
            .map { name, tally in
                Entry(name: name, weight: min(1, tally.weight / 2), evidence: tally.count, trend: 0, first: tally.first, last: tally.last)
            }
            .sorted { ($0.weight, $1.name) > ($1.weight, $0.name) }
        record.current = record.topics.filter { $0.trend > 0.25 && $0.last >= fortnight && (wanted[$0.name] ?? 0) > 0.15 }.prefix(10).map { $0 }
        return record
    }
}

extension LibraryMaintenance {
    /// The last year's viewings, likes and Watch Later, for the profile's record.
    func tasteViewings(profile: String, now: Date = .now) -> [TasteProfile.Viewing] {
        let since = now.addingTimeInterval(-365 * 86_400)
        var sessions = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile && $0.startedAt >= since },
                                                     sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        sessions.fetchLimit = 6_000
        let log = LibraryMaintenance.unique((try? modelContext.fetch(sessions)) ?? [])
        let classifier = WatchKind.Classifier(viewings: log.map(\.viewing))
        var viewings = log.map { session in
            TasteProfile.Viewing(videoId: session.videoId, title: session.title, channelId: session.channelId, channelName: session.channelName,
                                 startedAt: session.startedAt, seconds: session.countedSeconds, length: session.knownLength,
                                 isMusic: classifier.kind(of: session.viewing) == WatchKind.music)
        }
        let liked = Playlist.likedId
        var likes = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.profileId == profile && $0.playlistId == liked },
                                                  sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        likes.fetchLimit = 500
        for item in (try? modelContext.fetch(likes)) ?? [] {
            let music = classifier.kind(of: WatchKind.Viewing(videoId: item.videoId, title: item.title, channelId: item.channelId,
                                                              channelName: item.author, length: item.lengthSeconds, tagged: nil)) == WatchKind.music
            viewings.append(TasteProfile.Viewing(videoId: item.videoId, title: item.title, channelId: item.channelId, channelName: item.author,
                                                 startedAt: item.addedAt, seconds: 0, length: item.lengthSeconds, isMusic: music, liked: true))
        }
        return viewings
    }

    /// Builds and saves the record. Plain arithmetic: well under a second, on this background worker.
    func buildTasteProfile(profile: String) -> TasteProfile {
        let record = TasteProfile.build(from: tasteViewings(profile: profile), said: TasteSignals.said(profile), removed: TasteSignals.removed(profile))
        record.save(profile)
        return record
    }
}
