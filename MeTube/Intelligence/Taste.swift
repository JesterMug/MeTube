import Foundation
import SwiftData
#if !os(tvOS)
import FoundationModels
#endif

/// What a profile likes, from its own library: how much of each channel it has watched lately, and
/// the topics in what it watches. Read by For You, library search and Pick for Me. Never leaves the device.
struct Taste: Sendable {
    /// 0...1 per channel ID, from the last three months of watching (1 = the most watched).
    var channels: [String: Double] = [:]
    /// Videos already in history (so nothing seen is suggested again).
    var watched: Set<String> = []
    /// Recently watched videos, newest first (for finding interests, and artwork for them).
    var recentVideos: [VideoSummary] = []

    var recentTitles: [String] { recentVideos.map(\.title).filter { !$0.isEmpty } }

    func affinity(_ channelId: String?) -> Double { channelId.flatMap { channels[$0] } ?? 0 }
}

extension LibraryMaintenance {
    func taste(profile: String, now: Date = .now) -> Taste {
        let since = now.addingTimeInterval(-90 * 86_400)
        var sessions = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile && $0.startedAt >= since })
        sessions.propertiesToFetch = [\.sessionId, \.channelId, \.seconds]
        var seconds: [String: Double] = [:]
        for session in LibraryMaintenance.unique((try? modelContext.fetch(sessions)) ?? []) {
            guard let channel = session.channelId, !channel.isEmpty else { continue }
            // Each sitting counts a little on its own, so imported viewings (no duration) still register.
            seconds[channel, default: 0] += max(0, session.seconds) + 120
        }
        // Square root: a favourite doesn't drown out everything else.
        let most = seconds.values.max() ?? 1
        let channels = seconds.mapValues { ($0 / most).squareRoot() }

        let history = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile },
                                                   sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        let records = (try? modelContext.fetch(history)) ?? []
        return Taste(channels: channels, watched: Set(records.map(\.videoId)), recentVideos: records.prefix(80).map(\.summary))
    }
}

/// A topic someone watches, with words that tend to appear in its videos' titles.
struct Interest: Codable, Sendable, Hashable {
    let name: String
    let keywords: [String]
    /// Found by Apple Intelligence (otherwise from repeated words in titles).
    var isWritten = false
}

/// The profile's interests, found once every few days and kept on the device.
@MainActor
enum Interests {
    private static let refreshAfter: TimeInterval = 3 * 86_400

    private struct Saved: Codable {
        let interests: [Interest]
        let foundAt: Date
        /// Apple Intelligence was asked (whether or not it managed), so a failure isn't retried until
        /// the next refresh.
        let triedWriting: Bool
    }

    /// Versioned: interests saved by an earlier way of finding them are found again.
    private nonisolated static func key(for profile: String) -> String { "interests.v4.\(profile.isEmpty ? "main" : profile)" }

    /// The interests last found for a profile, without working anything out (one small read). For
    /// context elsewhere, such as the Recap's captions.
    static func saved(profile: String) -> [Interest] {
        guard let data = UserDefaults.standard.data(forKey: key(for: profile)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return [] }
        return saved.interests
    }

    /// A deleted profile's interests go with it.
    nonisolated static func forget(profile: String) {
        UserDefaults.standard.removeObject(forKey: key(for: profile))
    }

    /// One search per profile at a time (the Search page and a tile's page can ask together).
    private static var inFlight: [String: Task<[Interest], Never>] = [:]

    /// Saved ones while fresh; otherwise found again (by Apple Intelligence when it's ready).
    static func current(for taste: Taste) async -> [Interest] {
        #if DEBUG
        if let demo = DemoLaunch.interests { return demo }
        #endif
        let storeKey = key(for: Profiles.currentId)
        let wantsWritten = AppleIntelligence.isReady
        if let data = UserDefaults.standard.data(forKey: storeKey), let saved = try? JSONDecoder().decode(Saved.self, from: data),
           Date.now.timeIntervalSince(saved.foundAt) < refreshAfter, saved.triedWriting || !wantsWritten {
            return saved.interests
        }
        guard taste.recentTitles.count >= 5 else { return [] }
        if let running = inFlight[storeKey] { return await running.value }
        let task = Task<[Interest], Never> {
            var interests = rules(from: taste.recentTitles)
            #if !os(tvOS)
            if wantsWritten, let written = await written(from: taste.recentTitles), !written.isEmpty { interests = written }
            #endif
            if let data = try? JSONEncoder().encode(Saved(interests: interests, foundAt: .now, triedWriting: wantsWritten)) {
                UserDefaults.standard.set(data, forKey: storeKey)
            }
            return interests
        }
        inFlight[storeKey] = task
        let interests = await task.value
        inFlight[storeKey] = nil
        return interests
    }

