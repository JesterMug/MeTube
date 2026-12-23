import Foundation
import Observation
import os
import SwiftData
import SwiftUI

/// One of Home's Top Picks: a video, and in a few words why it's there.
struct TopPick: Identifiable, Hashable, Sendable, Codable {
    let video: VideoSummary
    let reason: String
    var id: String { video.id }
}

/// How much a title is bait rather than a description of its video, 0...1, from the title alone:
/// shouting, piled-up punctuation and emoji, and the stock phrases. Rules, not a model: it runs over
/// every candidate, and a title either shouts or it doesn't.
enum Clickbait {
    static func score(_ title: String) -> Double {
        // Words in a script that has capitals at all (Japanese, Chinese and Korean have none, and
        // can't shout this way).
        let words = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }).map(String.init)
        let cased = words.filter { $0.lowercased() != $0.uppercased() }
        guard title.filter(\.isLetter).count >= 8 else { return 0 }
        var score = 0.0
        // Shouting: whole words in capitals. Judged only in a title long enough to tell, and an
        // acronym or two ("LEGO", "WWDC") is not shouting.
        let shouted = cased.filter { $0.count >= 4 && $0 == $0.uppercased() }
        if cased.count >= 5 {
            let share = Double(shouted.count) / Double(cased.count)
            score += share >= 0.6 ? 0.5 : share >= 0.35 && shouted.count >= 3 ? 0.3 : shouted.count >= 3 ? 0.15 : 0
        }
        // "!!!", "?!", "???"
        if title.contains("!!") || title.contains("?!") || title.contains("!?") || title.contains("??") { score += 0.25 }
        else if title.filter({ $0 == "!" }).count >= 2 { score += 0.15 }
        let emoji = title.unicodeScalars.filter { $0.properties.isEmojiPresentation }.count
        score += emoji >= 3 ? 0.3 : emoji >= 1 ? 0.1 : 0
        // Stock phrases, matched as whole words ("insane", never "insanely"; "prank", never "prankster").
        let spoken = " " + words.map { $0.lowercased().replacingOccurrences(of: "’", with: "'") }.joined(separator: " ") + " "
        let hits = phrases.filter { spoken.contains(" \($0) ") }.count
        score += hits >= 2 ? 0.5 : hits == 1 ? 0.3 : 0
        return min(1, score)
    }

    /// At or above this, a video from outside your subscriptions isn't suggested.
    static let limit = 0.45

    /// Phrases that sell rather than describe. Kept to ones an honest title seldom needs: "reaction",
    /// "challenge", "here's why" and the like are everyday words in chess, science and tech titles.
    private static let phrases = [
        "you won't believe", "you wont believe", "gone wrong", "goes wrong", "gone sexual", "not clickbait", "shocking",
        "i can't believe", "what happens next", "will blow your mind", "mind blowing", "must see", "must watch",
        "nobody is talking about", "no one is talking about", "it's over", "at 3am", "at 3 am", "prank", "pranked",
        "giveaway", "free robux", "free v bucks", "secret trick", "one weird trick", "doctors hate", "watch before",
        "deleted soon", "gets heated", "meltdown", "rage quit", "storytime", "caught on camera", "insane", "exposed",
    ]
}

/// Top Picks for You (the first row on Home): a handful of things worth watching next. Mostly from the
/// channels you follow, and not only their newest uploads; one you saved for later; and, for variety,
/// a few from outside your subscriptions, found by searching for what you watch. Worked out on the
/// device; the only things that leave it are those searches, the same as typing them yourself.
enum TopPicks {
    static let limit = 10

