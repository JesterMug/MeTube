import AppIntents
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
#if !os(tvOS)
import CoreSpotlight
import CoreTransferable
#endif

// What Siri and Apple Intelligence can know about KoTube beyond the spoken shortcuts:
//
// - What's on screen. The video, channel or playlist showing is named to the system as an app entity,
//   so "save this", "send this to …" or a question about it has something to refer to.
// - What's in the library. Your playlists, channels and recently watched and saved videos are put in
//   Spotlight's index on the device, so Siri and Spotlight can find them and open them here.
//
// Not here yet: Apple's Video domain (play content, creators) and custom actions for Siri AI. Both
// need the iOS 27.3 SDK, and Siri AI's custom actions can't go to external testers or the App Store
// while that is a developer preview. See PLAN.md.

extension View {
    /// Tells the system which of the app's things this page is showing.
    @ViewBuilder func onScreen<Entity: AppEntity>(_ type: Entity.Type, id: Entity.ID?, title: String) -> some View where Entity.ID == String {
        if SiriContext.talksToSystem, let id, !id.isEmpty {
            let identifier = EntityIdentifier(for: type, identifier: id)
            appEntityIdentifier(identifier)
                // The current activity as well: with one main thing on screen, that is what Siri reads.
                // (Keyed by the title too, so a name that loads after the page still reaches it.)
                .userActivity(SiriContext.viewingActivity, element: "\(id)|\(title)") { _, activity in
                    activity.title = title
                    activity.appEntityIdentifier = identifier
                    // KoTube's own index covers search, and nothing here is handed to another device.
                    activity.isEligibleForSearch = false
                    activity.isEligibleForHandoff = false
                }
        } else {
            self
        }
    }
}

extension View {
    /// The video page: named as the system's own kind of video where Siri's video domain exists (iPhone,
    /// iPad and Apple TV on 27.3), so "add this to my watch list" means this video. Elsewhere, as KoTube's.
    @ViewBuilder func onScreenVideo(id: String, title: String) -> some View {
        #if compiler(>=6.4.4) && (os(iOS) || os(tvOS))
        if #available(iOS 27.3, tvOS 27.3, *) {
            onScreen(SiriVideo.self, id: id, title: title)
        } else {
            onScreen(VideoEntity.self, id: id, title: title)
        }
        #else
        onScreen(VideoEntity.self, id: id, title: title)
        #endif
    }
}

extension View {
    /// One of several things on a page (a card in a row, a line in a list): named to the system, so
    /// "the second one" or "add that to Watch Later" has something to mean. The page's main thing is
    /// named with `onScreen`.
    @ViewBuilder func onScreenItem(video id: String) -> some View {
        if SiriContext.talksToSystem, !id.isEmpty { appEntityIdentifier(SiriContext.videoIdentifier(id)) } else { self }
    }

    @ViewBuilder func onScreenItem(playlist id: String) -> some View {
        if SiriContext.talksToSystem, !id.isEmpty { appEntityIdentifier(EntityIdentifier(for: PlaylistEntity.self, identifier: id)) } else { self }
    }

    /// Channels you follow only: those are the ones Siri can look up.
    @ViewBuilder func onScreenItem(channel id: String) -> some View {
        if SiriContext.talksToSystem, !id.isEmpty { appEntityIdentifier(EntityIdentifier(for: ChannelEntity.self, identifier: id)) } else { self }
    }
}

enum SiriContext {
    /// Whether the app tells the system what's on screen and what was done (Siri, Spotlight, shortcut
    /// names). Not in the simulator: its App Intents services fail an entitlement check on every such
    /// request and crash, again and again, and each crash puts a report dialog on the Mac.
    /// `--siri-check` turns it on there, to try this code.
    static let talksToSystem: Bool = {
        #if targetEnvironment(simulator)
        return CommandLine.arguments.contains("--siri-check")
        #else
        // Nor while the app checks itself: made-up playlists and channels are nobody's to find.
        return !CommandLine.arguments.contains { $0.hasSuffix("-check") }
        #endif
    }()

    /// A video as the system is told of it: the Video domain's kind where Siri has that domain (iPhone,
    /// iPad and Apple TV on 27.3), so "add this to my watch list" means this video. Elsewhere, KoTube's own.
    static func videoIdentifier(_ id: String) -> EntityIdentifier {
        #if compiler(>=6.4.4) && (os(iOS) || os(tvOS))
        if #available(iOS 27.3, tvOS 27.3, *) { return EntityIdentifier(for: SiriVideo.self, identifier: id) }
        #endif
        return EntityIdentifier(for: VideoEntity.self, identifier: id)
    }

