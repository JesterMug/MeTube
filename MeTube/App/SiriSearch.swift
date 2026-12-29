import Foundation
import os
import SwiftData

/// Finding what Siri was asked for. One place for the video domain, the audio domain and the custom
/// actions, so the same words find the same things whichever of them is asked.
///
/// The order is always the same: your library, then the newest uploads from the channels you follow
/// (as Home last saved them), and YouTube only when those come up short. Nothing is made up: what
/// isn't found is not returned.
enum SiriSearch {
    /// What a request is asking for, read from its words alone.
    enum Request: Equatable {
        /// Nothing in particular ("play something"): what you were watching.
        case continuing
        /// A channel you follow was named: its uploads, newest first.
        case channel(id: String, name: String)
        /// Words to look for in titles and channel names.
        case words(String)
    }

    /// Words that only ask for something to be played. A request made of nothing else names nothing.
    private static let vague: Set<String> = [
        "play", "watch", "start", "put", "on", "something", "anything", "some", "a", "video", "videos", "please", "me", "for",
        "in", "kotube", "music", "song", "songs", "to", "listen", "continue", "resume",
    ]
    /// Words that lead up to a name ("play the latest from …") or trail after it ("… videos"), and aren't part of it.
    private static let leading: Set<String> = [
        "play", "watch", "start", "put", "on", "the", "a", "an", "some", "latest", "newest", "new", "recent", "most", "last",
        "video", "videos", "upload", "uploads", "episode", "from", "by", "of",
    ]
    private static let trailing: Set<String> = ["video", "videos", "upload", "uploads", "episode", "channel", "in", "on", "kotube", "please"]

