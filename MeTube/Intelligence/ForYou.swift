import Foundation

/// For You (the Search page's first browse tile): the newest uploads from your subscriptions you'd most
/// likely want, ranked by how much you watch each channel and whether a video's title fits your
/// interests.
enum ForYou {
    /// Only the last two weeks' uploads you haven't watched; at most two per channel, so one channel
    /// can't take over.
    static func rank(_ videos: [VideoSummary], taste: Taste, interests: [Interest], now: Date = .now, limit: Int = 10) -> [VideoSummary] {
        let window: TimeInterval = 14 * 86_400
        var scored: [(video: VideoSummary, score: Double)] = []
        let mine = TasteProfile.current().matcher(now: now)
        for video in videos where video.isShort != true && !taste.watched.contains(video.id) {
            guard let date = video.publishedDate, now.timeIntervalSince(date) < window else { continue }
            let fitsInterest = interests.contains { $0.fits(video) }
            let freshness = 1 - max(0, now.timeIntervalSince(date)) / window
            let score = taste.affinity(video.channelId) * 0.6 + (fitsInterest ? 0.3 : 0) + freshness * 0.1 + mine.fit(video) * 0.25 - TastePassedOver.weariness(video.id)
            if score >= 0.2 { scored.append((video, score)) }
        }
        var perChannel: [String: Int] = [:]
        var picks: [VideoSummary] = []
        for entry in scored.sorted(by: { $0.score > $1.score }) where picks.count < limit {
            let channel = entry.video.channelId ?? entry.video.author ?? entry.video.id
            let count = perChannel[channel, default: 0] + 1
            perChannel[channel] = count
            if count <= 2 { picks.append(entry.video) }
        }
        return picks
    }

    /// For You for the profile showing: its taste and interests, applied to the feed, without anything
    /// already (nearly) watched.
    @MainActor
    static func picks(for videos: [VideoSummary], progress: [String: Double], limit: Int = 10) async -> [VideoSummary] {
        guard !videos.isEmpty else { return [] }
        let profile = Profiles.currentId
        let taste = await LibraryMaintenance.background().taste(profile: profile)
        // (The topics known so far: finding them afresh can take Apple Intelligence a minute, and someone is waiting.)
        let interests = Interests.quick(for: taste, profile: profile)
        // Another profile by now: its picks are for whoever asks next.
        guard profile == Profiles.currentId else { return [] }
        return await Task.detached(priority: .userInitiated) { rank(videos, taste: taste, interests: interests, limit: limit) }.value.filter { !Watched.isFinished(progress: progress[$0.id], length: nil) }
    }
}
