import os
import SwiftData
import SwiftUI
#if !os(tvOS)
import FoundationModels
#endif

/// Finds videos in your own library (history, Watch Later, Liked, playlists). With Apple Intelligence
/// it understands a request like "the long chess video I didn't finish last week"; without, it matches
/// the words. Either way the search itself runs on the library, on the device.
enum LibrarySearch {
    enum Place: String, Sendable, CaseIterable {
        case anywhere, history, watchLater, liked, playlists
    }

    enum When: String, Sendable, CaseIterable {
        case anytime, today, yesterday, thisWeek, thisMonth, thisYear, longAgo
    }

    enum Length: String, Sendable, CaseIterable {
        case any, short, medium, long
    }

    /// What to look for, however the request was understood.
    struct Filter: Sendable, Equatable {
        var keywords: [String] = []
        var channel: String?
        var place: Place = .anywhere
        var when: When = .anytime
        var unfinished = false
        var length: Length = .any
        /// Understood by Apple Intelligence.
        var isWritten = false

        /// Plain word matching.
        static func words(of text: String) -> Filter {
            Filter(keywords: Array(Set(TitleWords.of(text).filter { $0.count >= 2 && !TitleWords.common.contains($0) })).sorted())
        }
    }

    struct Match: Identifiable, Sendable, Hashable {
        let video: VideoSummary
        /// Where it is: "History", "Watch Later"…
        let place: String
        let date: Date
        var id: String { video.id }
    }

    /// Requests already understood in this run of the app, by their exact wording. Relative dates
    /// ("last week") are kept as that, not as dates, so an answer doesn't go stale.
    @MainActor private static var understoodBefore: [String: Filter] = [:]

    /// Understands the request (Apple Intelligence when ready) and searches the library.
    @MainActor static func search(_ text: String) async -> (matches: [Match], filter: Filter) {
        var filter = Filter.words(of: text)
        #if !os(tvOS)
        // A word or two is a search, not a request: nothing for the model to understand, and no reason
        // to wait for it.
        if AppleIntelligence.isReady, isRequest(text) {
            // The same request asked again (back to a search, a filter changed): the model isn't.
            // (Per profile: what a request means leans on that profile's own channels.)
            let asked = "\(Profiles.currentId)|\(text)"
            if let known = understoodBefore[asked] {
                filter = known
            } else if let understood = await understand(text) {
                filter = understood
                if understoodBefore.count >= 24 { understoodBefore.removeAll() }
                understoodBefore[asked] = understood
            }
        }
        #endif
        let matches = await LibraryMaintenance.background().searchLibrary(filter, profile: Profiles.currentId)
        // Understood too narrowly (nothing found): fall back to the words themselves.
        if matches.isEmpty, filter.isWritten {
            let plain = Filter.words(of: text)
            return (await LibraryMaintenance.background().searchLibrary(plain, profile: Profiles.currentId), plain)
        }
        return (matches, filter)
    }

    #if !os(tvOS)
    @Generable
    enum GeneratedPlace {
        case anywhere, history, watchLater, liked, playlists
    }

    @Generable
    enum GeneratedWhen {
        case anytime, today, yesterday, thisWeek, thisMonth, thisYear, longAgo
    }

    @Generable
    enum GeneratedLength {
        case any, short, medium, long
    }

    @Generable
    struct Request {
        @Guide(description: "Lowercase words to look for in video titles: the topic or title words from the request. Leave out filler like video, that, watched.")
        var keywords: [String]
        @Guide(description: "A channel or creator named in the request, or an empty string")
        var channel: String
        @Guide(description: "Where to look: history (watched), watchLater (saved), liked, playlists, or anywhere")
        var place: GeneratedPlace
        @Guide(description: "When it was watched or saved")
        var when: GeneratedWhen
        @Guide(description: "True only if they mean something they started but didn't finish")
        var unfinished: Bool
        @Guide(description: "short is under 10 minutes, long is over 30 minutes")
        var length: GeneratedLength
    }

    private static func understand(_ text: String) async -> Filter? {
        await understand(text, knownChannels: await LibraryMaintenance.background().knownChannelNames(profile: Profiles.currentId))
    }

    #if DEBUG
    /// The search check's way in, with channel names given instead of read from the library.
    static func understandForCheck(_ text: String, knownChannels: [String]) async -> Filter? { await understand(text, knownChannels: knownChannels) }
    #endif

