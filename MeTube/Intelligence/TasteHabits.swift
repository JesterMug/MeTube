import Foundation
import os

/// How someone watches, beside what: what they finish, what follows what, how they come to it, how
/// deep they go, the style they stay for, and what comes round each year. Part of the record.
struct TasteHabits: Codable, Sendable, Equatable {
    /// Of those begun, how much is seen through (0…1).
    struct Finish: Codable, Sendable, Equatable, Identifiable {
        enum Part: String, Codable, Sendable { case kind, length, channel, topic }
        var part: Part
        /// A kind, "short"/"medium"/"long", a channel's ID, a topic.
        var key: String
        var name: String
        var share: Double
        var videos: Int
        var id: String { part.rawValue + key }
    }

    struct Follow: Codable, Sendable, Equatable, Identifiable {
        var first: String
        var then: [TasteProfile.Entry]
        var id: String { first }
    }

    /// What's being learned: a subject, how advanced its lessons are, and the parts of it they cover.
    struct Level: Codable, Sendable, Equatable, Identifiable {
        var topic: String
        /// 0 beginner … 2 advanced.
        var level: Double
        var videos: Int
        /// Its field ("boardGames").
        var area: String?
        /// The last two months' lessons alone, when there are a few.
        var recent: Double?
        var first: Date?
        var last: Date?
        /// What's narrower within it: openings, endgames.
        var parts: [Part]?
        var id: String { topic }

        struct Part: Codable, Sendable, Equatable, Identifiable {
            var name: String
            var level: Double
            var videos: Int
            var id: String { name }
        }

        static func name(_ level: Double) -> String { level < 0.6 ? "Beginner" : level < 1.5 ? "Intermediate" : "Advanced" }
    }

    struct Season: Codable, Sendable, Equatable, Identifiable {
        var channelId: String
        var name: String
        var months: [Int]
        var id: String { channelId }
    }

    var finishes: [Finish] = []
    var follows: [Follow] = []
    var found: [TasteProfile.Entry] = []
    var levels: [Level] = []
    var styles: [TasteProfile.Entry] = []
    var seasons: [Season] = []

    init() {}

