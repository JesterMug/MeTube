// Siri's audio domain (iOS, iPadOS and macOS 27): KoTube's songs and playlists described in the
// system's own terms, so "play …", "add this to my … playlist" and "like this song" are understood
// without a set phrase. It ships to everyone, and it is the Mac's only spoken way to play something
// (the video domain isn't offered there).
//
// A song here is a video KoTube knows to be music. It plays as sound alone. Anything else that was
// asked for plays as the video it is.
#if os(iOS) || os(macOS)
import AppIntents
import Foundation
import MediaIntents
import SwiftData

// MARK: - Artists and albums

/// Whose song it is: the channel it's on.
@AppEntity(schema: .audio.artist)
struct SiriArtist {
    static let defaultQuery = ArtistQuery()

    let id: String
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    struct ArtistQuery: EntityQuery {
        /// A channel you follow, or the name alone (`name:` and the name) for one you don't.
        @MainActor func entities(for identifiers: [SiriArtist.ID]) async throws -> [SiriArtist] {
            let followed = Dictionary(SiriSearch.channels().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            return identifiers.compactMap { id in
                if let name = followed[id] { return SiriArtist(id: id, name: name) }
                return id.hasPrefix("name:") ? SiriArtist(id: id, name: String(id.dropFirst(5))) : nil
            }
        }
    }
}

/// KoTube keeps no albums. The song schema names this type, so it exists, and nothing is ever one.
@AppEntity(schema: .audio.album)
struct SiriAlbum {
    static let defaultQuery = AlbumQuery()

    let id: String
    var title: String
    var artistName: String
    var artists: [SiriArtist]
    var universalProductCode: String?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }

    struct AlbumQuery: EntityQuery {
        func entities(for identifiers: [SiriAlbum.ID]) async throws -> [SiriAlbum] { [] }
    }
}

// MARK: - Songs

@AppEntity(schema: .audio.song)
struct SiriSong {
    static let defaultQuery = SongQuery()

    let id: String
    var title: String
    var artistName: String
    var composerName: String?
    var albumTitle: String?
    var artists: [SiriArtist]
    var album: SiriAlbum?
    var composers: [SiriArtist]
    var internationalStandardRecordingCode: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: artistName.isEmpty ? nil : "\(artistName)",
                              image: URL(string: thumbnailURL(for: id)).map { .init(url: $0) })
    }

    init(_ video: VideoSummary) {
        id = video.id
        // (A link KoTube hasn't opened yet has no title of its own.)
        title = video.title.isEmpty ? "YouTube video" : video.title
        artistName = video.author ?? ""
        composerName = nil
        albumTitle = nil
        album = nil
        internationalStandardRecordingCode = nil
        artists = video.author.map { [SiriArtist(id: video.channelId ?? "name:\($0)", name: $0)] } ?? []
        composers = []
    }

    struct SongQuery: EntityStringQuery {
        @MainActor func entities(for identifiers: [SiriSong.ID]) async throws -> [SiriSong] {
            var found: [SiriSong] = []
            for id in identifiers { if let video = await SiriSearch.video(id) { found.append(SiriSong(video)) } }
            return found
        }

        /// Music from your library by title or channel. YouTube isn't asked while a name is being typed.
        @MainActor func entities(matching string: String) async throws -> [SiriSong] {
            await SiriSearch.songs(among: SiriSearch.library(matching: string)).prefix(30).map(SiriSong.init)
        }

        @MainActor func suggestedEntities() async throws -> [SiriSong] { await SiriAudioSearch.recentSongs().map(SiriSong.init) }
    }
}

// MARK: - Playlists

/// Whose playlist it is. KoTube's are all yours, so only a name is ever given.
@UnionValue
enum SiriPlaylistOwner {
    case name(String)
}

@AppEntity(schema: .audio.playlist)
struct SiriPlaylist {
    static let defaultQuery = PlaylistQuery()