    private static func understand(_ text: String, knownChannels known: [String]) async -> Filter? {
        let session = LanguageModelSession(instructions: """
            You turn a person's request for a video in their own library into a search. Only use what \
            the request says; leave anything it doesn't mention at its default (anywhere, anytime, any \
            length, not unfinished, no channel). Keywords are words from the request itself: never add \
            a word, a synonym or a channel the request doesn't contain.
            """)
        do {
            let request = try await session.respond(to: text, generating: Request.self,
                                                    options: GenerationOptions(temperature: 0)).content
            return grounded(keywords: request.keywords, channel: request.channel, place: Place(request.place), when: When(request.when),
                            unfinished: request.unfinished, length: Length(request.length), request: text, knownChannels: known)
        } catch {
            Log.intelligence.error("library search: \(error.logged, privacy: .public)")
            return nil
        }
    }
    #endif

    /// More than a word or two, or asking for something by when, where or how long: worth understanding.
    nonisolated static func isRequest(_ text: String) -> Bool {
        let words = TitleWords.of(text)
        return words.count >= 3 || words.contains(where: Cues.all.contains)
    }

    /// What the model understood, held to the request: a filter stays only if the request has a word
    /// that could have meant it, keywords only if the request contains them, and a channel only if
    /// it's one in the library. The model picks among meanings; it can't add one.
    nonisolated static func grounded(keywords: [String], channel: String, place: Place, when: When, unfinished: Bool, length: Length,
                                     request: String, knownChannels: [String]) -> Filter {
        let said = TitleWords.of(request)
        let saidSet = Set(said)
        func mentions(_ words: Set<String>) -> Bool { !saidSet.isDisjoint(with: words) }

        var filter = Filter(isWritten: true)
        filter.place = mentions(Cues.place) ? place : .anywhere
        filter.when = mentions(Cues.when) ? when : .anytime
        filter.unfinished = unfinished && mentions(Cues.unfinished)
        filter.length = mentions(Cues.length) ? length : .any

        // A channel the request names and the library has: its full name as the library spells it.
        let asked = channel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let flat = request.lowercased()
        if !asked.isEmpty, flat.contains(asked) || asked.split(separator: " ").allSatisfy({ flat.contains($0) }) {
            filter.channel = knownChannels.first { $0.lowercased() == asked }
                ?? knownChannels.first { $0.lowercased().contains(asked) || asked.contains($0.lowercased()) }
        }
        let channelWords = Set(TitleWords.of(filter.channel ?? ""))
        // Topic words: the request's own, minus the ones that only said when, where or how long. A
        // channel the library doesn't have is still something they typed, so its words are looked for.
        let unknownChannel = filter.channel == nil ? TitleWords.of(asked) : []
        let topic = Set((keywords + unknownChannel).flatMap(TitleWords.of)).filter { word in
            word.count >= 2 && saidSet.contains(word) && !TitleWords.common.contains(word) && !Cues.all.contains(word) && !channelWords.contains(word)
        }
        filter.keywords = topic.sorted()
        return filter
    }

    /// The words in a request that can justify each kind of filter.
    enum Cues {
        static let place: Set<String> = ["history", "watched", "saw", "seen", "liked", "like", "saved", "save", "later", "playlist", "playlists", "queue"]
        static let when: Set<String> = ["today", "yesterday", "week", "weeks", "month", "months", "year", "years", "ago", "recently", "recent",
                                        "lately", "last", "earlier", "old", "older", "while", "tonight", "morning", "weekend"]
        static let unfinished: Set<String> = ["finish", "finished", "unfinished", "half", "halfway", "started", "start", "left", "stopped",
                                              "paused", "midway", "continue", "resume", "didn", "never", "didnt"]
        static let length: Set<String> = ["long", "short", "quick", "brief", "lengthy", "hour", "hours", "minute", "minutes", "min", "mins", "longer", "shorter"]
        static let all = place.union(when).union(unfinished).union(length)
    }
}

#if !os(tvOS)
private extension LibrarySearch.Place {
    init(_ generated: LibrarySearch.GeneratedPlace) {
        switch generated {
        case .anywhere: self = .anywhere
        case .history: self = .history
        case .watchLater: self = .watchLater
        case .liked: self = .liked
        case .playlists: self = .playlists
        }
    }
}