    /// (Each part may be missing: written by an earlier version.)
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        finishes = (try? values.decodeIfPresent([Finish].self, forKey: .finishes)) ?? []
        follows = (try? values.decodeIfPresent([Follow].self, forKey: .follows)) ?? []
        found = (try? values.decodeIfPresent([TasteProfile.Entry].self, forKey: .found)) ?? []
        levels = (try? values.decodeIfPresent([Level].self, forKey: .levels)) ?? []
        styles = (try? values.decodeIfPresent([TasteProfile.Entry].self, forKey: .styles)) ?? []
        seasons = (try? values.decodeIfPresent([Season].self, forKey: .seasons)) ?? []
    }

    /// How much a video suits these habits: a nudge either way, never the deciding word.
    func fit(_ video: VideoSummary, note: VideoNote?, now: Date, after: String?) -> Double {
        var score = 0.0
        func finishing(_ part: Finish.Part, _ key: String?, _ worth: Double) {
            guard let key, let finish = finishes.first(where: { $0.part == part && $0.key == key }) else { return }
            score += (finish.share - 0.5) * worth
        }
        finishing(.channel, video.channelId, 0.14)
        finishing(.kind, note?.kind, 0.1)
        finishing(.length, video.duration.flatMap(parseDuration).map(Self.length), 0.1)
        if let note {
            if let after, let usual = follows.first(where: { $0.first == after })?.then.first(where: { $0.name == note.kind }) { score += usual.weight * 0.06 }
            if let style = note.style, let mine = styles.first(where: { $0.name == style }) { score += mine.weight * 0.05 }
            if let level = note.level {
                let keys = Set(note.topics.map(Topic.key))
                if let mine = levels.first(where: { keys.contains(Topic.key($0.topic)) }) {
                    let apart = abs(Double(level) - mine.level)
                    score += apart <= 0.6 ? 0.06 : apart >= 1.4 ? -0.08 : 0
                }
            }
        }
        if let channel = video.channelId, let season = seasons.first(where: { $0.channelId == channel }) {
            score += season.months.contains(Calendar.current.component(.month, from: now)) ? 0.12 : 0
        }
        return max(-0.2, min(0.25, score))
    }

    static func length(_ seconds: Int) -> String { seconds < 480 ? "short" : seconds < 1800 ? "medium" : "long" }

    // MARK: Working them out

    static func build(from viewings: [TasteProfile.Viewing], found ways: [TasteSignals.Found] = [], removed: Set<String>, now: Date,
                      note: (String) -> VideoNote?) -> TasteHabits {
        var habits = TasteHabits()
        let measured = viewings.filter { $0.isMeasured && !$0.liked && $0.startedAt <= now }.sorted { $0.startedAt < $1.startedAt }

        // Finishing: the most of each video that was seen, over all its sittings.
        var seen: [String: (seconds: Double, viewing: TasteProfile.Viewing)] = [:]
        for viewing in measured where !viewing.isMusic && (viewing.length ?? 0) >= 90 && viewing.seconds >= 15 {
            seen[viewing.videoId] = ((seen[viewing.videoId]?.seconds ?? 0) + viewing.seconds, viewing)
        }
        var tallies: [Finish.Part: [String: (name: String, done: Double, count: Int)]] = [:]
        for (id, entry) in seen {
            let done = min(1, entry.seconds / Double(entry.viewing.length ?? 1)) >= 0.85 ? 1.0 : 0
            func add(_ part: Finish.Part, _ key: String?, _ name: String) {
                guard let key, !key.isEmpty, !name.isEmpty, !removed.contains(name), !removed.contains(key) else { return }
                var tally = tallies[part, default: [:]][key] ?? (name, 0, 0)
                tally.done += done
                tally.count += 1
                tallies[part, default: [:]][key] = tally
            }
            let found = note(id)
            if let kind = found?.kind, kind != "other" { add(.kind, kind, kind) }
            add(.length, length(entry.viewing.length ?? 0), length(entry.viewing.length ?? 0))
            add(.channel, entry.viewing.channelId, entry.viewing.channelName ?? "")
            for topic in found?.topics ?? [] where !Topic.isGeneral(topic) { add(.topic, Topic.key(topic), topic) }
        }
        for (part, entries) in tallies {
            let least = part == .length ? 5 : 4
            // Towards the middle while it rests on few.
            habits.finishes += entries.filter { $0.value.count >= least }.map { key, tally in
                Finish(part: part, key: key, name: tally.name, share: (tally.done + 1) / (Double(tally.count) + 2), videos: tally.count)
            }.sorted { ($0.videos, $1.key) > ($1.videos, $0.key) }.prefix(part == .topic || part == .channel ? 40 : 20)
        }
        habits.finishes.sort { $0.id < $1.id }

        // What follows what, in one sitting.
        var pairs: [String: [String: (Double, Int, Date)]] = [:]
        func kind(_ viewing: TasteProfile.Viewing) -> String? {
            if viewing.isMusic { return "music" }
            return note(viewing.videoId)?.kind
        }
        for (first, then) in zip(measured, measured.dropFirst()) where first.videoId != then.videoId {
            let gap = then.startedAt.timeIntervalSince(first.startedAt) - first.seconds
            guard gap > -60, gap < 1_200, let a = kind(first), let b = kind(then), a != "other", b != "other" else { continue }
            let old = pairs[a, default: [:]][b] ?? (0, 0, .distantPast)
            pairs[a, default: [:]][b] = (old.0 + pow(0.5, now.timeIntervalSince(then.startedAt) / (45 * 86_400)), old.1 + 1, max(old.2, then.startedAt))
        }
        habits.follows = pairs.keys.sorted().compactMap { first in
            let kept = (pairs[first] ?? [:]).filter { $0.value.1 >= 3 }
            guard let most = kept.values.map(\.0).max(), most > 0 else { return nil }
            return Follow(first: first, then: kept.map { TasteProfile.Entry(name: $0.key, weight: $0.value.0 / most, evidence: $0.value.1, trend: 0, first: $0.value.2, last: $0.value.2) }
                .sorted { ($0.weight, $1.name) > ($1.weight, $0.name) }.prefix(3).map { $0 })
        }

        // How they're come to.
        var ways2: [String: Int] = [:]
        for way in ways where now.timeIntervalSince(way.at) < 90 * 86_400 { ways2[way.how, default: 0] += 1 }
        let all = ways2.values.reduce(0, +)
        if all >= 8 {
            habits.found = ways2.map { TasteProfile.Entry(name: $0.key, weight: Double($0.value) / Double(all), evidence: $0.value, trend: 0, first: now, last: now) }
                .sorted { ($0.weight, $1.name) > ($1.weight, $0.name) }
        }

        // How deep, and in what style: of what was really watched.
        struct Skill { var name: String, sum = 0.0, count = 0, recentSum = 0.0, recentCount = 0, first = Date.distantFuture, last = Date.distantPast, areas: [String: Int] = [:], parts: [String: (name: String, sum: Double, count: Int)] = [:] }
        var levels: [String: Skill] = [:], styles: [String: (Double, Int, Date, Date)] = [:]
        for (id, entry) in seen {
            guard let found = note(id), entry.seconds / Double(entry.viewing.length ?? 1) >= 0.35 else { continue }
            // Of what teaches, under what it's chiefly about (not every word it's filed under).
            if let level = found.level, ["tutorial", "lecture", "explainer"].contains(found.kind),
               let topic = found.topics.first(where: { !Topic.isGeneral($0) && !removed.contains($0) }) {
                let key = Topic.key(topic), at = entry.viewing.startedAt
                var skill = levels[key] ?? Skill(name: topic)
                skill.sum += Double(level)
                skill.count += 1
                if now.timeIntervalSince(at) < 60 * 86_400 { skill.recentSum += Double(level); skill.recentCount += 1 }
                skill.first = min(skill.first, at)
                skill.last = max(skill.last, at)
                if let area = found.area, area != "other" { skill.areas[area, default: 0] += 1 }
                // What's narrower: said to be, or the next thing it's about.
                for part in ([found.specific].compactMap { $0 } + found.topics.dropFirst()).prefix(2) where Topic.key(part) != key && !Topic.isGeneral(part) {
                    let partKey = Topic.key(part), old = skill.parts[partKey] ?? (part, 0, 0)
                    skill.parts[partKey] = (old.name, old.sum + Double(level), old.count + 1)
                }
                levels[key] = skill
            }
            if let style = found.style {
                let old = styles[style] ?? (0, 0, entry.viewing.startedAt, entry.viewing.startedAt)
                styles[style] = (old.0 + pow(0.5, now.timeIntervalSince(entry.viewing.startedAt) / (45 * 86_400)), old.1 + 1, min(old.2, entry.viewing.startedAt), max(old.3, entry.viewing.startedAt))
            }
        }
        habits.levels = levels.values.filter { $0.count >= 3 }.map { skill in
            Level(topic: skill.name, level: skill.sum / Double(skill.count), videos: skill.count,
                  area: skill.areas.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key,
                  recent: skill.recentCount >= 3 ? skill.recentSum / Double(skill.recentCount) : nil, first: skill.first, last: skill.last,
                  parts: skill.parts.values.filter { $0.count >= 2 }.map { Level.Part(name: $0.name, level: $0.sum / Double($0.count), videos: $0.count) }
                      .sorted { ($0.videos, $1.name) > ($1.videos, $0.name) }.prefix(8).map { $0 })
        }
        .sorted { ($0.videos, $1.topic) > ($1.videos, $0.topic) }.prefix(12).map { $0 }
        if let most = styles.values.map(\.0).max(), most > 0 {
            habits.styles = styles.filter { $0.value.1 >= 3 && !removed.contains($0.key) }
                .map { TasteProfile.Entry(name: $0.key, weight: $0.value.0 / most, evidence: $0.value.1, trend: 0, first: $0.value.2, last: $0.value.3) }
                .sorted { ($0.weight, $1.name) > ($1.weight, $0.name) }
        }
        return habits
    }

    /// Channels that come round at the same time each year: most of them watched in one stretch of three
    /// months, in two years or more.
    static func seasons(_ days: [(channelId: String, name: String, at: Date)], calendar: Calendar = .current) -> [Season] {
        var channels: [String: (name: String, months: [Int: Int], years: [Int: Int], count: Int)] = [:]
        for day in days {
            let parts = calendar.dateComponents([.year, .month], from: day.at)
            guard let year = parts.year, let month = parts.month else { continue }
            var entry = channels[day.channelId] ?? (day.name, [:], [:], 0)
            entry.months[month, default: 0] += 1
            entry.years[year, default: 0] += 1
            entry.count += 1
            channels[day.channelId] = entry
        }
        return channels.compactMap { id, entry -> Season? in
            guard entry.count >= 8, entry.years.filter({ $0.value >= 3 }).count >= 2 else { return nil }
            let best = (1...12).map { start in (start, (0..<3).reduce(0) { $0 + (entry.months[(start - 1 + $1) % 12 + 1] ?? 0) }) }.max { ($0.1, $1.0) < ($1.1, $0.0) }
            guard let best, Double(best.1) >= Double(entry.count) * 0.7 else { return nil }
            return Season(channelId: id, name: entry.name, months: (0..<3).map { (best.0 - 1 + $0) % 12 + 1 })
        }
        .sorted { $0.name < $1.name }.prefix(12).map { $0 }
    }
}