    static let viewingActivity = "dev.metube.app.viewing"
    /// The video page: Siri's "this", and Handoff to your other devices.
    static let watchingActivity = "dev.metube.app.watching"
}

#if !os(tvOS)
/// The video page's activity: what Siri reads as "this" (as `onScreen` does for other pages), and what
/// Handoff offers your other devices, at the moment the video is at. A device without KoTube is given
/// the same moment on YouTube. Its own small view, so following the time redraws only this.
struct WatchingActivity: View {
    let model: WatchModel

    var body: some View {
        let id = model.summary.id, title = model.title
        let identifier = SiriContext.videoIdentifier(id)
        // A fresh moment every 15 seconds of playing, and on pause or play: not every tick.
        let moment = Int((model.playback?.time ?? 0) / 15)
        let playing = model.playback?.isPlaying ?? model.embedded?.isPlaying ?? false
        if SiriContext.talksToSystem {
            Color.clear
                .accessibilityHidden(true)
                .appEntityIdentifier(identifier)
                // (Held weakly: SwiftUI never lets go of what an activity's action holds, and each video's page
                // stayed in memory with its player after it was closed.)
                .userActivity(SiriContext.watchingActivity, element: "\(id)|\(title)|\(moment)|\(playing)") { [weak model] _, activity in
                    guard let model else { return }
                    let position = model.playback?.time ?? model.embedded?.position ?? 0
                    activity.title = title
                    activity.appEntityIdentifier = identifier
                    // KoTube's own index covers search.
                    activity.isEligibleForSearch = false
                    activity.isEligibleForHandoff = true
                    // Taken over on another device: it pauses here, so it isn't playing in two places.
                    activity.delegate = HandoffHandover.shared
                    var info: [String: Any] = ["videoId": id, "title": title, "position": position]
                    if !model.author.isEmpty { info["author"] = model.author }
                    if let channel = model.channelId { info["channelId"] = channel }
                    if let length = model.details?.lengthSeconds { info["length"] = length }
                    activity.userInfo = info
                    activity.requiredUserInfoKeys = ["videoId"]
                    var components = URLComponents(string: "https://www.youtube.com/watch")
                    components?.queryItems = [URLQueryItem(name: "v", value: id)] + (position >= 5 ? [URLQueryItem(name: "t", value: "\(Int(position))s")] : [])
                    activity.webpageURL = components?.url
                }
        }
    }
}
#endif

#if !os(tvOS)
/// Hears when the video page's activity is continued on another device (Handoff), and pauses the
/// video here: it carries on there from the same moment.
final class HandoffHandover: NSObject, NSUserActivityDelegate, @unchecked Sendable {
    static let shared = HandoffHandover()

    func userActivityWasContinued(_ userActivity: NSUserActivity) {
        Task { @MainActor in
            PlaybackSession.current?.pause()
            NowPlaying.shared.model?.embedded?.pause()
        }
    }
}
#endif

/// Opens a playlist's page (Spotlight, Siri, Shortcuts). Playing one is `PlayPlaylistIntent`.
struct OpenPlaylistIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Playlist"
    static let description = IntentDescription("Opens one of your playlists.")

    @Parameter(title: "Playlist", description: "One of your playlists. Watch Later and Liked Videos are playlists too.") var target: PlaylistEntity

    @MainActor func perform() async throws -> some IntentResult {
        DeepLinkRouter.shared.open(target.id.hasPrefix(SharedPlaylist.idPrefix) ? .sharedPlaylist(id: target.id) : .playlistPage(id: target.id))
        return .result()
    }
}

#if !os(tvOS)

// MARK: - Learning from use

/// Tells the system what was just done in the app, as the action it could have been asked for, so
/// Siri Suggestions and Spotlight can offer it again at the right moment ("Play Cooking" in the
/// evening). Once per thing per run of the app: the point is the habit, not every tap.
@MainActor
enum SiriLearning {
    private static var told = Set<String>()