private extension LibrarySearch.When {
    init(_ generated: LibrarySearch.GeneratedWhen) {
        switch generated {
        case .anytime: self = .anytime
        case .today: self = .today
        case .yesterday: self = .yesterday
        case .thisWeek: self = .thisWeek
        case .thisMonth: self = .thisMonth
        case .thisYear: self = .thisYear
        case .longAgo: self = .longAgo
        }
    }
}

private extension LibrarySearch.Length {
    init(_ generated: LibrarySearch.GeneratedLength) {
        switch generated {
        case .any: self = .any
        case .short: self = .short
        case .medium: self = .medium
        case .long: self = .long
        }
    }
}
#endif

extension LibraryMaintenance {
    /// Every channel the library knows by name: the ones followed, and the ones watched.
    func knownChannelNames(profile: String) -> [String] {
        let followed = ((try? modelContext.fetch(FetchDescriptor<Subscription>(predicate: #Predicate { $0.profileId == profile }))) ?? []).map(\.name)
        var history = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile })
        history.propertiesToFetch = [\.author]
        let watched = ((try? modelContext.fetch(history)) ?? []).compactMap(\.author)
        var seen = Set<String>()
        return (followed + watched).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// Runs a library search: every place the filter allows, best matches first, one entry per video.
    func searchLibrary(_ filter: LibrarySearch.Filter, profile: String, now: Date = .now, limit: Int = 40) -> [LibrarySearch.Match] {
        guard !filter.keywords.isEmpty || filter.channel != nil || filter.place != .anywhere
                || filter.when != .anytime || filter.unfinished || filter.length != .any else { return [] }
        struct Candidate {
            let summary: VideoSummary
            let place: String
            let date: Date
            let length: Int?
            let progress: Double?
        }
        var candidates: [Candidate] = []
        let place = filter.place
        let history = (try? modelContext.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile }))) ?? []
        let progress = Dictionary(history.compactMap { record in record.progress.map { (record.videoId, $0) } }, uniquingKeysWith: max)
        if place == .anywhere || place == .history {
            candidates += history.map { Candidate(summary: $0.summary, place: "History", date: $0.lastWatched, length: $0.lengthSeconds, progress: $0.progress) }
        }
        if place != .history {
            let lists = (try? modelContext.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.profileId == profile }))) ?? []
            let names = Dictionary(lists.map { ($0.playlistId, $0.name) }, uniquingKeysWith: { first, _ in first })
            let items = (try? modelContext.fetch(FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.profileId == profile }))) ?? []
            for item in items {
                let isWatchLater = item.playlistId == Playlist.watchLaterId, isLiked = item.playlistId == Playlist.likedId
                switch place {
                case .watchLater where !isWatchLater, .liked where !isLiked, .playlists where isWatchLater || isLiked: continue
                default: break
                }
                let label = isWatchLater ? "Watch Later" : isLiked ? "Liked" : (names[item.playlistId] ?? "Playlist")
                candidates.append(Candidate(summary: item.summary, place: label, date: item.addedAt, length: item.lengthSeconds,
                                            progress: progress[item.videoId]))
            }
        }

        let calendar = Calendar.current
        let channel = filter.channel?.lowercased()
        var best: [String: (match: LibrarySearch.Match, score: Int)] = [:]
        for candidate in candidates {
            switch filter.when {
            case .anytime: break
            case .today: guard calendar.isDateInToday(candidate.date) else { continue }
            case .yesterday: guard calendar.isDateInYesterday(candidate.date) else { continue }
            case .thisWeek: guard now.timeIntervalSince(candidate.date) <= 7 * 86_400 else { continue }
            case .thisMonth: guard now.timeIntervalSince(candidate.date) <= 31 * 86_400 else { continue }
            case .thisYear: guard calendar.isDate(candidate.date, equalTo: now, toGranularity: .year) else { continue }
            case .longAgo: guard now.timeIntervalSince(candidate.date) > 180 * 86_400 else { continue }
            }
            if filter.unfinished {
                guard Watched.isInProgress(progress: candidate.progress, length: candidate.length), !ShortVideos.contains(candidate.summary.id) else { continue }
            }
            if filter.length != .any {
                guard let length = candidate.length else { continue }
                switch filter.length {
                case .short: guard length < 600 else { continue }
                case .medium: guard (600...1800).contains(length) else { continue }
                case .long: guard length > 1800 else { continue }
                case .any: break
                }
            }
            let author = (candidate.summary.author ?? "").lowercased()
            if let channel {
                let sameChannel = author.contains(channel) || (!author.isEmpty && channel.contains(author))
                guard sameChannel else { continue }
            }
            // Its title and channel, and what it's about (a video about whales called "NO WAY").
            let words = Set(TitleWords.of(candidate.summary.title + " " + author)).union(VideoNotes.of(candidate.summary.id).map { $0.topics.flatMap(Topic.words) + ($0.outline ?? []).joined().flatMap(Topic.words) } ?? [])
            let hits = filter.keywords.filter { keyword in words.contains(keyword) || words.contains { $0.hasPrefix(keyword) } }.count
            // Typed words must all be there, as in any search. Words Apple Intelligence picked out of a
            // request are looser guesses (synonyms, extra topic words), so most of them is enough.
            if !filter.keywords.isEmpty {
                let needed = filter.isWritten ? (filter.keywords.count + 1) / 2 : filter.keywords.count
                guard hits >= max(1, needed) else { continue }
            }
            let match = LibrarySearch.Match(video: candidate.summary, place: candidate.place, date: candidate.date)
            if let existing = best[candidate.summary.id], (existing.score, existing.match.date) >= (hits, candidate.date) { continue }
            best[candidate.summary.id] = (match, hits)
        }
        return best.values.sorted { ($0.score, $0.match.date) > ($1.score, $1.match.date) }.prefix(limit).map(\.match)
    }
}