// MARK: - How a video was come to

enum FoundWay: String, Sendable, CaseIterable {
    case search, channel, upNext, topPick, playlist, link, home

    /// Looked for, rather than simply played next.
    var worth: Double {
        switch self {
        case .search: 1.3
        case .channel, .link: 1.2
        case .topPick, .playlist, .home: 1
        case .upNext: 0.65
        }
    }

    static func worth(_ raw: String) -> Double? { FoundWay(rawValue: raw)?.worth }

    var name: String {
        switch self {
        case .search: "Searching"
        case .channel: "Channel Pages"
        case .upNext: "Up Next"
        case .topPick: "Top Picks"
        case .playlist: "Playlists"
        case .link: "Links and Alerts"
        case .home: "Home and Library"
        }
    }
}

/// Noted as a video opens, from what was on screen just before.
@MainActor
enum FoundBy {
    private static var searched: (ids: Set<String>, at: Date)?
    private static var channel: (id: String, at: Date)?
    private static var linked: (id: String, at: Date)?

    static func showed(results ids: [String]) { searched = (Set(ids), .now) }
    static func opened(channel id: String) { channel = (id, .now) }
    static func linked(to id: String) { linked = (id, .now) }

    /// Called before the queue hears of the video.
    static func how(_ video: VideoSummary) -> FoundWay {
        let soon = { (date: Date, seconds: Double) in Date.now.timeIntervalSince(date) < seconds }
        if let linked, linked.id == video.id, soon(linked.at, 20) { return .link }
        if AudioOnlyCarry.shared.wasOffered(video.id) { return .upNext }
        if let searched, searched.ids.contains(video.id), soon(searched.at, 900) { return .search }
        if PlayQueue.shared.position(of: video.id) != nil { return .playlist }
        if TopPicksModel.shared.picks.contains(where: { $0.id == video.id }) { return .topPick }
        if let channel, channel.id == video.channelId, soon(channel.at, 900) { return .channel }
        return .home
    }
}