    let id: String
    var title: String
    var owner: SiriPlaylistOwner?
    var createdByMe: Bool?
    var curatedForMe: Bool?
    /// How many videos are in it (not part of the schema: for the line under its name).
    let count: Int

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(videoCount(count))") }

    init(_ list: PlaylistEntity) {
        id = list.id
        count = list.count
        title = list.name
        owner = nil
        createdByMe = true
        curatedForMe = false
    }

    /// Shared with other people: the system can ask before a change that they would see.
    var ownership: EntityOwnership { id.hasPrefix(SharedPlaylist.idPrefix) ? .shared : [] }

    struct PlaylistQuery: EntityStringQuery {
        @MainActor func entities(for identifiers: [SiriPlaylist.ID]) async throws -> [SiriPlaylist] {
            try await PlaylistEntityQuery().entities(for: identifiers).map(SiriPlaylist.init)
        }

        @MainActor func entities(matching string: String) async throws -> [SiriPlaylist] { try await SiriAudioSearch.playlists(matching: string) }

        @MainActor func suggestedEntities() async throws -> [SiriPlaylist] {
            try await PlaylistEntityQuery().suggestedEntities().map(SiriPlaylist.init)
        }
    }
}

extension SiriPlaylist: OwnershipProvidingEntity {}

// MARK: - Finding

/// What "play" can be asked for.
@UnionValue
enum SiriAudioItem {
    case song(SiriSong)
    case playlist(SiriPlaylist)
}

enum SiriAudioSearch {
    /// Your playlists by name. `exact`: the name is what was said, with or without its spaces and with
    /// or without "my … playlist" around it. `partial`: the name only has it in it.
    @MainActor static func playlistsNamed(_ words: String) async throws -> (exact: [SiriPlaylist], partial: [SiriPlaylist], saidPlaylist: Bool) {
        let whole = SiriSearch.squeezed(words)
        let stripped = SiriSearch.squeezed(words.replacing(/(?i)\b(my|the|playlist|play|shuffle)\b/, with: ""))
        let saidPlaylist = words.localizedCaseInsensitiveContains("playlist")
        guard !whole.isEmpty else { return ([], [], saidPlaylist) }
        let all = try await PlaylistEntityQuery().suggestedEntities()
        // A playlist really called "The Playlist" or "Shuffle" is found by its whole name.
        let exact = all.filter { let name = SiriSearch.squeezed($0.name); return name == whole || (!stripped.isEmpty && name == stripped) }
        let heard = stripped.isEmpty ? whole : stripped
        let partial = all.filter { list in SiriSearch.squeezed(list.name).contains(heard) && !exact.contains { $0.id == list.id } }
        return (exact.map(SiriPlaylist.init), partial.map(SiriPlaylist.init), saidPlaylist)
    }

    /// For choosing one by typing: the one that is the name, then those with it in them.
    @MainActor static func playlists(matching words: String) async throws -> [SiriPlaylist] {
        let found = try await playlistsNamed(words)
        return found.exact + found.partial
    }

    /// The music you played most recently.
    @MainActor static func recentSongs(limit: Int = 20) async -> [VideoSummary] {
        let videos = await LibraryMaintenance.background().recentlyPlayed(profile: Profiles.currentId, limit: 300)
        return Array(await SiriSearch.songs(among: videos).prefix(limit))
    }

    /// What fits a spoken request: a playlist of exactly that name, then music from your library, then
    /// anything else of yours it names, and YouTube when your library has nothing. A playlist that only
    /// has the words in its name is offered when a playlist was asked for ("play later" is a song, not
    /// Watch Later).
    @MainActor static func items(for search: AudioSearch, online: Bool = SiriSearch.mayAskYouTube) async throws -> [SiriAudioItem] {
        switch search.criteria {
        case .searchQuery(let words):
            let lists = try await playlistsNamed(words)
            let named = lists.exact + (lists.saidPlaylist ? lists.partial : [])
            // ("Play some music": songs, never the lecture that was left part way.)
            if named.isEmpty, SiriSearch.request(words, channels: SiriSearch.channels()) == .continuing {
                return await recentSongs().map { .song(SiriSong($0)) }
            }
            let found = await SiriSearch.videos(matching: words, online: online && named.isEmpty)
            let songs = await SiriSearch.songs(among: found)
            let videos = songs + found.filter { video in !songs.contains { $0.id == video.id } }
            return named.map(SiriAudioItem.playlist) + videos.prefix(20).map { .song(SiriSong($0)) }
        case .unspecified:
            return await recentSongs().map { .song(SiriSong($0)) }
        case .url(let links):
            return await SiriSearch.videos(at: links).map { .song(SiriSong($0)) }
        @unknown default:
            return []
        }
    }
}

