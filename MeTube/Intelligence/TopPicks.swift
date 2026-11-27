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
        for video in feed where video.isShort != true && !taste.watched.contains(video.id) {
            let affinity = taste.affinity(video.channelId)
            let topic = interests.first { $0.fits(video) }
            let age = video.publishedDate.map { max(0, now.timeIntervalSince($0)) / 86_400 } ?? 30
            let score = affinity * 0.55 + (topic != nil ? 0.3 : 0) + max(0, 1 - age / 60) * 0.15
            guard score >= 0.25 else { continue }
            let isOlder = age > 14
            let reason: String
            if isOlder, let author = video.author {
                reason = "You missed this from \(author)"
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

    /// From outside your subscriptions: what YouTube returns for your top topics, and what it relates
    /// to the last thing you watched, less anything you follow already, have seen, or that's a Short.
    @MainActor
    static func outside(interests: [Interest], taste: Taste, subscribed: Set<String>, limit: Int = 4) async -> [TopPick] {
        func isNew(_ video: VideoSummary) -> Bool {
            video.isShort != true && !taste.watched.contains(video.id) && !(video.channelId.map(subscribed.contains) ?? false)
        }
        var picks: [TopPick] = []
        var seen = Set<String>(), channels = Set<String>()
        func take(_ videos: [VideoSummary], reason: String, upTo count: Int) {
            var taken = 0
            for video in videos where taken < count && isNew(video) && seen.insert(video.id).inserted {
                // One a channel: these are for variety.
                guard channels.insert(video.channelId ?? video.author ?? video.id).inserted else { continue }
                picks.append(TopPick(video: video, reason: reason))
                taken += 1
            }
        }
        for interest in interests.prefix(2) {
            guard let results = try? await YouTubeEngine.shared.search(interest.searchQuery).videos else { continue }
            take(results, reason: "More \(interest.name), beyond your channels", upTo: 2)
        }
        if picks.count < limit, let last = taste.recentVideos.first,
           let related = try? await YouTubeEngine.shared.watchExtras(last.id).related {
            take(related, reason: "Because you watched \(last.title)", upTo: limit - picks.count)
        }
        return Array(picks.prefix(limit))
    }

    /// The row: mostly yours, with one from outside after every two, and the Watch Later reminder third.
    static func mix(inside: [TopPick], saved: TopPick?, outside: [TopPick], limit: Int = TopPicks.limit) -> [TopPick] {
        var inside = inside, outside = outside
        var picks: [TopPick] = []
        var seen = Set<String>()
        func add(_ pick: TopPick) { if seen.insert(pick.id).inserted { picks.append(pick) } }
        var slot = 0
        while picks.count < limit, !(inside.isEmpty && outside.isEmpty) {
            if slot == 2, let saved { add(saved) }
            if slot % 3 == 2, !outside.isEmpty { add(outside.removeFirst()) } else if !inside.isEmpty { add(inside.removeFirst()) } else { add(outside.removeFirst()) }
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
    private var builtFor: (profile: String, feed: Int)?
    private var builtAt = Date.distantPast
    private var generation = 0
    private static let maxAge: TimeInterval = 3 * 3600
    private static let outsideMaxAge: TimeInterval = 8 * 3600

    private struct SavedOutside: Codable {
        let picks: [TopPick]
        let foundAt: Date
    }

    private static func outsideFile(_ profile: String) -> URL {
        URL.cachesDirectory.appending(path: profile.isEmpty ? "MeTube/top-picks.json" : "MeTube/top-picks-\(profile).json")
    }

    /// Rebuilds when the profile or the feed has changed since the last time, or it has been a while.
    func refresh(feed: [VideoSummary], subscribed: Set<String>) async {
        let profile = Profiles.currentId
        let key = (profile, feed.count)
        if let builtFor, builtFor == key, Date.now.timeIntervalSince(builtAt) < Self.maxAge { return }
        if builtFor?.profile != profile, !picks.isEmpty { picks = [] }
        generation += 1
        let mine = generation
        let maintenance = await LibraryMaintenance.background()
        let taste = await maintenance.taste(profile: profile)
        let saved = await maintenance.unwatchedSaved(profile: profile).map { TopPick(video: $0, reason: "Saved in Watch Later") }
        guard mine == generation, profile == Profiles.currentId else { return }
        // Shown at once with the topics already known. Finding them afresh (every few days, and on a
        // first launch) can take Apple Intelligence many seconds: the row used to stay empty for all of it.
        let known = Interests.quick(for: taste, profile: profile)
        var inside = TopPicks.inside(feed, taste: taste, interests: known)

        // What was found outside last time shows at once; a new search follows only when it's stale.
        let file = Self.outsideFile(profile)
        let cached = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SavedOutside.self, from: $0) }
        let usable = (cached?.picks ?? []).filter { !taste.watched.contains($0.id) && !($0.video.channelId.map(subscribed.contains) ?? false) }
        publish(TopPicks.mix(inside: inside, saved: saved, outside: usable))
        builtFor = key
        builtAt = .now

        let interests = await Interests.current(for: taste, profile: profile)
        guard mine == generation, profile == Profiles.currentId else { return }
        if interests != known {
            inside = TopPicks.inside(feed, taste: taste, interests: interests)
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
        guard new != picks else { return }
        withAnimation(.smooth(duration: 0.35)) { picks = new }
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
            Text("Top Picks for You").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(picks) { pick in
                        TopPickCard(pick: pick, progress: progress[pick.id])
                            .frame(width: Self.cardWidth)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }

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
                .contextMenu { VideoContextMenu(video: pick.video) }
            captions
            #else
            NavigationLink(value: Route.video(pick.video)) {
                VStack(alignment: .leading, spacing: 10) {
                    // Sized outright, so every card's picture is the same whatever its image or title.
                    VideoThumbnail(video: pick.video, progress: progress, cornerRadius: 16, maxPixels: 800)
                        .frame(width: TopPicksRow.cardWidth, height: TopPicksRow.cardWidth * 9 / 16)
                        .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
                    captions
                        .frame(height: TopPicksRow.captionHeight, alignment: .top)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { VideoContextMenu(video: pick.video) }
            #endif
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(pick.reason)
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