// MARK: - What's shown and never opened

/// Picks shown day after day and left: kept on this device, and counted a little against.
enum TastePassedOver {
    struct Seen: Codable, Sendable {
        var days: Int
        var last: Int
        var since: Date
    }

    private static let store = OSAllocatedUnfairLock<[String: [String: Seen]]>(initialState: [:])
    private static func file(_ profile: String) -> URL { TasteProfile.folder.appending(path: "passed-\(profile.isEmpty ? "main" : profile).json") }

    private static func all(_ profile: String) -> [String: Seen] {
        if let known = store.withLock({ $0[profile] }) { return known }
        let read = (try? Data(contentsOf: file(profile))).flatMap { try? JSONDecoder().decode([String: Seen].self, from: $0) } ?? [:]
        store.withLock { $0[profile] = $0[profile] ?? read }
        return read
    }

    /// On screen a moment: once a day.
    static func showed(_ videoId: String, profile: String = Profiles.currentId, now: Date = .now) {
        guard TasteProfile.isEnabled else { return }
        Task.detached(priority: .utility) { note(videoId, profile: profile, now: now) }
    }

    static func note(_ videoId: String, profile: String, now: Date) {
        _ = all(profile)
        let today = Int(now.timeIntervalSince1970 / 86_400)
        let changed: [String: Seen]? = store.withLock { store in
            var seen = store[profile] ?? [:]
            guard seen[videoId]?.last != today else { return nil }
            seen[videoId] = Seen(days: (seen[videoId]?.days ?? 0) + 1, last: today, since: seen[videoId]?.since ?? now)
            // Not shown for a month: no longer of interest here.
            seen = seen.filter { today - $0.value.last < 30 }
            store[profile] = seen
            return seen
        }
        if changed != nil { write(profile) }
    }

