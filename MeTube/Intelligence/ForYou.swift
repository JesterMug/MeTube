import Foundation

/// For You (the Search page's first browse tile): the newest uploads from your subscriptions you'd most likely want, ranked by how much
/// you watch each channel and whether a video's title fits your interests. Worked out on the device.
enum ForYou {
    struct Pick: Identifiable, Hashable {
        let video: VideoSummary
        /// Why it's here: an interest ("Chess"), or the channel.
        let reason: String
        /// The reason is an interest Apple Intelligence found.
        let isWritten: Bool
        var id: String { video.id }
    }

    /// Only the last two weeks' uploads; at most two per channel, so one channel can't take over.
    static func rank(_ videos: [VideoSummary], taste: Taste, interests: [Interest], now: Date = .now, limit: Int = 10) -> [Pick] {
        let window: TimeInterval = 14 * 86_400
        var scored: [(pick: Pick, score: Double)] = []
        for video in videos where video.isShort != true && !taste.watched.contains(video.id) {
            guard let date = video.publishedDate, now.timeIntervalSince(date) < window else { continue }
            let words = Set(TitleWords.of(video.title))
            // The interest with the most of its words in the title.
            let interest = interests.map { ($0, $0.keywords.filter(words.contains).count) }
                .filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0
            let affinity = taste.affinity(video.channelId)
            let freshness = 1 - max(0, now.timeIntervalSince(date)) / window
            let score = affinity * 0.6 + (interest == nil ? 0 : 0.3) + freshness * 0.1
            guard score >= 0.2 else { continue }
            let reason: String
            if let interest {
                reason = interest.name
            } else if affinity >= 0.5 {
                reason = "One of your favourites"
            } else {
                reason = "You watch \(video.author ?? "this channel")"
            }
            scored.append((Pick(video: video, reason: reason, isWritten: interest?.isWritten ?? false), score))
        }
        var perChannel: [String: Int] = [:]
        var picks: [Pick] = []
        for entry in scored.sorted(by: { $0.score > $1.score }) where picks.count < limit {
            let channel = entry.pick.video.channelId ?? entry.pick.video.author ?? entry.pick.video.id
            let count = perChannel[channel, default: 0] + 1
            perChannel[channel] = count
            if count <= 2 { picks.append(entry.pick) }
        }
        return picks
    }
}

extension ForYou {
    /// For You for the profile showing: its taste and interests, applied to the feed.
    @MainActor
    static func picks(for videos: [VideoSummary], progress: [String: Double], limit: Int = 10) async -> [Pick] {
        guard !videos.isEmpty else { return [] }
        let taste = await LibraryMaintenance(modelContainer: LibraryStore.shared).taste(profile: Profiles.currentId)
        let interests = await Interests.current(for: taste)
        return rank(videos, taste: taste, interests: interests, limit: limit).filter { (progress[$0.video.id] ?? 0) < 0.9 }
    }
}
