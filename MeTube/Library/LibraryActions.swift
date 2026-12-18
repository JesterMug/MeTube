import Foundation
import SwiftData

/// Changes to the library that more than one place makes: a button, Siri, the Shortcuts app. Each is
/// made here once, so asking for it by voice does exactly what tapping it does.
@MainActor
enum LibraryActions {
    /// A playlist by its ID. Watch Later and Liked Videos are made the first time they're needed.
    static func playlist(_ id: String, in context: ModelContext) -> Playlist? {
        switch id {
        case Playlist.watchLaterId: context.watchLater()
        case Playlist.likedId: context.liked()
        default: context.playlist(id)
        }
    }

    /// Likes a video or takes the like away. Says whether it is liked afterwards.
    @discardableResult
    static func setLiked(_ liked: Bool, _ video: VideoSummary, in context: ModelContext) -> Bool {
        if context.isLiked(video.id) != liked { context.toggleLike(video) }
        return liked
    }

    enum Change { case done, alreadySo, gone, notAllowed }

    /// Adds a video to a playlist by its ID: one of yours, or one shared with other people.
    static func add(_ video: VideoSummary, toList id: String, in context: ModelContext) -> Change {
        if id.hasPrefix(SharedPlaylist.idPrefix) {
            // (This profile's only.)
            guard let shared = SharedPlaylists.shared.shown.first(where: { $0.id == id }) else { return .gone }
            guard shared.canEdit else { return .notAllowed }
            guard !shared.items.contains(where: { $0.videoId == video.id }) else { return .alreadySo }
            SharedPlaylists.shared.add(video, length: context.watchRecord(for: video.id)?.lengthSeconds, to: id)
            return .done
        }
        guard let list = playlist(id, in: context) else { return .gone }
        guard !context.contains(video.id, in: list.playlistId) else { return .alreadySo }
        context.add(video, to: list)
        return .done
    }

    /// Takes a video out of a playlist by its ID.
    static func remove(_ videoId: String, fromList id: String, in context: ModelContext) -> Change {
        if id.hasPrefix(SharedPlaylist.idPrefix) {
            guard let shared = SharedPlaylists.shared.shown.first(where: { $0.id == id }) else { return .gone }
            guard shared.canEdit else { return .notAllowed }
            guard shared.items.contains(where: { $0.videoId == videoId }) else { return .alreadySo }
            SharedPlaylists.shared.remove(videoId, from: id)
            return .done
        }
        guard let list = playlist(id, in: context) else { return .gone }
        guard context.contains(videoId, in: list.playlistId) else { return .alreadySo }
        context.remove(videoId, from: list.playlistId)
        return .done
    }

    /// When a video was added to one of your own playlists (its place in the list). Nil when it isn't there.
    static func whenAdded(_ videoId: String, toList id: String, in context: ModelContext) -> Date? {
        guard !id.hasPrefix(SharedPlaylist.idPrefix) else { return nil }
        return context.items(in: id).first { $0.videoId == videoId }?.addedAt
    }

    /// Puts a video back in a playlist where it was (Undo). A shared playlist takes it at the top.
    static func putBack(_ video: VideoSummary, inList id: String, addedAt: Date?, in context: ModelContext) {
        guard let addedAt, !id.hasPrefix(SharedPlaylist.idPrefix) else { _ = add(video, toList: id, in: context); return }
        guard let list = playlist(id, in: context), !context.contains(video.id, in: list.playlistId) else { return }
        context.insert(PlaylistItem(playlistId: list.playlistId, video: video, addedAt: addedAt))
        list.updatedAt = .now
        context.saveOrLog()
    }

    /// Follows a channel again as it was followed before (Undo): its picture, and its place among your channels.
    static func followAgain(channelId: String, name: String, avatarURL: String?, since: Date?, origin: String?, in context: ModelContext) {
        guard !isSubscribed(to: channelId, in: context) else { return }
        let subscription = Subscription(channelId: channelId, name: name, avatarURL: avatarURL)
        if let since { subscription.subscribedAt = since }
        subscription.origin = origin
        context.insert(subscription)
        context.saveOrLog()
    }