    /// One write at a time, each of what's known when its turn comes: an older one never lands on a newer.
    private static let writing = DispatchQueue(label: "dev.metube.passed-over", qos: .utility)
    private static func write(_ profile: String) {
        writing.async {
            guard let seen = store.withLock({ $0[profile] }), let data = try? JSONEncoder().encode(seen) else { return }
            TasteProfile.write(data, to: file(profile))
        }
    }

    static func everything(_ profile: String) -> [String: Seen] { all(profile) }

    /// A backup's: the more days of each.
    static func restore(_ theirs: [String: Seen], profile: String, since erased: Date?) {
        _ = all(profile)
        let merged: [String: Seen] = store.withLock { store in
            let kept = theirs.filter { seen in erased.map { seen.value.since > $0 } ?? true }
            let merged = (store[profile] ?? [:]).merging(kept) { $0.days >= $1.days ? $0 : $1 }
            store[profile] = merged
            return merged
        }
        if !merged.isEmpty { write(profile) }
    }

    static func opened(_ videoId: String, profile: String = Profiles.currentId) {
        Task.detached(priority: .utility) {
            _ = all(profile)
            let changed: [String: Seen]? = store.withLock { store in
                guard store[profile]?.removeValue(forKey: videoId) != nil else { return nil }
                return store[profile]
            }
            if changed != nil { write(profile) }
        }
    }

    /// 0 for something fresh; more the more days it has been left.
    static func weariness(_ videoId: String, profile: String = Profiles.currentId) -> Double {
        let days = all(profile)[videoId]?.days ?? 0
        return days < 3 ? 0 : min(0.4, Double(days - 2) * 0.1)
    }

    /// Those left for four days or more.
    static func left(_ profile: String) -> [String: Date] { all(profile).filter { $0.value.days >= 4 }.mapValues(\.since) }

    static func erase(_ profile: String) {
        store.withLock { $0[profile] = [:] }
        writing.async { try? FileManager.default.removeItem(at: file(profile)) }
    }
}

/// What was watched just before, for what usually follows it.
enum TasteMoment {
    private static let last = OSAllocatedUnfairLock<(id: String, music: Bool, at: Date)?>(initialState: nil)

    static func watched(_ id: String, music: Bool) { last.withLock { $0 = (id, music, .now) } }

    static var kind: String? {
        guard let last = last.withLock({ $0 }), Date.now.timeIntervalSince(last.at) < 2_400 else { return nil }
        return last.music ? "music" : VideoNotes.of(last.id)?.kind
    }
}