    /// From what you follow. Every unwatched upload in the feed is scored by how much you watch its
    /// channel and whether it fits one of your topics, with a little for being recent; then every
    /// third place goes to something older than two weeks, so the row isn't the top of the feed again.
    static func inside(_ feed: [VideoSummary], taste: Taste, interests: [Interest], now: Date = .now, limit: Int = 7) -> [TopPick] {
        struct Scored { let video: VideoSummary; let score: Double; let reason: String; let isOlder: Bool }
        var scored: [Scored] = []
        let mine = TasteProfile.current().matcher(now: now)
        for video in feed where video.isShort != true && !taste.watched.contains(video.id) {
            let affinity = taste.affinity(video.channelId)
            let topic = interests.first { $0.fits(video) }
            let age = video.publishedDate.map { max(0, now.timeIntervalSince($0)) / 86_400 } ?? 30
            // Your channels' own videos are yours to judge, so bait only nudges them down the row.
            let score = affinity * 0.55 + (topic != nil ? 0.3 : 0) + max(0, 1 - age / 60) * 0.15 - Clickbait.score(video.title) * 0.15 + mine.fit(video) * 0.3 - TastePassedOver.weariness(video.id)
            guard score >= 0.25 else { continue }
            let isOlder = age > 14
            let reason: String
            if isOlder, let author = video.author {
                reason = "You missed this from \(author)"
            } else if taste.liked[video.channelId ?? ""] ?? 0 >= 0.5, let author = video.author {
                reason = "Because you like \(author)"
            } else if affinity >= 0.5, let author = video.author {
                reason = "Because you watch \(author)"
            } else if let topic {
                reason = "More \(topic.name)"
            } else {
                reason = video.author.map { "New from \($0)" } ?? "From your channels"
            }
            scored.append(Scored(video: video, score: score, reason: reason, isOlder: isOlder))
        }
        // Two a channel at most, so one favourite can't take the row.
        var perChannel: [String: Int] = [:]
        var fresh: [Scored] = [], older: [Scored] = []
        for entry in scored.sorted(by: { ($0.score, $1.video.id) > ($1.score, $0.video.id) }) {
            let channel = entry.video.channelId ?? entry.video.author ?? entry.video.id
            perChannel[channel, default: 0] += 1
            guard perChannel[channel, default: 0] <= 2 else { continue }
            if entry.isOlder { older.append(entry) } else { fresh.append(entry) }
        }
        var picks: [TopPick] = []
        while picks.count < limit, !(fresh.isEmpty && older.isEmpty) {
            let wantsOlder = picks.count % 3 == 2
            let next = wantsOlder ? (older.isEmpty ? fresh.removeFirst() : older.removeFirst())
                                  : (fresh.isEmpty ? older.removeFirst() : fresh.removeFirst())
            picks.append(TopPick(video: next.video, reason: next.reason))
        }
        return picks
    }

    /// From outside your subscriptions, and held to a higher bar than what you follow: a video is
    /// offered only if its title is plainly about one of your topics (or it's from a channel you
    /// already watch without following), it isn't bait, and it isn't a clip. What YouTube returns for
    /// a search is only where the candidates come from; which ones are shown is decided here, by
    /// what you watch and like.
    @MainActor
    static func outside(interests: [Interest], taste: Taste, subscribed: Set<String>, limit: Int = 3) async -> [TopPick] {
        var candidates: [(video: VideoSummary, interest: Interest?, source: String?)] = []
        for interest in interests.prefix(3) {
            guard let results = try? await YouTubeEngine.shared.quietly({ try await $0.search(interest.searchQuery) }).videos else { continue }
            candidates += results.map { ($0, interest, nil) }
        }
        if let last = taste.recentVideos.first, let related = try? await YouTubeEngine.shared.quietly({ try await $0.watchExtras(last.id) }).related {
            candidates += related.map { ($0, nil, last.title) }
        }
        // And one from next to what's watched: a subject near a favourite, not yet in the record.
        var nearby: [(video: VideoSummary, subject: TasteNearby.Subject)] = []
        #if !os(tvOS)
        // (Named ahead of time, with the day's record: nothing here waits for the model.)
        for subject in (TasteNearby.known(Profiles.currentId) ?? []).prefix(2) {
            guard let results = try? await YouTubeEngine.shared.quietly({ try await $0.search(subject.name) }).videos else { continue }
            nearby += results.prefix(12).map { ($0, subject) }
        }
        #endif
        return chosen(from: candidates, interests: interests, taste: taste, subscribed: subscribed, limit: limit, nearby: nearby)
    }

