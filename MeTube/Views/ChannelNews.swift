import Foundation

/// Whether a channel has something new, and the last thing it posted.
@MainActor
enum ChannelNews {
    /// An upload from the last day not yet started.
    static func fresh(in videos: [VideoSummary], progress: [String: Double]) -> Set<String> {
        let cutoff = Date.now.addingTimeInterval(-86_400)
        return Set(videos.filter { ($0.publishedDate ?? .distantPast) > cutoff && progress[$0.id] == nil }.compactMap(\.channelId))
    }

    /// Most recent uploader first. Channels without recent uploads keep alphabetical order after them.
    static func latestFirst(_ subscriptions: [Subscription], videos: [VideoSummary]) -> [Subscription] {
        var rank: [String: Int] = [:]
        for (index, video) in videos.enumerated() {
            if let id = video.channelId, rank[id] == nil { rank[id] = index }
        }
        return subscriptions.sorted { (rank[$0.channelId] ?? .max, $0.name) < (rank[$1.channelId] ?? .max, $1.name) }
    }
}
