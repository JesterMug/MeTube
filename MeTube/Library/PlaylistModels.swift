import Foundation
import SwiftData

/// A list of videos. Watch Later is a playlist with the fixed ID `Playlist.watchLaterId`.
/// IDs are strings chosen by us (UUIDs, or `freetube:<id>` for imports) so copies that arrive from
/// another device through iCloud can be recognised and merged.
/// Synced with its personal fields end-to-end encrypted in iCloud (see `Legacy` for the records
/// from before, which are moved into these).
typealias Playlist = SealedPlaylist

@Model
final class SealedPlaylist: LibraryCopy {
    /// This copy's own ID, the same on every device: picks which of two identical copies stays (see
    /// `LibraryStore.mergeDuplicates`).
    var copyId: String = UUID().uuidString
    @Attribute(.allowsCloudEncryption) var playlistId: String = ""
    @Attribute(.allowsCloudEncryption) var name: String = ""
    @Attribute(.allowsCloudEncryption) var details: String?
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now
    var profileId: String = ""

    init(playlistId: String = UUID().uuidString, name: String, details: String? = nil, createdAt: Date = .now) {
        profileId = Profiles.currentId
        self.playlistId = playlistId
        self.name = name
        self.details = details
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    static let watchLaterId = "watch-later"
    /// Videos you've liked in KoTube (your own list, synced through iCloud; YouTube isn't told).
    static let likedId = "liked"
    /// Songs from the YouTube Music library, brought in by a Google Takeout import. An ordinary
    /// playlist otherwise: it can be renamed, changed or deleted.
    static let musicLibraryId = "music-library"
    var isWatchLater: Bool { playlistId == Self.watchLaterId }
    var isMusicLibrary: Bool { playlistId == Self.musicLibraryId }
    /// Watch Later and Liked: always there, never renamed or deleted, and listed on their own.
    var isBuiltIn: Bool { playlistId == Self.watchLaterId || playlistId == Self.likedId }
}

/// One video in a playlist. Kept flat (no SwiftData relationship) so CloudKit sync stays simple.
/// Synced with its personal fields end-to-end encrypted in iCloud (see `Legacy` for the records
/// from before, which are moved into these).
typealias PlaylistItem = SealedPlaylistItem

@Model
final class SealedPlaylistItem: LibraryCopy {
    /// This copy's own ID, the same on every device: picks which of two identical copies stays (see
    /// `LibraryStore.mergeDuplicates`).
    var copyId: String = UUID().uuidString
    @Attribute(.allowsCloudEncryption) var playlistId: String = ""
    @Attribute(.allowsCloudEncryption) var videoId: String = ""
    @Attribute(.allowsCloudEncryption) var title: String = ""
    @Attribute(.allowsCloudEncryption) var author: String?
    @Attribute(.allowsCloudEncryption) var channelId: String?
    var lengthSeconds: Int?
    var addedAt: Date = Date.now
    var profileId: String = ""
    /// Where it came from when it wasn't saved in KoTube: `takeout` or `freetube` (see `ImportOrigin`).
    var origin: String?