    static func playedPlaylist(id: String, name: String, count: Int) {
        guard SiriContext.talksToSystem else { return }
        guard id != Playlist.watchLaterId else {
            if told.insert("watchLater").inserted { Task { _ = try? await IntentDonationManager.shared.donate(intent: PlayWatchLaterIntent()) } }
            return
        }
        guard id != Playlist.likedId else {
            if told.insert("liked").inserted { Task { _ = try? await IntentDonationManager.shared.donate(intent: PlayLikedIntent()) } }
            return
        }
        // (A mix or Downloads played as a list is none that can be asked for by name.)
        guard !id.hasPrefix(SharedPlaylist.idPrefix), !MusicMix.isMix(id), !id.hasPrefix(PlayQueue.downloadsPrefix) else { return }
        SiriRelevance.playing(playlist: PlaylistEntity(id: id, name: name, count: count))
        guard told.insert("playlist:\(id)").inserted else { return }
        let intent = PlayPlaylistIntent()
        intent.playlist = PlaylistEntity(id: id, name: name, count: count)
        Task { _ = try? await IntentDonationManager.shared.donate(intent: intent) }
    }

    /// The video most recently watched, taken up again.
    static func continuedWatching() {
        guard SiriContext.talksToSystem, told.insert("continue").inserted else { return }
        Task { _ = try? await IntentDonationManager.shared.donate(intent: ContinueWatchingIntent()) }
    }

    static func pickedForMe() {
        guard SiriContext.talksToSystem, told.insert("pickForMe").inserted else { return }
        Task { _ = try? await IntentDonationManager.shared.donate(intent: PickForMeIntent()) }
    }

    /// Channels you follow only: those are the ones Siri can name.
    static func openedChannel(id: String, name: String) {
        guard SiriContext.talksToSystem, !name.isEmpty, told.insert("channel:\(id)").inserted else { return }
        Task {
            guard await LibraryMaintenance.background().isSubscribed(to: id, profile: Profiles.currentId) else { return }
            let intent = OpenChannelIntent()
            intent.target = ChannelEntity(id: id, name: name)
            _ = try? await IntentDonationManager.shared.donate(intent: intent)
        }
    }
}

extension LibraryMaintenance {
    func isSubscribed(to channelId: String, profile: String) -> Bool {
        var descriptor = FetchDescriptor<Subscription>(predicate: #Predicate { $0.channelId == channelId && $0.profileId == profile })
        descriptor.fetchLimit = 1
        return ((try? modelContext.fetchCount(descriptor)) ?? 0) > 0
    }
}

// MARK: - Searching the app

/// The system's own "search in this app" action: asked to find something in KoTube, Siri and
/// Spotlight hand the words here and the Search page shows the results.
@AppIntent(schema: .system.searchInApp)
struct SearchInKoTubeIntent {
    static let searchScopes: [StringSearchScope] = [.general]

    var criteria: StringSearchCriteria

    @MainActor func perform() async throws -> some IntentResult {
        DeepLinkRouter.shared.open(.search(criteria.term))
        return .result()
    }
}

// MARK: - In Spotlight

extension VideoEntity: IndexedEntity {
    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.contentType = UTType.movie.identifier
        attributes.title = title
        attributes.displayName = title
        attributes.artist = author
        attributes.thumbnailURL = URL(string: thumbnailURL(for: id))
        attributes.keywords = ["KoTube", "video"] + (author.map { [$0] } ?? [])
        return attributes
    }
}

extension PlaylistEntity: IndexedEntity {
    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.title = name
        attributes.displayName = name
        attributes.contentDescription = "Playlist · \(videoCount(count))"
        attributes.keywords = ["KoTube", "playlist"]
        return attributes
    }
}

extension ChannelEntity: IndexedEntity {
    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.title = name
        attributes.displayName = name
        attributes.contentDescription = "Channel"
        attributes.keywords = ["KoTube", "channel"]
        return attributes
    }
}

// What the system can be handed when it's asked about one of these ("send this to …"): the link.
extension VideoEntity: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { URL(string: "https://www.youtube.com/watch?v=\($0.id)") ?? URL(filePath: "/") })
        ProxyRepresentation(exporting: \.title)
    }
}

extension ChannelEntity: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { URL(string: "https://www.youtube.com/channel/\($0.id)") ?? URL(filePath: "/") })
        ProxyRepresentation(exporting: \.name)
    }
}

extension PlaylistEntity: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.name)
    }
}