    /// Words that keep coming up in what you watch (in at least two titles), most frequent first.
    nonisolated static func recurringWords(in titles: [String], limit: Int = 40) -> [(word: String, count: Int)] {
        var counts: [String: Int] = [:]
        for title in titles {
            for word in Set(TitleWords.of(title)) where word.count >= 3 && !TitleWords.common.contains(word) && !word.allSatisfy(\.isNumber) {
                counts[word, default: 0] += 1
            }
        }
        return counts.filter { $0.value >= 2 }
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .prefix(limit)
            .map { ($0.key, $0.value) }
    }

    /// Without Apple Intelligence: each word that keeps coming up is an interest of its own.
    nonisolated static func rules(from titles: [String]) -> [Interest] {
        recurringWords(in: titles).filter { $0.count >= 3 && $0.word.count >= 4 }.prefix(8)
            .map { Interest(name: $0.word.capitalized, keywords: [$0.word]) }
    }

    #if !os(tvOS)
    @Generable
    struct Topics {
        @Guide(description: "Topics formed from the listed words", .count(1...8))
        var topics: [Topic]
    }

    @Generable
    struct Topic {
        @Guide(description: "A short topic name of 1 to 3 words")
        var name: String
        @Guide(description: "Words from the list that belong to this topic")
        var words: [String]
    }

    /// Apple Intelligence groups the recurring words into named topics ("gpu", "nvidia", "rtx" →
    /// Technology). It may only use the words given; anything else it adds is dropped, so every
    /// interest stays grounded in what was actually watched.
    private static func written(from titles: [String]) async -> [Interest]? {
        let recurring = recurringWords(in: titles)
        guard recurring.count >= 3 else { return nil }
        let counts = Dictionary(recurring.map { ($0.word, $0.count) }, uniquingKeysWith: max)
        let session = LanguageModelSession(instructions: """
            You group words from the titles of videos someone watched into the topics they're interested in. \
            Only use words from the list, put related words together, and name each topic in plain \
            \(AppleIntelligence.outputLanguage). Leave out words that don't fit a topic.
            """)
        let list = recurring.map { "\($0.word) (\($0.count))" }.joined(separator: "\n")
        do {
            let response = try await session.respond(to: "Words (with how many videos they appear in):\n\(list)",
                                                     generating: Topics.self, options: GenerationOptions(temperature: 0))
            var used = Set<String>()
            let interests = response.content.topics.compactMap { topic -> (Interest, Int)? in
                let words = topic.words.map { $0.lowercased() }.filter { counts[$0] != nil && used.insert($0).inserted }
                let total = words.reduce(0) { $0 + (counts[$1] ?? 0) }
                let name = topic.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty, total >= 3, !name.isEmpty, name.count <= 30 else { return nil }
                return (Interest(name: name.prefix(1).uppercased() + name.dropFirst(), keywords: words.sorted(), isWritten: true), total)
            }
            return interests.sorted { $0.1 > $1.1 }.map(\.0)
        } catch {
            #if DEBUG
            print("[interests] Apple Intelligence: \(error)")
            #endif
            return nil
        }
    }
    #endif
}

/// Lowercased words of a title, with plurals folded ("openings" → "opening") so they match either way.
enum TitleWords {
    static func of(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { word in
            let word = String(word)
            return word.count > 4 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
        }
    }

    /// Words too common to say anything about a video (or a request for one).
    static let common: Set<String> = [
        "the", "and", "for", "with", "from", "that", "this", "what", "when", "where", "which", "who", "how", "why",
        "your", "you", "they", "them", "their", "about", "into", "over", "just", "like", "more", "most", "best",
        "video", "videos", "official", "full", "part", "episode", "new", "vs", "versus", "ever", "every", "first",
        "last", "week", "weeks", "month", "months", "year", "years", "today", "yesterday", "ago", "day", "days",
        "watched", "watch", "saw", "seen", "one", "some", "thing", "things", "find", "show", "me", "my", "i",
        "a", "an", "of", "to", "in", "on", "is", "it", "at", "by", "or", "be", "was", "are", "did", "do",
        "that's", "there", "here", "have", "has", "had", "will", "can", "get", "got", "make", "made", "really",
        "recap", "highlight", "react", "reaction", "trailer", "live", "short", "game", "play", "playing",
        "funny", "moments", "update", "news", "vlog",
    ]
}