/// How Siri finds something to play: it hands over what was asked for, and gets back what fits.
struct SiriAudioQuery: IntentValueQuery {
    @MainActor func values(for search: AudioSearch) async throws -> [SiriAudioItem] { try await SiriAudioSearch.items(for: search) }
}

// MARK: - Actions

@AppEnum(schema: .audio.playbackAttributes)
enum SiriPlaybackAttribute: String {
    case shuffle
    case `repeat`

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.shuffle: "Shuffle", .repeat: "Repeat"]
}

@AppEnum(schema: .audio.queueInsertionLocation)
enum SiriQueueLocation: String {
    case next
    case tail

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.next: "Play Next", .tail: "Play Last"]
}

/// KoTube prepares nothing ahead of a request. The play schema names this type, so it exists.
@AppEntity(schema: .audio.warmupAudioQueueResult)
struct SiriWarmQueue: TransientAppEntity {
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Queue") }

    init() {}
}

@AppIntent(schema: .audio.playAudio)
struct SiriPlayAudioIntent {
    static let title: LocalizedStringResource = "Play Music or a Playlist"
    static let description = IntentDescription("Plays a song or one of your playlists in KoTube. A song plays as sound alone.")
    static let supportedModes: IntentModes = .foreground

    /// The item to play, such as a song, album, playlist, or podcast episode.
    var audioEntity: SiriAudioItem

    /// Attributes that define how the item plays, such as shuffle or repeat mode.
    var playbackAttributes: Set<SiriPlaybackAttribute>

    /// Optional pre loaded and warmed up queue.
    var warmupAudioQueueResult: SiriWarmQueue?

    /// The position in the playback queue to play the item, such as play next or add to the end of the queue.
    var queueLocation: SiriQueueLocation?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        switch audioEntity {
        case .playlist(let list):
            guard list.count > 0 else { return .result(dialog: "“\(list.title)” is empty.") }
            DeepLinkRouter.shared.open(.playlist(id: list.id, shuffled: playbackAttributes.contains(.shuffle)))
            // (As asked this time: repeat left on from another list doesn't carry over.)
            PlayQueue.shared.repeatsList = playbackAttributes.contains(.repeat)
            return .result(dialog: playbackAttributes.contains(.shuffle) ? "Shuffling “\(list.title)”." : "Playing “\(list.title)”.")
        case .song(let song):
            let known = await SiriSearch.video(song.id)
            let video = known
                ?? VideoSummary(id: song.id, title: song.title, author: song.artistName.isEmpty ? nil : song.artistName, channelId: nil,
                                duration: nil, thumbnail: thumbnailURL(for: song.id), views: nil, published: nil)
            // Asked to come after what's playing: queued, and what's playing carries on.
            if let queueLocation, NowPlaying.shared.playing != nil {
                switch queueLocation {
                case .next:
                    guard NowPlaying.shared.playing?.videoId != video.id else { return .result(dialog: "“\(song.title)” is playing now.") }
                    PlayQueue.shared.playNext(video)
                    return .result(dialog: "“\(song.title)” plays next.")
                case .tail:
                    guard NowPlaying.shared.playing?.videoId != video.id else { return .result(dialog: "“\(song.title)” is playing now.") }
                    guard !PlayQueue.shared.contains(video.id) else { return .result(dialog: "“\(song.title)” is already in the queue.") }
                    PlayQueue.shared.add(video)
                    return .result(dialog: "Added “\(song.title)” to the queue.")
                }
            }
            // Music is listened to: it opens as sound alone. Anything else opens as the video it is.
            let isMusic = await !SiriSearch.songs(among: [video]).isEmpty
            if let playing = NowPlaying.shared.playing, playing.videoId == video.id {
                // Already on: it carries on, as sound alone if it's music and can be.
                if isMusic { (playing as? PlaybackSession)?.setAudioOnly(true) }
                playing.resume()
                return .result(dialog: "“\(song.title)” is playing.")
            }
            if isMusic { AudioOnlyCarry.shared.ask(for: video.id) }
            DeepLinkRouter.shared.open(.video(id: video.id, title: known?.title))
            return .result(dialog: "Playing “\(song.title)”.")
        }
    }
}