    /// The choosing, apart from the fetching (so it can be checked): the best few, one a channel.
    static func chosen(from candidates: [(video: VideoSummary, interest: Interest?, source: String?)], interests: [Interest],
                       taste: Taste, subscribed: Set<String>, limit: Int, nearby: [(video: VideoSummary, subject: TasteNearby.Subject)] = []) -> [TopPick] {
        struct Scored { let pick: TopPick; let score: Double; let channel: String }
        var scored: [Scored] = []
        var seen = Set<String>()
        let mine = TasteProfile.current().matcher()
        for candidate in candidates {
            let video = candidate.video
            guard video.isShort != true, !taste.watched.contains(video.id), !(video.channelId.map(subscribed.contains) ?? false),
                  seen.insert(video.id).inserted else { continue }
            // A clip under two minutes is rarely what a topic search was for.
            if let length = video.duration.flatMap(parseDuration), length < 120 { continue }
            let bait = Clickbait.score(video.title)
            guard bait < Clickbait.limit else { continue }
            let affinity = taste.affinity(video.channelId)
            // About one of your topics by its own title or channel, not merely returned for the search.
            let topic = candidate.interest.flatMap { $0.fits(video) ? $0 : nil } ?? interests.first { $0.fits(video) }
            guard topic != nil || affinity >= 0.2 else { continue }
            let score = (topic != nil ? 0.5 : 0) + affinity * 0.5 - bait * 0.4 + mine.fit(video) * 0.3 - TastePassedOver.weariness(video.id)
            let reason: String
            if affinity >= 0.2, let author = video.author {
                reason = "You watch \(author), but don't follow"
            } else if let topic {
                reason = "More \(topic.name), beyond your channels"
            } else {
                reason = candidate.source.map { "Because you watched \($0)" } ?? "Beyond your channels"
            }
            scored.append(Scored(pick: TopPick(video: video, reason: reason), score: score, channel: video.channelId ?? video.author ?? video.id))
        }
        var channels = Set<String>()
        var picks: [TopPick] = []
        for entry in scored.sorted(by: { ($0.score, $1.pick.id) > ($1.score, $0.pick.id) }) where picks.count < limit {
            // One a channel: these are for variety.
            if channels.insert(entry.channel).inserted { picks.append(entry.pick) }
        }
        // The one from nearby: plainly about that subject by its own title, held to the same bar, and the
        // likeliest of those to suit. It takes the last place, so there's always room for it.
        let near = nearby.compactMap { candidate -> (pick: TopPick, score: Double)? in
            let video = candidate.video
            guard video.isShort != true, !taste.watched.contains(video.id), !(video.channelId.map(subscribed.contains) ?? false), !seen.contains(video.id),
                  !channels.contains(video.channelId ?? video.author ?? video.id), video.duration.flatMap(parseDuration).map({ $0 >= 120 }) ?? true,
                  Topic.fits(candidate.subject.name, title: Set(TitleWords.of(video.title)), subjects: []) else { return nil }
            let bait = Clickbait.score(video.title)
            guard bait < Clickbait.limit else { return nil }
            return (TopPick(video: video, reason: "Close to \(Topic.display(candidate.subject.from))"), mine.fit(video) * 0.5 - bait * 0.4 - TastePassedOver.weariness(video.id))
        }.max { ($0.score, $1.pick.id) < ($1.score, $0.pick.id) }
        if let near {
            if picks.count >= limit, !picks.isEmpty { picks.removeLast() }
            picks.append(near.pick)
        }
        return picks
    }