    init(playlistId: String, video: VideoSummary, lengthSeconds: Int? = nil, addedAt: Date = .now) {
        profileId = Profiles.currentId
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

/// Putting videos somewhere else in a playlist by hand. A playlist is newest first, so its order is
/// the videos' `addedAt` dates: the moved ones take dates between their new neighbours'.
enum PlaylistOrder {
    /// `moving` goes in at `index` of `rest` (the list without them). Returns the new order.
    @discardableResult
    static func place(_ moving: [PlaylistItem], at index: Int, among rest: [PlaylistItem], now: Date = .now) -> [PlaylistItem] {
        guard !moving.isEmpty else { return rest }
        let at = min(max(index, 0), rest.count)
        var order = rest
        order.insert(contentsOf: moving, at: at)
        let count = moving.count
        let newer = at > 0 ? order[at - 1].addedAt : nil
        let older = at + count < order.count ? order[at + count].addedAt : nil
        switch (newer, older) {
        case let (newer?, older?) where newer.timeIntervalSince(older) > 0.002 * Double(count + 1):
            let step = newer.timeIntervalSince(older) / Double(count + 1)
            for (offset, item) in moving.enumerated() { item.addedAt = newer.addingTimeInterval(-step * Double(offset + 1)) }
        case (nil, let older?):
            let top = max(now, older.addingTimeInterval(Double(count)))
            for (offset, item) in moving.enumerated() { item.addedAt = top.addingTimeInterval(-Double(offset)) }
        case (let newer?, nil):
            for (offset, item) in moving.enumerated() { item.addedAt = newer.addingTimeInterval(-Double(offset + 1)) }
        default:
            // No room between the neighbours (or nothing else in the list): space the whole list out,
            // keeping the new order.
            let top = order.first?.addedAt ?? now
            for (offset, item) in order.enumerated() { item.addedAt = top.addingTimeInterval(-Double(offset)) }
        }
        return order
    }
}

/// A named set of subscribed channels, used to filter the subscription feed.
/// Synced with its personal fields end-to-end encrypted in iCloud (see `Legacy` for the records
/// from before, which are moved into these).
typealias ChannelGroup = SealedChannelGroup

@Model
final class SealedChannelGroup: LibraryCopy {
    /// This copy's own ID, the same on every device: picks which of two identical copies stays (see
    /// `LibraryStore.mergeDuplicates`).
    var copyId: String = UUID().uuidString
    var groupId: String = ""
    @Attribute(.allowsCloudEncryption) var name: String = ""
    @Attribute(.allowsCloudEncryption) var channelIds: [String] = []
    var createdAt: Date = Date.now
    var profileId: String = ""

    init(groupId: String = UUID().uuidString, name: String, channelIds: [String] = []) {
        profileId = Profiles.currentId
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
        let profile = Profiles.currentId
        return try? fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.playlistId == playlistId && $0.profileId == profile })).first
    }

    /// Watch Later always exists; created on first use.
    func watchLater() -> Playlist {
        if let existing = playlist(Playlist.watchLaterId) { return existing }
        let list = Playlist(playlistId: Playlist.watchLaterId, name: "Watch Later")
        insert(list)
        return list
    }

    /// Liked Videos always exists; created on first use. A list imported from Google Takeout as
    /// "Liked videos" is folded into it.
    func liked() -> Playlist {
        if let existing = playlist(Playlist.likedId) { return existing }
        let list = Playlist(playlistId: Playlist.likedId, name: "Liked Videos")
        insert(list)
        return list
    }

    func isLiked(_ videoId: String) -> Bool { contains(videoId, in: Playlist.likedId) }

    func toggleLike(_ video: VideoSummary) {
        let list = liked()
        if contains(video.id, in: list.playlistId) { remove(video.id, from: list.playlistId) } else { add(video, to: list) }
    }

    /// A Takeout "Liked videos" playlist (imported before Liked existed) becomes Liked Videos.
    func foldImportedLikes() {
        guard let imported = playlist("takeout:Liked videos") else { return }
        let list = liked()
        var have = Set(items(in: list.playlistId).map(\.videoId))
        for item in items(in: imported.playlistId) {
            if have.insert(item.videoId).inserted { item.playlistId = list.playlistId } else { delete(item) }
        }
        delete(imported)
        try? save()
    }

    /// A playlist as it plays: its name and its videos in its own order (newest added first).
    @MainActor
    func playable(_ playlistId: String) -> (name: String, videos: [VideoSummary]) {
        // The music mix is made, not kept.
        if MusicMix.isMix(playlistId) {
            let mix = MusicMixModel.shared.mix(for: playlistId)
            return (mix?.title ?? "Music", mix?.tracks ?? [])
        }
        // A shared playlist isn't in the library: it's kept by `SharedPlaylists`.
        if playlistId.hasPrefix(SharedPlaylist.idPrefix) {
            let shared = SharedPlaylists.shared.list(playlistId)
            return (shared?.name ?? "Shared Playlist", shared?.videos ?? [])
        }
        let name = playlist(playlistId)?.name ?? (playlistId == Playlist.watchLaterId ? "Watch Later" : playlistId == Playlist.likedId ? "Liked Videos" : "Playlist")
        return (name, items(in: playlistId).map(\.summary))
    }