    /// Letters and digits only, lowercased: "Pixel Harbor" and "PixelHarbor" are the same name.
    static func squeezed(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func words(of text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    /// A request, or a name, without the words that lead up to it and trail after it.
    static func core(of text: String) -> [String] {
        var words = words(of: text)
        while let first = words.first, leading.contains(first) { words.removeFirst() }
        while let last = words.last, trailing.contains(last) { words.removeLast() }
        return words
    }

    /// What was asked for, without "play" or "watch" in front of it or "please" after.
    static func asSaid(_ text: String) -> String {
        let asking: Set<String> = ["play", "watch", "start", "resume", "continue"]
        var parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init)
        if parts.count > 1, let first = parts.first, asking.contains(first.lowercased()) { parts.removeFirst() }
        if parts.count > 1, parts.last?.lowercased() == "please" { parts.removeLast() }
        return parts.joined(separator: " ")
    }

    static func request(_ text: String, channels: [(id: String, name: String)]) -> Request {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = words(of: said)
        // Only words that ask for anything at all: "play something". ("New" or "The Last Video" could be
        // a title: those are looked for.)
        guard !all.isEmpty, !all.allSatisfy(vague.contains) else { return .continuing }
        // A channel's name, as it is or with the same lead-in set aside on both sides ("the latest from
        // The Verge" and "The Verge" both come down to "verge").
        let whole = squeezed(said), named = core(of: said).joined()
        if let channel = channels.first(where: { squeezed($0.name) == whole }) { return .channel(id: channel.id, name: channel.name) }
        if !named.isEmpty, let channel = channels.first(where: { core(of: $0.name).joined() == named || squeezed($0.name) == named }) {
            return .channel(id: channel.id, name: channel.name)
        }
        // Otherwise the name that was said, without "play the latest from" in front of it.
        let name = core(of: said)
        return .words(name.isEmpty ? said : name.joined(separator: " "))
    }

    /// Whether YouTube may be asked. Not while trying the app with made-up data, and not offline.
    static let mayAskYouTube = !CommandLine.arguments.contains { $0.hasPrefix("--demo") || $0 == "--siri-offline" || $0.hasSuffix("-check") }

    // MARK: Found outside the library

    /// Videos found on YouTube or a channel's page lately. Siri names the one it picked by its ID
    /// alone, a moment later: this is where that ID is a video again.
    private static let found = OSAllocatedUnfairLock(initialState: (videos: [String: VideoSummary](), order: [String]()))

    static func remember(_ videos: [VideoSummary]) {
        found.withLock { state in
            for video in videos where state.videos[video.id] == nil {
                state.videos[video.id] = video
                state.order.append(video.id)
            }
            while state.order.count > 200 { state.videos[state.order.removeFirst()] = nil }
        }
    }

    static func remembered(_ id: String) -> VideoSummary? { found.withLock { $0.videos[id] } }

    // MARK: Searching

    /// The channels you follow.
    @MainActor static func channels() -> [(id: String, name: String)] {
        let profile = Profiles.currentId
        let subscriptions = (try? LibraryStore.shared.mainContext.fetch(
            FetchDescriptor<Subscription>(predicate: #Predicate { $0.profileId == profile }, sortBy: [SortDescriptor(\.name)]))) ?? []
        return subscriptions.map { ($0.channelId, $0.name) }
    }

    /// What you were watching, then Watch Later.
    @MainActor static func continuing() -> [VideoSummary] {
        let context = LibraryStore.shared.mainContext
        let videos = context.inProgressRecords(limit: 8).map(\.summary) + context.items(in: Playlist.watchLaterId, limit: 12).map(\.summary)
        var seen = Set<String>()
        return videos.filter { seen.insert($0.id).inserted }
    }

    /// A followed channel's uploads, newest first: from the saved feed, and from its page when the feed
    /// has none of it.
    @MainActor static func newest(from channelId: String, online: Bool = mayAskYouTube) async -> [VideoSummary] {
        let saved = await SiriFeed.videos(profile: Profiles.currentId).filter { $0.channelId == channelId }
            .sorted { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }
        if !saved.isEmpty || !online { return saved }
        let page = (try? await YouTubeEngine.shared.channel(channelId))?.videos.filter { $0.isShort != true } ?? []
        remember(page)
        return page
    }

    /// A video known by its ID: from the library, the saved feed, or found a moment ago.
    @MainActor static func video(_ id: String) async -> VideoSummary? {
        if let known = LibraryStore.shared.mainContext.knownSummary(for: id) ?? remembered(id) { return known }
        return await SiriFeed.videos(profile: Profiles.currentId).first { $0.id == id }
    }

    /// The videos at these links. A link to a video KoTube hasn't seen is still that video.
    @MainActor static func videos(at links: [URL]) async -> [VideoSummary] {
        var videos: [VideoSummary] = []
        for id in links.compactMap({ DeepLink.youTubeVideoId(in: $0.absoluteString) }) {
            if let known = await video(id) {
                videos.append(known)
            } else {
                // No title yet: the app's own way of keeping a video it hasn't opened. The watch page fills it in.
                let bare = VideoSummary(id: id, title: "", author: nil, channelId: nil, duration: nil,
                                        thumbnail: thumbnailURL(for: id), views: nil, published: nil)
                remember([bare])
                videos.append(bare)
            }
        }
        return videos
    }

    /// Videos for a spoken request.
    @MainActor static func videos(matching text: String, limit: Int = 20, online: Bool = mayAskYouTube) async -> [VideoSummary] {
        switch request(text, channels: channels()) {
        case .continuing:
            return Array(continuing().prefix(limit))
        case .channel(let id, _):
            return Array(await newest(from: id, online: online).prefix(limit))
        case .words(let core):
            // As it was said first: "The Last of Us" is a name, not a way of asking for "us". Only when nothing of yours has
            // that name is it looked for without the words that may only lead up to it, and never for a scrap of a word.
            let said = asSaid(text)
            var words = said, videos = await library(matching: said)
            if videos.isEmpty, core != said, core.count >= 4 {
                videos = await library(matching: core)
                if !videos.isEmpty { words = core }
            }
            if videos.count < 3, online, let results = try? await YouTubeEngine.shared.search(words) {
                let more = Array(results.videos.filter { $0.isShort != true }.prefix(8))
                remember(more)
                videos += more
            }
            var seen = Set<String>()
            return Array(videos.filter { seen.insert($0.id).inserted }.prefix(limit))
        }
    }

    /// Your library (what you've watched and saved), by title or channel, then the followed channels' newest.
    /// Read on the background worker: it looks through a few hundred rows, and a video may be playing.
    @MainActor static func library(matching words: String) async -> [VideoSummary] {
        let profile = Profiles.currentId
        var videos = await LibraryMaintenance.background().siriMatches(words, profile: profile)
        let heard = squeezed(words)
        videos += await SiriFeed.videos(profile: profile).filter {
            $0.title.localizedStandardContains(words) || isChannel($0.author, heard)
        }.prefix(20)
        var seen = Set<String>()
        return videos.filter { seen.insert($0.id).inserted }
    }

    /// Whether what was heard is this channel's name, or the start of it. Four letters at least, so
    /// "ed" isn't every channel with those letters in it.
    static func isChannel(_ name: String?, _ heard: String) -> Bool {
        guard heard.count >= 4, let name else { return false }
        return squeezed(name).hasPrefix(heard)
    }

    /// Which of these videos are music.
    static func songs(among videos: [VideoSummary]) async -> [VideoSummary] {
        let profile = Profiles.currentId
        let music = await LibraryMaintenance.background().musicVideos(among: videos.map(\.id), profile: profile)
        return videos.filter { music.contains($0.id) }
    }
}

/// The newest uploads from followed channels, as Home last saved them (read off the main thread;
/// nothing is fetched from YouTube for Siri's sake).
enum SiriFeed {
    private struct Saved: Decodable { let videos: [VideoSummary] }

    static func videos(profile: String) async -> [VideoSummary] {
        await Task.detached(priority: .userInitiated) {
            let file = URL.cachesDirectory.appending(path: profile.isEmpty ? "MeTube/feed.json" : "MeTube/feed-\(profile).json")
            guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return [] }
            return saved.videos.filter { $0.isShort != true }
        }.value
    }
}

extension LibraryMaintenance {
    /// Watched and saved videos whose title has these words, then those from a channel of that name.
    func siriMatches(_ words: String, profile: String) -> [VideoSummary] {
        var history = FetchDescriptor<WatchRecord>(
            predicate: #Predicate { $0.profileId == profile && $0.title.localizedStandardContains(words) },
            sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        history.fetchLimit = 30
        var listed = FetchDescriptor<PlaylistItem>(
            predicate: #Predicate { $0.profileId == profile && $0.title.localizedStandardContains(words) },
            sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        listed.fetchLimit = 30
        var videos = ((try? modelContext.fetch(history)) ?? []).filter { !$0.isShort }.map(\.summary) + ((try? modelContext.fetch(listed)) ?? []).map(\.summary)
        // By channel: compared here, not by the store (it can't compare a name that may be missing), and
        // with spaces set aside, so "Pixel Harbor" finds PixelHarbor. The newest few hundred of each.
        let heard = SiriSearch.squeezed(words)
        if heard.count >= 4 {
            var recent = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile && $0.title != "" },
                                                      sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
            recent.fetchLimit = 400
            var kept = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.profileId == profile && $0.title != "" },
                                                     sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
            kept.fetchLimit = 400
            let byChannel = ((try? modelContext.fetch(recent)) ?? []).filter { !$0.isShort }.map(\.summary) + ((try? modelContext.fetch(kept)) ?? []).map(\.summary)
            videos += byChannel.filter { SiriSearch.isChannel($0.author, heard) }.prefix(30)
        }
        var seen = Set<String>()
        return videos.filter { seen.insert($0.id).inserted }
    }

    /// The titled videos played most recently, newest first.
    func recentlyPlayed(profile: String, limit: Int) -> [VideoSummary] {
        var recent = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile && $0.title != "" },
                                                  sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        recent.fetchLimit = limit
        return ((try? modelContext.fetch(recent)) ?? []).map(\.summary)
    }
}