@AppIntent(schema: .audio.addToPlaylist)
struct SiriAddToPlaylistIntent {
    static let title: LocalizedStringResource = "Add to a Playlist"
    static let description = IntentDescription("Adds a song to one of your playlists in KoTube.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    /// The item to add to the playlist, such as a song or album.
    var audioEntity: SiriAudioItem

    /// The target playlist.
    var playlist: SiriPlaylist

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = LibraryStore.shared.mainContext
        switch audioEntity {
        case .song(let song):
            guard let video = await SiriSearch.video(song.id) else { return .result(dialog: "KoTube couldn’t find “\(song.title)”.") }
            switch LibraryActions.add(video, toList: playlist.id, in: context) {
            case .done: return .result(dialog: "Added “\(song.title)” to “\(playlist.title)”.")
            case .alreadySo: return .result(dialog: "“\(song.title)” is already in “\(playlist.title)”.")
            case .gone: return .result(dialog: "That playlist isn’t in KoTube any more.")
            case .notAllowed: return .result(dialog: "You can look at that shared playlist, but not change it.")
            }
        case .playlist(let list):
            // A whole playlist into another: your own playlists only, and saved once.
            guard list.id != playlist.id else { return .result(dialog: "That’s the same playlist.") }
            guard !playlist.id.hasPrefix(SharedPlaylist.idPrefix) else {
                return .result(dialog: "KoTube adds videos to a shared playlist one at a time.")
            }
            guard let target = LibraryActions.playlist(playlist.id, in: context) else { return .result(dialog: "That playlist isn’t in KoTube any more.") }
            let videos = context.playable(list.id).videos
            guard !videos.isEmpty else { return .result(dialog: "“\(list.title)” is empty.") }
            let added = LibraryActions.add(all: videos, to: target, in: context)
            return .result(dialog: added == 0 ? "They’re already in “\(playlist.title)”." : "Added \(videoCount(added)) to “\(playlist.title)”.")
        }
    }
}

@AppEnum(schema: .audio.affinityState)
enum SiriAffinity: String {
    case like
    case dislike
    case unset

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.like: "Like", .dislike: "Dislike", .unset: "Unset"]
}

@AppIntent(schema: .audio.updateAudioAffinity)
struct SiriLikeAudioIntent {
    static let title: LocalizedStringResource = "Like or Unlike a Song"
    static let description = IntentDescription("Adds a song to your Liked Videos in KoTube, or takes it out.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    /// The affinity state to set.
    var affinityState: SiriAffinity

    /// The audio item whose affinity state will be updated.
    var target: SiriAudioItem

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard case .song(let song) = target else { return .result(dialog: "KoTube keeps likes for videos, not for playlists.") }
        guard let video = await SiriSearch.video(song.id) else { return .result(dialog: "KoTube couldn’t find “\(song.title)”.") }
        let context = LibraryStore.shared.mainContext
        // KoTube has liked and not liked. A dislike takes the like away, and is kept nowhere.
        let liked = LibraryActions.setLiked(affinityState == .like, video, in: context)
        return .result(dialog: liked ? "Liked “\(song.title)”." : "“\(song.title)” isn’t in your Liked Videos.")
    }
}
#endif
