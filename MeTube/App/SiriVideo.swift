// Siri's video domain (iOS, iPadOS and tvOS 27.3): KoTube's videos and channels described in the
// system's own terms, so "play …", "add … to my watch list" and "what is this video" are understood
// without a set phrase. Follows the schemas as Apple documents them in the 27.3 SDK
// (`AppSchema.VideoIntent`, `AppSchema.VideoEntity`, `AppSchema.VideoEnum`).
//
// Two gates, on purpose:
//  - `compiler(>=6.4.4)`: the schemas exist only in the 27.3 SDK, which ships with that compiler. Built
//    with an earlier Xcode this file is empty, and the app is exactly what it was.
//  - `@available(iOS 27.3, tvOS 27.3, *)`: on a device running anything earlier none of this is
//    registered or run. The app's other actions (`Shortcuts.swift`) are untouched, and keep working
//    everywhere.
#if compiler(>=6.4.4) && (os(iOS) || os(tvOS))
import AppIntents
import Foundation
import SwiftData

// MARK: - What a video's pictures are

@available(iOS 27.3, tvOS 27.3, *)
@AppEnum(schema: .video.imageType)
enum SiriVideoImageType: String {
    case standardPoster
    case widePoster
    case hero
    case headshot
    case logo

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .standardPoster: "Standard Poster",
        .widePoster: "Wide Poster",
        .hero: "Hero",
        .headshot: "Headshot",
        .logo: "Logo",
    ]
}

/// A video's thumbnail, or a channel's picture. Its address is its identity.
@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.image)
struct SiriVideoImage {
    static let defaultQuery = ImageQuery()

    let id: String
    var url: URL
    var type: SiriVideoImageType
    var width: Int?
    var height: Int?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Picture", image: .init(url: url)) }

    init?(address: String, type: SiriVideoImageType, width: Int? = nil, height: Int? = nil) {
        guard let url = URL(string: address), url.scheme == "https" else { return nil }
        id = address
        self.url = url
        self.type = type
        self.width = width
        self.height = height
    }

    /// A video's own thumbnail (16:9, the size every video has).
    static func thumbnail(of videoId: String) -> SiriVideoImage? {
        SiriVideoImage(address: thumbnailURL(for: videoId), type: .widePoster, width: 480, height: 360)
    }

    struct ImageQuery: EntityQuery {
        /// The identifier is the address, so a picture is rebuilt from it alone.
        func entities(for identifiers: [SiriVideoImage.ID]) async throws -> [SiriVideoImage] {
            identifiers.compactMap { SiriVideoImage(address: $0, type: $0.contains("/vi/") ? .widePoster : .headshot) }
        }
    }
}

// MARK: - What kind of video

@available(iOS 27.3, tvOS 27.3, *)
@AppEnum(schema: .video.videoContentType)
enum SiriVideoKind: String {
    case shortForm
    case longForm
    case live

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .shortForm: "Short Form",
        .longForm: "Long Form",
        .live: "Live",
    ]
}

// MARK: - Channels

/// A channel you follow, as the system's "content creator".
@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.contentCreator)
struct SiriCreator {
    static let defaultQuery = CreatorQuery()

    let id: String
    var name: String
    var channelName: String?
    var images: [SiriVideoImage]

    var displayRepresentation: DisplayRepresentation {
        // Run-together names ("PixelHarbor") are offered as they're said, too.
        let spoken = name.replacing(/([a-z0-9])([A-Z])/) { "\($0.1) \($0.2)" }
        return spoken == name ? DisplayRepresentation(title: "\(name)") : DisplayRepresentation(title: "\(name)", synonyms: ["\(spoken)"])
    }

    init(id: String, name: String, picture: String? = nil) {
        self.id = id
        self.name = name
        channelName = name
        images = picture.flatMap { SiriVideoImage(address: $0, type: .headshot) }.map { [$0] } ?? []
    }