    func items(in playlistId: String) -> [PlaylistItem] {
        let profile = Profiles.currentId
        return (try? fetch(FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == playlistId && $0.profileId == profile },
                                                  sortBy: [SortDescriptor(\.addedAt, order: .reverse)]))) ?? []
    }

    func contains(_ videoId: String, in playlistId: String) -> Bool {
        let profile = Profiles.currentId
        var descriptor = FetchDescriptor<PlaylistItem>(predicate: #Predicate {
            $0.playlistId == playlistId && $0.videoId == videoId && $0.profileId == profile
        })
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
        let profile = Profiles.currentId
        let matches = (try? fetch(FetchDescriptor<PlaylistItem>(predicate: #Predicate {
            $0.playlistId == playlistId && $0.videoId == videoId && $0.profileId == profile
        }))) ?? []
        matches.forEach(delete)
        playlist(playlistId)?.updatedAt = .now
        try? save()
    }

    func toggleWatchLater(_ video: VideoSummary) {
        let list = watchLater()
        if contains(video.id, in: list.playlistId) { remove(video.id, from: list.playlistId) } else { add(video, to: list) }
    }

    /// Adds a YouTube playlist to the library as a playlist of its own (or brings one added earlier up
    /// to date with any new videos). Returns the playlist and how many videos were added.
    func importYouTubePlaylist(_ id: String, _ source: YouTubePlaylist) -> (Playlist, Int) {
        let playlistId = "youtube:\(id)"
        let list: Playlist
        if let existing = playlist(playlistId) {
            list = existing
        } else {
            list = Playlist(playlistId: playlistId, name: source.title,
                            details: source.author.map { "From YouTube · \($0)" } ?? "From YouTube")
            insert(list)
        }
        var have = Set(items(in: playlistId).map(\.videoId))
        var added = 0
        // Kept in YouTube's order: the first video is the newest addition here.
        let start = Date.now
        for (index, video) in source.videos.enumerated() where have.insert(video.id).inserted {
            insert(PlaylistItem(playlistId: playlistId, video: video, addedAt: start.addingTimeInterval(-Double(index))))
            added += 1
        }
        list.updatedAt = .now
        try? save()
        return (list, added)
    }

    func deletePlaylist(_ playlist: Playlist) {
        let id = playlist.playlistId
        let profile = playlist.profileId
        try? delete(model: PlaylistItem.self, where: #Predicate { $0.playlistId == id && $0.profileId == profile })
        delete(playlist)
        try? save()
    }
}

/// A playlist at a glance, for the Library page.
struct PlaylistStats: Sendable, Equatable {
    var count = 0
    /// Total length of the videos whose length is known.
    var seconds = 0
    /// Videos whose length isn't known yet (imported ones, until `PlaylistLengths` has asked): the
    /// total is then "at least" that long.
    var unknownLengths = 0
    /// The newest addition (the playlist's artwork).
    var newest: VideoSummary?
    /// The newest four, for a cover of four pictures.
    var covers: [VideoSummary] = []
}

extension LibraryMaintenance {
    /// Every playlist's count, length and newest video, in one pass over the profile's saved videos.
    func playlistStats(profile: String) -> [String: PlaylistStats] {
        let items = (try? modelContext.fetch(FetchDescriptor<PlaylistItem>(
            predicate: #Predicate { $0.profileId == profile },
            sortBy: [SortDescriptor(\.addedAt, order: .reverse)]))) ?? []
        var stats: [String: PlaylistStats] = [:]
        let lengthless = PlaylistLengths.withoutLength()
        for item in items {
            var entry = stats[item.playlistId] ?? PlaylistStats()
            if entry.newest == nil { entry.newest = item.summary }
            if entry.covers.count < 4 { entry.covers.append(item.summary) }
            entry.count += 1
            entry.seconds += item.lengthSeconds ?? 0
            if item.lengthSeconds == nil, !lengthless.contains(item.videoId) { entry.unknownLengths += 1 }
            stats[item.playlistId] = entry
        }
        return stats
    }

    /// The video watched last (History's picture in Library), or nil with no history.
    func latestWatched(profile: String) -> (video: VideoSummary, at: Date)? {
        var descriptor = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile },
                                                      sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first.map { ($0.summary, $0.lastWatched) }
    }
}