// The system can ask for Spotlight's copy to be made again, all of it or some of it.
extension VideoEntityQuery: IndexedEntityQuery {
    func reindexEntities(for identifiers: [String], indexDescription: CSSearchableIndexDescription) async throws {
        await LibraryIndex.reindex(identifiers, with: self)
    }
    func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws { await LibraryIndex.refillWhenAsked() }
}

extension PlaylistEntityQuery: IndexedEntityQuery {
    func reindexEntities(for identifiers: [String], indexDescription: CSSearchableIndexDescription) async throws {
        await LibraryIndex.reindex(identifiers, with: self)
    }
    func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws { await LibraryIndex.refillWhenAsked() }
}

extension ChannelEntityQuery: IndexedEntityQuery {
    func reindexEntities(for identifiers: [String], indexDescription: CSSearchableIndexDescription) async throws {
        await LibraryIndex.reindex(identifiers, with: self)
    }
    func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws { await LibraryIndex.refillWhenAsked() }
}

/// Keeps Spotlight's copy of the library current: the showing profile's playlists, channels, and the
/// videos most recently watched and saved. On the device only; another profile's library is never in
/// it (switching profiles empties it and fills it again).
@MainActor
enum LibraryIndex {
    private static let index = CSSearchableIndex(name: "KoTube")
    private static let stampKey = "spotlight.indexed"
    private static var pending: Task<Void, Never>?
    /// A fill is reading the library or adding to the index: something deleted meanwhile may be put back.
    private static var filling = false
    /// How many of the newest watched and saved videos are findable (the rest are a search away in the app).
    private static let videoLimit = 400

    /// After launch and now and then: fills the index if it's stale or was built for another profile.
    static func refreshIfStale() {
        guard SiriContext.talksToSystem else { return }
        let stamp = UserDefaults.standard.string(forKey: stampKey)?.split(separator: "|", maxSplits: 1).map(String.init) ?? []
        let fresh = stamp.count == 2 && stamp[0] == Profiles.currentId
            && Date.now.timeIntervalSince1970 - (Double(stamp[1]) ?? 0) < 6 * 3600
        if !fresh { schedule(after: .seconds(20), emptyingFirst: false) }
    }

    /// Something that must not stay findable changed (history cleared, a profile switched): emptied
    /// at once, and filled again shortly. Calls close together make one refill.
    static func rebuild(after delay: Duration = .seconds(3)) {
        guard SiriContext.talksToSystem else { return }
        SiriRelevance.forget()
        schedule(after: delay, emptyingFirst: true)
    }

    /// The system asks for the index to be made again (it lost it, or it restored the device).
    static func refillWhenAsked() {
        guard SiriContext.talksToSystem else { return }
        schedule(after: .seconds(1), emptyingFirst: false)
    }

    /// The system asks for some things to be put in the index again: those still in the library are,
    /// and the rest are taken out.
    static func reindex<Query: EntityQuery>(_ ids: [String], with query: Query) async where Query.Entity: IndexedEntity, Query.Entity.ID == String {
        guard SiriContext.talksToSystem, !ids.isEmpty else { return }
        do {
            let found = try await query.entities(for: ids)
            let gone = ids.filter { id in !found.contains { $0.id == id } }
            if !found.isEmpty { try await index.indexAppEntities(found) }
            if !gone.isEmpty { try await index.deleteAppEntities(identifiedBy: gone, ofType: Query.Entity.self) }
        } catch {
            Log.intelligence.error("spotlight: \(error.logged, privacy: .public)")
        }
    }

    private static func schedule(after delay: Duration, emptyingFirst: Bool) {
        let before = pending
        before?.cancel()
        pending = Task {
            // One at a time: the one before finishes (or notices it was cancelled) first, so an
            // older fill can never put its items back after this one's emptying.
            await before?.value
            if emptyingFirst { await empty() }
            try? await Task.sleep(for: delay)
            // Refilling never competes with a video for the chip; emptying didn't wait.
            while !Task.isCancelled, PlaybackSession.anythingPlaying { try? await Task.sleep(for: .seconds(30)) }
            guard !Task.isCancelled else { return }
            await fill()
        }
    }

    /// Something was deleted (a playlist, a channel unfollowed, a video no longer kept anywhere): out
    /// of Spotlight at once, not at the next refill.
    static func forget(videos: [String] = [], playlists: [String] = [], channels: [String] = []) {
        guard SiriContext.talksToSystem else { return }
        // A fill that read the library before this could add it back: taken out again once that fill is done.
        let running = filling ? pending : nil
        Task {
            await remove(videos: videos, playlists: playlists, channels: channels)
            guard let running else { return }
            await running.value
            await remove(videos: videos, playlists: playlists, channels: channels)
        }
    }