    struct CreatorQuery: EntityStringQuery {
        @MainActor private func all() -> [SiriCreator] {
            let profile = Profiles.currentId
            let subscriptions = (try? LibraryStore.shared.mainContext.fetch(
                FetchDescriptor<Subscription>(predicate: #Predicate { $0.profileId == profile }, sortBy: [SortDescriptor(\.name)]))) ?? []
            return subscriptions.map { SiriCreator(id: $0.channelId, name: $0.name, picture: $0.avatarURL) }
        }

        @MainActor func entities(for identifiers: [SiriCreator.ID]) async throws -> [SiriCreator] {
            let wanted = Set(identifiers)
            return all().filter { wanted.contains($0.id) }
        }

        @MainActor func entities(matching string: String) async throws -> [SiriCreator] {
            // Heard with spaces, written without (or the other way round): compared with neither.
            let heard = string.filter { !$0.isWhitespace }
            return all().filter { $0.name.localizedStandardContains(string) || $0.name.filter { !$0.isWhitespace }.localizedStandardContains(heard) }
        }

        @MainActor func suggestedEntities() async throws -> [SiriCreator] { Array(all().prefix(30)) }
    }
}

// MARK: - Videos

/// A video KoTube knows: one from your history or playlists, or a recent upload from a channel you follow.
@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.freeformVideo)
struct SiriVideo {
    static let defaultQuery = VideoQuery()

    let id: String
    var title: String
    var creator: SiriCreator?
    var images: [SiriVideoImage]
    var url: URL?
    var collaborators: [SiriCreator]
    var tags: [String]
    var description: String?
    var contentType: SiriVideoKind
    var viewCount: Int?
    var releaseDate: Date?
    var duration: Duration?
    var isExplicitContent: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: creator.map { "\($0.name)" },
                              image: images.first.map { .init(url: $0.url) })
    }

    init(_ video: VideoSummary) {
        id = video.id
        title = video.title
        creator = video.channelId.flatMap { id in video.author.map { SiriCreator(id: id, name: $0) } }
        images = SiriVideoImage.thumbnail(of: video.id).map { [$0] } ?? []
        url = video.watchURL
        collaborators = []
        tags = []
        description = nil
        contentType = video.isShort == true ? .shortForm : .longForm
        viewCount = nil
        releaseDate = video.publishedDate
        duration = video.duration.flatMap(parseDuration).map { .seconds($0) }
        // Not something KoTube is told about a video; never claimed.
        isExplicitContent = false
    }

    var summary: VideoSummary {
        VideoSummary(id: id, title: title, author: creator?.name, channelId: creator?.id, duration: nil, thumbnail: nil, views: nil, published: nil)
    }

    struct VideoQuery: EntityStringQuery {
        @MainActor func entities(for identifiers: [SiriVideo.ID]) async throws -> [SiriVideo] {
            let context = LibraryStore.shared.mainContext
            var found: [String: VideoSummary] = [:]
            for id in identifiers { found[id] = context.knownSummary(for: id) }
            // Not in the library: a recent upload from the feed, perhaps.
            if found.count < identifiers.count {
                for video in await SiriFeed.videos(profile: Profiles.currentId) where found[video.id] == nil && identifiers.contains(video.id) {
                    found[video.id] = video
                }
            }
            return identifiers.compactMap { found[$0].map(SiriVideo.init) }
        }

        /// By title or channel: your library first (what you've watched and saved), then the newest
        /// uploads from the channels you follow.
        @MainActor func entities(matching string: String) async throws -> [SiriVideo] {
            let library = try await VideoEntityQuery().entities(matching: string).map(\.id)
            let context = LibraryStore.shared.mainContext
            var videos = library.compactMap { context.knownSummary(for: $0) }
            let heard = string.filter { !$0.isWhitespace }
            videos += await SiriFeed.videos(profile: Profiles.currentId).filter {
                $0.title.localizedStandardContains(string) || ($0.author ?? "").filter { !$0.isWhitespace }.localizedStandardContains(heard)
            }.prefix(20)
            var seen = Set<String>()
            return videos.filter { seen.insert($0.id).inserted }.prefix(30).map(SiriVideo.init)
        }