    static func subscription(to channelId: String, in context: ModelContext) -> Subscription? {
        let profile = Profiles.currentId
        return (try? context.fetch(FetchDescriptor<Subscription>(predicate: #Predicate { $0.channelId == channelId && $0.profileId == profile })))?.first
    }

    /// Several videos into one of your own playlists, saved once (each on its own is a save, a redraw
    /// of everything and an upload apiece). In the order given, the first on top. Says how many were new.
    static func add(all videos: [VideoSummary], to list: Playlist, in context: ModelContext) -> Int {
        let existing = context.items(in: list.playlistId)
        var seen = Set(existing.map(\.videoId))
        let new = videos.filter { seen.insert($0.id).inserted }
        guard !new.isEmpty else { return 0 }
        // All of them above what's there, even something added a moment ago.
        let newest = existing.map(\.addedAt).max() ?? .distantPast
        let now = max(Date.now, newest.addingTimeInterval(0.001 * Double(new.count + 1)))
        // A moment apart, so they keep their order (newest added is on top).
        for (offset, video) in new.enumerated() {
            context.insert(PlaylistItem(playlistId: list.playlistId, video: video, addedAt: now.addingTimeInterval(-0.001 * Double(offset))))
        }
        list.updatedAt = now
        context.saveOrLog()
        return new.count
    }

    /// Whether a playlist of this name exists already: yours, the two that always do, or a shared one.
    static func hasPlaylist(named name: String, in context: ModelContext) -> Bool {
        let profile = Profiles.currentId
        let lists = (try? context.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.profileId == profile }))) ?? []
        let names = lists.map(\.name) + ["Watch Later", "Liked Videos"] + SharedPlaylists.shared.shown.map(\.name)
        return names.contains { $0.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    /// A new, empty playlist. Nil when the name is blank or a playlist of that name exists.
    static func makePlaylist(named name: String, in context: ModelContext) -> Playlist? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !hasPlaylist(named: name, in: context) else { return nil }
        let list = Playlist(name: String(name.prefix(100)))
        context.insert(list)
        context.saveOrLog()
        return list
    }

    /// A free name beside one that's taken: "Gym 2", then "Gym 3". Nil when none of the first few is free.
    static func spareName(for name: String, in context: ModelContext) -> String? {
        (2...9).lazy.map { "\(name) \($0)" }.first { !hasPlaylist(named: $0, in: context) }
    }

    static func isSubscribed(to channelId: String, in context: ModelContext) -> Bool {
        let profile = Profiles.currentId
        var descriptor = FetchDescriptor<Subscription>(predicate: #Predicate { $0.channelId == channelId && $0.profileId == profile })
        descriptor.fetchLimit = 1
        return ((try? context.fetchCount(descriptor)) ?? 0) > 0
    }

    /// Follows a channel or stops following it. False when nothing needed changing.
    @discardableResult
    static func setSubscribed(_ on: Bool, channelId: String, name: String, in context: ModelContext) -> Bool {
        guard isSubscribed(to: channelId, in: context) != on else { return false }
        context.toggleSubscription(channelId: channelId, name: name, avatarURL: nil)
        return true
    }

    /// Whether new videos from a channel are announced. Every copy of its settings is set (two devices
    /// can each have made one before iCloud folds them together, and one left on would ring it again).
    static func setNotifies(_ on: Bool, channelId: String, in context: ModelContext) {
        let profile = Profiles.currentId
        let all = (try? context.fetch(FetchDescriptor<ChannelSettings>(predicate: #Predicate { $0.profileId == profile }))) ?? []
        let settings = all.filter { $0.channelId == channelId }
        if settings.isEmpty {
            let new = ChannelSettings(channelId: channelId)
            new.notifies = on
            context.insert(new)
        }
        for record in settings { record.notifies = on }
        context.saveOrLog()
        #if !os(tvOS)
        if on {
            UploadNotifier.shared.startWatching(channelId)
            #if os(iOS)
            UploadNotifier.shared.scheduleBackgroundCheck()
            #endif
        }
        #endif
    }
}
