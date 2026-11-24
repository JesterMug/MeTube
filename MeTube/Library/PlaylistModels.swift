import Foundation
import SwiftData

/// A list of videos. Watch Later is a playlist with the fixed ID `Playlist.watchLaterId`.
/// IDs are strings chosen by us (UUIDs, or `freetube:<id>` for imports) so copies that arrive from
/// another device through iCloud can be recognised and merged.
@Model
final class Playlist {
    var playlistId: String = ""
    var name: String = ""
    var details: String?
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now

    init(playlistId: String = UUID().uuidString, name: String, details: String? = nil, createdAt: Date = .now) {
        self.playlistId = playlistId
        self.name = name
        self.details = details
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    static let watchLaterId = "watch-later"
    var isWatchLater: Bool { playlistId == Self.watchLaterId }
}

/// One video in a playlist. Kept flat (no SwiftData relationship) so CloudKit sync stays simple.
@Model
final class PlaylistItem {
    var playlistId: String = ""
    var videoId: String = ""
    var title: String = ""
    var author: String?
    var channelId: String?
    var lengthSeconds: Int?
    var addedAt: Date = Date.now

    init(playlistId: String, video: VideoSummary, lengthSeconds: Int? = nil, addedAt: Date = .now) {
        self.playlistId = playlistId
        videoId = video.id
        title = video.title
        author = video.author
        channelId = video.channelId
        self.lengthSeconds = lengthSeconds ?? video.duration.flatMap(parseDuration)
        self.addedAt = addedAt
    }

    var summary: VideoSummary {
        VideoSummary(id: videoId, title: title, author: author, channelId: channelId,
                     duration: lengthSeconds.map(formatDuration), thumbnail: thumbnailURL(for: videoId),
                     views: nil, published: nil)
    }
}

/// A named set of subscribed channels, used to filter the subscription feed.
@Model
final class ChannelGroup {
    var groupId: String = ""
    var name: String = ""
    var channelIds: [String] = []
    var createdAt: Date = Date.now

    init(groupId: String = UUID().uuidString, name: String, channelIds: [String] = []) {
        self.groupId = groupId
        self.name = name
        self.channelIds = channelIds
    }
}

/// "12:34" or "1:02:03" → seconds.
func parseDuration(_ text: String) -> Int? {
    let parts = text.split(separator: ":").compactMap { Int($0) }
    guard !parts.isEmpty, parts.count == text.split(separator: ":").count else { return nil }
    return parts.reduce(0) { $0 * 60 + $1 }
}

extension ModelContext {
    func playlist(_ playlistId: String) -> Playlist? {
        try? fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.playlistId == playlistId })).first
    }

    /// Watch Later always exists; created on first use.
    func watchLater() -> Playlist {
        if let existing = playlist(Playlist.watchLaterId) { return existing }
        let list = Playlist(playlistId: Playlist.watchLaterId, name: "Watch Later")
        insert(list)
        return list
    }

    func items(in playlistId: String) -> [PlaylistItem] {
        (try? fetch(FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == playlistId },
                                                  sortBy: [SortDescriptor(\.addedAt, order: .reverse)]))) ?? []
    }

    func contains(_ videoId: String, in playlistId: String) -> Bool {
        var descriptor = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == playlistId && $0.videoId == videoId })
        descriptor.fetchLimit = 1
        return ((try? fetchCount(descriptor)) ?? 0) > 0
    }

    func add(_ video: VideoSummary, to playlist: Playlist) {
        guard !contains(video.id, in: playlist.playlistId) else { return }
        insert(PlaylistItem(playlistId: playlist.playlistId, video: video, lengthSeconds: watchRecord(for: video.id)?.lengthSeconds))
        playlist.updatedAt = .now
        try? save()
    }

    func remove(_ videoId: String, from playlistId: String) {
        let matches = (try? fetch(FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == playlistId && $0.videoId == videoId }))) ?? []
        matches.forEach(delete)
        playlist(playlistId)?.updatedAt = .now
        try? save()
    }

    func toggleWatchLater(_ video: VideoSummary) {
        let list = watchLater()
        if contains(video.id, in: list.playlistId) { remove(video.id, from: list.playlistId) } else { add(video, to: list) }
    }

    func deletePlaylist(_ playlist: Playlist) {
        let id = playlist.playlistId
        try? delete(model: PlaylistItem.self, where: #Predicate { $0.playlistId == id })
        delete(playlist)
        try? save()
    }
}