    /// The row: mostly yours, with one from outside after every three, and the Watch Later reminder third.
    static func mix(inside: [TopPick], saved: TopPick?, outside: [TopPick], limit: Int = TopPicks.limit) -> [TopPick] {
        var inside = inside, outside = outside
        var picks: [TopPick] = []
        var seen = Set<String>()
        func add(_ pick: TopPick) { if seen.insert(pick.id).inserted { picks.append(pick) } }
        var slot = 0
        while picks.count < limit, !(inside.isEmpty && outside.isEmpty) {
            if slot == 2, let saved { add(saved) }
            if slot % 4 == 3, !outside.isEmpty { add(outside.removeFirst()) } else if !inside.isEmpty { add(inside.removeFirst()) } else { add(outside.removeFirst()) }
            slot += 1
        }
        if picks.count < 3, let saved { add(saved) }
        return Array(picks.prefix(limit))
    }
}

/// Builds Top Picks for the profile showing and keeps them while Home is used. What's found outside
/// your subscriptions is kept for some hours (and across launches), so Home doesn't search YouTube
/// every time it appears.
@MainActor @Observable
final class TopPicksModel {
    static let shared = TopPicksModel()

    private(set) var picks: [TopPick] = []
    /// Whose picks are showing.
    private var picksProfile: String?
    private var builtFor: (profile: String, feed: Int)?
    private var builtAt = Date.distantPast
    private var generation = 0
    private static let maxAge: TimeInterval = 3 * 3600
    private static let outsideMaxAge: TimeInterval = 8 * 3600

    private struct SavedOutside: Codable {
        let picks: [TopPick]
        let foundAt: Date
    }

    /// The row as last shown, so the next launch draws it in the first frame instead of it arriving a
    /// moment later and pushing Home down.
    private static func shownFile(_ profile: String) -> URL {
        URL.cachesDirectory.appending(path: profile.isEmpty ? "MeTube/top-picks-shown-v2.json" : "MeTube/top-picks-shown-v2-\(profile).json")
    }

    init() {
        let profile = Profiles.currentId
        if let data = try? Data(contentsOf: Self.shownFile(profile)), let saved = try? JSONDecoder().decode([TopPick].self, from: data) {
            picks = saved
            picksProfile = profile
        }
    }

    private static func outsideFile(_ profile: String) -> URL {
        URL.cachesDirectory.appending(path: // (v2: chosen by topic and likes, bait left out; what the first way found isn't shown again.)
        profile.isEmpty ? "MeTube/top-picks-v3.json" : "MeTube/top-picks-v3-\(profile).json")
    }

    /// The profile showing was emptied: its picks go, here and in the widget.
    func forget() {
        generation += 1
        builtFor = nil
        builtAt = .distantPast
        // (What was found beyond the feed too: it was chosen by what's now forgotten.)
        try? FileManager.default.removeItem(at: Self.outsideFile(Profiles.currentId))
        publish([])
    }