        /// Offered before anything is said: what you're part-way through, then Watch Later.
        @MainActor func suggestedEntities() async throws -> [SiriVideo] {
            let context = LibraryStore.shared.mainContext
            let videos = context.inProgressRecords(limit: 8).map(\.summary) + context.items(in: Playlist.watchLaterId).prefix(12).map(\.summary)
            var seen = Set<String>()
            return videos.filter { seen.insert($0.id).inserted }.map(SiriVideo.init)
        }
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

// MARK: - Actions

/// What "play" can be asked for. KoTube has videos, not films or series.
@available(iOS 27.3, tvOS 27.3, *)
@UnionValue
enum SiriVideoContent {
    case freeformVideo(SiriVideo)
}

@available(iOS 27.3, tvOS 27.3, *)
@AppIntent(schema: .video.playContent)
struct SiriPlayContentIntent {
    static let title: LocalizedStringResource = "Play a Video from Your Library or Channels"
    static let description = IntentDescription("Opens a video in KoTube and plays it: one from your history or playlists, or a recent upload from a channel you follow.")
    static let supportedModes: IntentModes = .foreground

    /// Video content to play.
    var content: SiriVideoContent

    @MainActor
    func perform() async throws -> some IntentResult {
        switch content {
        case .freeformVideo(let video):
            DeepLinkRouter.shared.open(.video(id: video.id, title: video.title))
        }
        return .result()
    }
}

/// What can be kept for later: a video, in Watch Later.
@available(iOS 27.3, tvOS 27.3, *)
@UnionValue
enum SiriWatchListContent {
    case freeformVideo(SiriVideo)
}

@available(iOS 27.3, tvOS 27.3, *)
@AppIntent(schema: .video.addToWatchList)
struct SiriAddToWatchLaterIntent {
    static let title: LocalizedStringResource = "Add Video to Watch Later"
    static let description = IntentDescription("Saves a video to Watch Later in KoTube.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    /// Video content to add to WatchList.
    var content: SiriWatchListContent

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        switch content {
        case .freeformVideo(let video):
            let context = LibraryStore.shared.mainContext
            let list = context.watchLater()
            if context.contains(video.id, in: list.playlistId) {
                return .result(dialog: "“\(video.title)” is already in Watch Later.")
            }
            // With everything known about it (its length, its channel) where the library has it.
            context.add(context.knownSummary(for: video.id) ?? video.summary, to: list)
            return .result(dialog: "Added “\(video.title)” to Watch Later.")
        }
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@AppIntent(schema: .video.removeFromWatchList)
struct SiriRemoveFromWatchLaterIntent {
    static let title: LocalizedStringResource = "Remove Video from Watch Later"
    static let description = IntentDescription("Takes a video out of Watch Later in KoTube.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    /// Video content to remove from WatchList.
    var content: SiriWatchListContent

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        switch content {
        case .freeformVideo(let video):
            let context = LibraryStore.shared.mainContext
            guard context.contains(video.id, in: Playlist.watchLaterId) else {
                return .result(dialog: "“\(video.title)” isn’t in Watch Later.")
            }
            context.remove(video.id, from: Playlist.watchLaterId)
            return .result(dialog: "Removed “\(video.title)” from Watch Later.")
        }
    }
}
#endif

// MARK: - Tools for Siri (iOS, iPadOS and macOS 27.3)

// The actions KoTube already has, offered to Siri as tools: it may call one when KoTube is named or in
// front, choosing by each action's title and description. Nothing about the actions changes, and on
// earlier systems they are what they were.
#if compiler(>=6.4.4) && (os(iOS) || os(macOS))
import AppIntents

@available(iOS 27.3, macOS 27.3, *) extension ContinueWatchingIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension PlayWatchLaterIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension PlayLikedIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SearchVideosIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension PlayVideoIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension OpenYouTubeLinkIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SetSleepTimerIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension PlayPlaylistIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension OpenPlaylistIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension OpenChannelIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension OpenRecapIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension WhatIsPlayingIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SaveCurrentVideoIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension LikeCurrentVideoIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension PlayPauseIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SkipIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SetSpeedIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension WatchTimeIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SwitchProfileIntent: ToolIntent {}
#endif