/// The search page's "In Your Library" section: what you already have that fits the search.
struct LibraryMatchesSection: View {
    let query: String
    @State private var matches: [LibrarySearch.Match] = []
    @State private var understood = false
    @State private var showsAll = false
    @State private var searched: String?

    var body: some View {
        // Always present (even empty), so the search runs.
        VStack(alignment: .leading, spacing: 0) {
            if !matches.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text("In Your Library").subsectionTitle()
                        if understood {
                            Image(systemName: "apple.intelligence").foregroundStyle(.muted)
                                .accessibilityLabel("Understood with Apple Intelligence")
                        }
                        Spacer()
                        if matches.count > Self.preview {
                            Button(showsAll ? "Show Less" : "Show All \(matches.count)") {
                                withAnimation(.soft) { showsAll.toggle() }
                            }
                            .font(.subheadline.weight(.semibold))
                            #if !os(tvOS)
                            .buttonStyle(.borderless)
                            #endif
                        }
                    }
                    ForEach(showsAll ? matches : Array(matches.prefix(Self.preview))) { match in
                        LibraryMatchRow(match: match)
                    }
                }
                .padding(.bottom, 8)
                .transition(.opacity)
            }
        }
        .animation(.soft, value: matches)
        .onChange(of: query) { showsAll = false }
        .task(id: query) {
            // (Come back to from a video, the page is as it was left.)
            guard searched != query else { return }
            let result = await LibrarySearch.search(query)
            guard !Task.isCancelled else { return }
            searched = query
            matches = result.matches
            understood = result.filter.isWritten
        }
    }

    private static let preview = 3
}

private struct LibraryMatchRow: View {
    let match: LibrarySearch.Match
    @Environment(\.watchProgress) private var progress

    var body: some View {
        NavigationLink(value: Route.video(match.video)) {
            HStack(spacing: 12) {
                VideoThumbnail(video: match.video, progress: progress[match.video.id], cornerRadius: Corner.picture, showsDuration: false, maxPixels: Self.thumbPixels)
                    .frame(width: Self.thumbWidth)
                VStack(alignment: .leading, spacing: 3) {
                    Text(match.video.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text([match.video.author, "\(match.place) · \(relativeDate(match.date))"].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        #if os(tvOS)
        .buttonStyle(.borderless)
        #else
        .buttonStyle(.plain)
        .videoMenu(match.video)
        #endif
    }

    #if os(tvOS)
    private static let thumbWidth: CGFloat = 220
    private static let thumbPixels = 480
    #else
    private static let thumbWidth: CGFloat = 120
    private static let thumbPixels = 400
    #endif
}