    /// Rebuilds when the profile or the feed has changed since the last time, or it has been a while.
    /// `anew`: even if it was built for this feed a moment ago (something in it has been watched since).
    func refresh(feed: [VideoSummary], subscribed: Set<String>, anew: Bool = false) async {
        #if DEBUG
        // `--demo-picks`: what's kept stays as it is, to look at.
        if CommandLine.arguments.contains("--demo-picks") { return }
        #endif
        let profile = Profiles.currentId
        // (Which videos, not how many: a full feed has as many after a refresh as before it.)
        let key = (profile, feed.map(\.id).hashValue)
        if !anew, let builtFor, builtFor == key, Date.now.timeIntervalSince(builtAt) < Self.maxAge { return }
        if picksProfile != profile, !picks.isEmpty { picks = [] }
        generation += 1
        let mine = generation
        let maintenance = await LibraryMaintenance.background()
        let taste = await maintenance.taste(profile: profile)
        let saved = await maintenance.unwatchedSaved(profile: profile).map { TopPick(video: $0, reason: "Saved in Watch Later") }
        guard mine == generation, profile == Profiles.currentId else { return }
        // Shown at once with the topics already known. Finding them afresh (every few days, and on a
        // first launch) can take Apple Intelligence many seconds: the row used to stay empty for all of it.
        let known = Interests.quick(for: taste, profile: profile)
        // (A thousand uploads to judge: not on the main thread.)
        var inside = await Task.detached(priority: .userInitiated) { TopPicks.inside(feed, taste: taste, interests: known) }.value
        guard mine == generation, profile == Profiles.currentId else { return }

        // What was found outside last time shows at once; a new search follows only when it's stale.
        let file = Self.outsideFile(profile)
        let cached = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SavedOutside.self, from: $0) }
        let usable = (cached?.picks ?? []).filter { !taste.watched.contains($0.id) && !($0.video.channelId.map(subscribed.contains) ?? false) }
        publish(TopPicks.mix(inside: inside, saved: saved, outside: usable))
        builtFor = key
        builtAt = .now
        #if !os(tvOS)
        // The newest unwatched uploads are read, so topics match them by what they're about too.
        ThumbnailWords.want(Array(feed.lazy.filter { !taste.watched.contains($0.id) && $0.isShort != true }.prefix(30)))
        #endif

        let interests = await Interests.current(for: taste, profile: profile)
        guard mine == generation, profile == Profiles.currentId else { return }
        if interests != known {
            inside = await Task.detached(priority: .utility) { TopPicks.inside(feed, taste: taste, interests: interests) }.value
            guard mine == generation, profile == Profiles.currentId else { return }
            publish(TopPicks.mix(inside: inside, saved: saved, outside: usable))
        }

        guard cached.map({ Date.now.timeIntervalSince($0.foundAt) > Self.outsideMaxAge }) ?? true, !interests.isEmpty || !taste.recentVideos.isEmpty else { return }
        let outside = await TopPicks.outside(interests: interests, taste: taste, subscribed: subscribed)
        guard mine == generation, profile == Profiles.currentId else { return }
        // Nothing found (offline, say): keep what there was, and look again next time.
        guard !outside.isEmpty else { return }
        if let data = try? JSONEncoder().encode(SavedOutside(picks: outside, foundAt: .now)) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        publish(TopPicks.mix(inside: inside, saved: saved, outside: outside))
    }

    private func publish(_ new: [TopPick]) {
        let profile = Profiles.currentId
        guard new != picks || picksProfile != profile else { return }
        withAnimation(.smooth(duration: 0.35)) { picks = new }
        picksProfile = profile
        let file = Self.shownFile(profile)
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(new) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        #if !os(tvOS)
        WidgetShelfWriter.setTopPicks(new)
        #endif
    }
}

extension LibraryMaintenance {
    /// The most recently saved Watch Later video that hasn't been started.
    func unwatchedSaved(profile: String) -> VideoSummary? {
        let later = Playlist.watchLaterId
        var items = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.profileId == profile && $0.playlistId == later },
                                                  sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        items.fetchLimit = 20
        for item in (try? modelContext.fetch(items)) ?? [] {
            let id = item.videoId
            var record = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile && $0.videoId == id })
            record.fetchLimit = 1
            if ((try? modelContext.fetchCount(record)) ?? 0) == 0 { return item.summary }
        }
        return nil
    }
}