    private static func remove(videos: [String], playlists: [String], channels: [String]) async {
        do {
            if !videos.isEmpty { try await index.deleteAppEntities(identifiedBy: videos, ofType: VideoEntity.self) }
            if !playlists.isEmpty { try await index.deleteAppEntities(identifiedBy: playlists, ofType: PlaylistEntity.self) }
            if !channels.isEmpty { try await index.deleteAppEntities(identifiedBy: channels, ofType: ChannelEntity.self) }
        } catch {
            Log.intelligence.error("spotlight: \(error.logged, privacy: .public)")
        }
    }

    /// Whether it's empty now (not marked filled until it has been).
    @discardableResult
    private static func empty() async -> Bool {
        UserDefaults.standard.removeObject(forKey: stampKey)
        do {
            try await index.deleteAppEntities(ofType: VideoEntity.self)
            try await index.deleteAppEntities(ofType: PlaylistEntity.self)
            try await index.deleteAppEntities(ofType: ChannelEntity.self)
            return true
        } catch {
            Log.intelligence.error("spotlight: \(error.logged, privacy: .public)")
            return false
        }
    }

    private static func fill() async {
        filling = true
        defer { filling = false }
        // Read on the background worker, not the main thread: it's a few hundred rows.
        let profile = Profiles.currentId
        let library = await LibraryMaintenance.background().findable(profile: profile, videos: videoLimit)
        let playlists = library.playlists.map { PlaylistEntity(id: $0.id, name: $0.name, count: $0.count) }
            + SharedPlaylists.shared.shown.map { PlaylistEntity(id: $0.id, name: $0.name, count: $0.items.count) }
        let channels = library.channels.map { ChannelEntity(id: $0.id, name: $0.name) }
        let videos = library.videos.map { VideoEntity($0) }
        /// Still wanted, and still the same profile's: checked before every step that adds anything.
        func current() -> Bool { !Task.isCancelled && profile == Profiles.currentId }
        do {
            // (What couldn't be cleared isn't added to and called done: tried again next time.)
            guard await empty(), current() else { return }
            try await index.indexAppEntities(playlists)
            guard current() else { return }
            try await index.indexAppEntities(channels)
            guard current() else { return }
            try await index.indexAppEntities(videos)
            guard current() else { return }
            UserDefaults.standard.set("\(profile)|\(Date.now.timeIntervalSince1970)", forKey: stampKey)
        } catch {
            Log.intelligence.error("spotlight: \(error.logged, privacy: .public)")
        }
    }
}

extension LibraryMaintenance {
    /// What goes in Spotlight for a profile: its playlists (with how many videos), its channels, and
    /// its newest watched and saved videos.
    func findable(profile: String, videos limit: Int)
        -> (playlists: [(id: String, name: String, count: Int)], channels: [(id: String, name: String)], videos: [VideoSummary]) {
        let lists = (try? modelContext.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.profileId == profile }))) ?? []
        func count(_ id: String) -> Int {
            (try? modelContext.fetchCount(FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.playlistId == id && $0.profileId == profile }))) ?? 0
        }
        func name(_ list: Playlist) -> String {
            list.playlistId == Playlist.watchLaterId ? "Watch Later" : list.playlistId == Playlist.likedId ? "Liked Videos" : list.name
        }
        let playlists = lists.map { (id: $0.playlistId, name: name($0), count: count($0.playlistId)) }
        let subscriptions = (try? modelContext.fetch(FetchDescriptor<Subscription>(predicate: #Predicate { $0.profileId == profile }))) ?? []
        var watched = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile && $0.title != "" },
                                                   sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        watched.fetchLimit = limit / 2
        var saved = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.profileId == profile && $0.title != "" },
                                                  sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        saved.fetchLimit = limit / 2
        let recent: [VideoSummary] = ((try? modelContext.fetch(watched)) ?? []).filter { !$0.isShort }.map(\.summary)
        let kept: [VideoSummary] = ((try? modelContext.fetch(saved)) ?? []).map(\.summary)
        var seen = Set<String>()
        return (playlists, subscriptions.map { (id: $0.channelId, name: $0.name) }, (recent + kept).filter { seen.insert($0.id).inserted })
    }
}
#endif