/// Home's first row: big cards to swipe through, each saying why it's there.
struct TopPicksRow: View {
    let picks: [TopPick]
    @Environment(\.watchProgress) private var progress

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Top Picks for You").sectionTitle()
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(picks) { pick in
                        TopPickCard(pick: pick, progress: progress[pick.id])
                            .task(id: pick.id) {
                                try? await Task.sleep(for: .seconds(2))
                                if !Task.isCancelled { TastePassedOver.showed(pick.id) }
                            }
                            .modifier(TopPickWidth())
                        // Second: music.
                        // (Apple TV, which has no Continue Listening: the mixes here. Elsewhere they lead Continue Listening.)
                        if TopPicksRow.showsMixes, pick.id == picks.first?.id, let mix = MusicMixModel.shared.mix {
                            MusicMixCard(mix: mix).modifier(TopPickWidth(isMix: true))
                            // And another beside it, where there's a different one to offer.
                            if let other = MusicMixModel.shared.other {
                                MusicMixCard(mix: other).modifier(TopPickWidth(isMix: true))
                            }
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }

    /// The mix's front cover beside a picture's height (the rest is the covers rising behind it), and
    /// its card, as wide as that cover, beside another card.
    static let mixFront: CGFloat = 0.84
    #if os(tvOS)
    static let showsMixes = true
    #else
    static let showsMixes = false
    #endif
    static let mixWidth = mixFront * 9 / 16

    #if os(tvOS)
    static let cardWidth: CGFloat = 560
    static let spacing: CGFloat = 48
    static let captionHeight: CGFloat = 130
    #elseif os(iOS)
    /// Two and a bit to a screen on iPhone: a row to glance along, not the page's main event.
    static let cardWidth: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 260 : 220
    static let spacing: CGFloat = 14
    /// Room for two lines of title and the channel, so the row keeps one height as cards scroll in.
    static let captionHeight: CGFloat = 70
    #else
    static let cardWidth: CGFloat = 240
    static let spacing: CGFloat = 18
    static let captionHeight: CGFloat = 62
    #endif
}

private struct TopPickWidth: ViewModifier {
    var isMix = false

    func body(content: Content) -> some View {
        #if os(macOS)
        // Four exactly across the page (the rest a scroll away), in any window width; the mix, square, is narrower.
        let mixes: CGFloat = !TopPicksRow.showsMixes || MusicMixModel.shared.mix == nil ? 0 : MusicMixModel.shared.other == nil ? 1 : 2
        content.containerRelativeFrame(.horizontal) { length, _ in
            // (Each mix, narrower, in a card's place; with two, five across.)
            let cards = mixes == 2 ? 3 : 4 - mixes
            let card = (length - (cards + mixes - 1) * TopPicksRow.spacing) / (cards + mixes * TopPicksRow.mixWidth)
            return isMix ? card * TopPicksRow.mixWidth : card
        }
        #else
        content.frame(width: isMix ? TopPicksRow.cardWidth * TopPicksRow.mixWidth : TopPicksRow.cardWidth)
        #endif
    }
}

private struct TopPickCard: View {
    let pick: TopPick
    let progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(pick.reason)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.muted)
                .lineLimit(1)
            #if os(tvOS)
            NavigationLink(value: Route.video(pick.video)) { VideoThumbnail(video: pick.video, progress: progress) }
                .buttonStyle(.card)
                .accessibilityLabel(pick.video.spokenName)
                .speaksMarks(of: pick.video)
                .accessibilityHint(pick.reason)
                .videoMenu(pick.video, note: pick.reason)
            captions
            #else
            NavigationLink(value: Route.video(pick.video)) {
                VStack(alignment: .leading, spacing: 10) {
                    // Sized outright, so every card's picture is the same whatever its image or title.
                    VideoThumbnail(video: pick.video, progress: progress, cornerRadius: 16, maxPixels: 800)
                        #if os(macOS)
                        .frame(maxWidth: .infinity)  // as wide as the card (a quarter of the page)
                        #else
                        .frame(width: TopPicksRow.cardWidth, height: TopPicksRow.cardWidth * 9 / 16)
                        #endif
                        .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
                        .hoverLift()  // as the feed's cards do
                    captions
                        .frame(height: TopPicksRow.captionHeight, alignment: .top)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .videoMenu(pick.video, note: pick.reason)
            #endif
        }
        #if !os(tvOS)
        .accessibilityElement(children: .combine)
        .accessibilityHint(pick.reason)
        #endif
    }

    private var captions: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(pick.video.displayTitle).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
            if let author = pick.video.author {
                Text(author).font(.subheadline).foregroundStyle(.muted).lineLimit(1)
            }
        }
    }
}
