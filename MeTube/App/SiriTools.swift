// KoTube's custom Siri actions (iOS, iPadOS and macOS). Each is an ordinary action first: it shows in
// the Shortcuts app and Spotlight on every system. On 27.3 they are also offered to Siri as tools
// (see the list at the end), where Siri picks one by its title and description and fills in its
// values from each one's description. So those are written for someone who has never seen KoTube.
//
// Left out on purpose: deleting a playlist, clearing history, deleting downloads in bulk and resetting
// a profile. A misheard request could cost too much.
#if os(iOS) || os(macOS)
import AppIntents
import Foundation
import SwiftData

enum SiriActionError: Error, CustomLocalizedStringResourceConvertible {
    case videoGone
    case playlistGone
    case channelUnknown
    case noChapters
    case chapterNotFound
    case notInThisPlayer(String)
    case groupGone
    case cannotEdit

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .videoGone: "KoTube couldn’t find that video."
        case .playlistGone: "That playlist isn’t in KoTube any more."
        case .channelUnknown: "KoTube doesn’t know which channel this video is from yet."
        case .noChapters: "This video has no chapters."
        case .chapterNotFound: "This video has no chapter like that."
        case .notInThisPlayer(let what): "\(what) can’t be changed while this video plays in YouTube’s player."
        case .groupGone: "That group isn’t in KoTube any more."
        case .cannotEdit: "You can look at that shared playlist, but not change it."
        }
    }
}

/// The video an action is about: the one named, or the one playing when none was.
@MainActor private func subject(_ named: VideoEntity?) async throws -> VideoSummary {
    guard let named else { return try playingVideo().summary }
    guard let video = await SiriSearch.video(named.id) else { throw SiriActionError.videoGone }
    return video
}

// MARK: - Find

struct FindVideosIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Videos in My Library"
    static let description = IntentDescription("Looks through what you have watched and saved in KoTube and returns the videos that fit. It can find by words in the title, by channel, by when you watched (today, yesterday, this week, this month) and by where it is kept (history, Watch Later, Liked Videos, playlists). It does not search YouTube.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Request", description: "What to find, in plain words. For example “cooking videos I watched last week”, “what I watched yesterday” or “unfinished videos from Pixel Harbor”.",
               requestValueDialog: "What are you looking for?")
    var request: String

    static var parameterSummary: some ParameterSummary { Summary("Find \(\.$request) in my library") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<[VideoEntity]> {
        // The best twelve: what's returned is what's counted.
        let matches = Array(await LibrarySearch.search(request).matches.prefix(12))
        let videos = matches.map { VideoEntity($0.video) }
        guard let first = matches.first else { return .result(value: [], dialog: "Nothing in your library fits that.") }
        let dialog: IntentDialog = matches.count == 1 ? "One video: “\(first.video.title)”, in \(first.place)."
            : "\(matches.count) videos. The first is “\(first.video.title)”, in \(first.place)."
        return .result(value: videos, dialog: dialog)
    }
}

// MARK: - Play

struct PlayNewestFromChannelIntent: AppIntent {
    static let title: LocalizedStringResource = "Play the Newest Video from a Channel"
    static let description = IntentDescription("Plays the most recent upload from one of the channels you follow in KoTube.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Channel", description: "One of the channels you follow.") var channel: ChannelEntity

    static var parameterSummary: some ParameterSummary { Summary("Play the newest video from \(\.$channel)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let newest = await SiriSearch.newest(from: channel.id).first else {
            return .result(dialog: "KoTube has no recent videos from \(channel.name).")
        }
        DeepLinkRouter.shared.open(.video(id: newest.id, title: newest.title))
        return .result(dialog: "Playing “\(newest.title)”.")
    }
}

struct PlayNextIntent: AppIntent {
    static let title: LocalizedStringResource = "Play a Video Next"
    static let description = IntentDescription("Puts a video at the front of KoTube’s queue, so it plays straight after the one playing now.")

    @Parameter(title: "Video", description: "A video from your history or playlists.") var video: VideoEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$video) next") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let video = try await subject(video)
        guard let playing = NowPlaying.shared.playing else { throw ShortcutError.nothingPlaying }
        guard playing.videoId != video.id else { return .result(dialog: "“\(video.title)” is playing now.") }
        PlayQueue.shared.playNext(video)
        return .result(dialog: "“\(video.title)” plays next.")
    }
}

struct AddToQueueIntent: AppIntent {
    static let title: LocalizedStringResource = "Add a Video to the Queue"
    static let description = IntentDescription("Puts a video at the end of KoTube’s queue, to play after everything already waiting.")

    @Parameter(title: "Video", description: "A video from your history or playlists.") var video: VideoEntity

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$video) to the queue") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let video = try await subject(video)
        guard let playing = NowPlaying.shared.playing else { throw ShortcutError.nothingPlaying }
        guard playing.videoId != video.id else { return .result(dialog: "“\(video.title)” is playing now.") }
        guard !PlayQueue.shared.contains(video.id) else { return .result(dialog: "“\(video.title)” is already in the queue.") }
        PlayQueue.shared.add(video)
        return .result(dialog: "Added “\(video.title)” to the queue.")
    }
}

// MARK: - Control

struct GoToTimeIntent: AppIntent {
    static let title: LocalizedStringResource = "Go to a Time in the Video"
    static let description = IntentDescription("Moves the video playing in KoTube to a moment counted from its start.")

    @Parameter(title: "Seconds from the Start", description: "The moment to go to, in seconds from the start of the video. For 2 minutes 30 seconds, use 150.",
               inclusiveRange: (0, 86_400))
    var seconds: Int

    static var parameterSummary: some ParameterSummary { Summary("Go to \(\.$seconds) seconds") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let player = try playingVideo().player
        // Not past the end: the last few seconds, so it doesn't finish at once.
        let moment = min(Double(seconds), max(0, (player.duration ?? .infinity) - 3))
        player.move(to: moment)
        return .result(dialog: "At \(formatDuration(Int(moment))).")
    }
}

/// Which chapter was meant by what was said.
enum SiriChapters {
    private static let nextWords = ["next", "next chapter", "the next chapter", "skip chapter"]
    private static let previousWords = ["previous", "previous chapter", "the previous chapter", "back a chapter"]
    private static let firstWords = ["first", "first chapter", "the first chapter", "start"]
    private static let lastWords = ["last", "last chapter", "the last chapter", "final chapter", "the final chapter"]

    static func find(_ asked: String, in chapters: [Chapter], at position: Double) -> Chapter? {
        guard !chapters.isEmpty else { return nil }
        let words = asked.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let now = chapters.lastIndex { $0.start <= position + 0.5 } ?? 0
        if nextWords.contains(words) { return now + 1 < chapters.count ? chapters[now + 1] : nil }
        if previousWords.contains(words) { return now > 0 ? chapters[now - 1] : chapters[0] }
        if firstWords.contains(words) { return chapters[0] }
        if lastWords.contains(words) { return chapters[chapters.count - 1] }
        let heard = SiriSearch.squeezed(words)
        guard !heard.isEmpty else { return nil }
        // A title that is exactly what was said comes before a number ("10" can be a chapter's name).
        if let titled = chapters.first(where: { SiriSearch.squeezed($0.title) == heard }) { return titled }
        // "3", "chapter 3": counted from one.
        if let number = Int(words.replacing("chapter", with: "").trimmingCharacters(in: .whitespaces)), (1...chapters.count).contains(number) {
            return chapters[number - 1]
        }
        return titled(asked, in: chapters).first
    }

    /// The chapters with what was said in their titles. More than one: which is worth asking.
    static func titled(_ asked: String, in chapters: [Chapter]) -> [Chapter] {
        let heard = SiriSearch.squeezed(asked.lowercased())
        guard !heard.isEmpty else { return [] }
        return chapters.filter { SiriSearch.squeezed($0.title).contains(heard) }
    }

    /// True when the words name one chapter outright: "next", a number, or a whole title.
    static func isExact(_ asked: String, in chapters: [Chapter]) -> Bool {
        let words = asked.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if (nextWords + previousWords + firstWords + lastWords).contains(words) { return true }
        if Int(words.replacing("chapter", with: "").trimmingCharacters(in: .whitespaces)) != nil { return true }
        let heard = SiriSearch.squeezed(words)
        return chapters.contains { SiriSearch.squeezed($0.title) == heard }
    }
}

struct GoToChapterIntent: AppIntent {
    static let title: LocalizedStringResource = "Go to a Chapter"
    static let description = IntentDescription("Moves the video playing in KoTube to one of its chapters.")

    @Parameter(title: "Chapter", description: "Which chapter: “next”, “previous”, its number counted from 1, or words from its title.",
               requestValueDialog: "Which chapter?")
    var chapter: String

    static var parameterSummary: some ParameterSummary { Summary("Go to chapter \(\.$chapter)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let player = try playingVideo().player
        let chapters = (player as? PlaybackSession)?.chapters ?? []
        guard !chapters.isEmpty else { throw SiriActionError.noChapters }
        guard var found = SiriChapters.find(chapter, in: chapters, at: player.currentPosition) else { throw SiriActionError.chapterNotFound }
        // A few chapters have those words in their titles: asked which, not guessed.
        let several = SiriChapters.isExact(chapter, in: chapters) ? [] : SiriChapters.titled(chapter, in: chapters)
        if SiriContext.talksToSystem, (2...4).contains(several.count) {
            let options = several.map { IntentChoiceOption(title: "\($0.title)") }
            let chosen = try await requestChoice(between: options + [.cancel], dialog: "Which chapter?")
            if let place = options.firstIndex(of: chosen) { found = several[place] }
        }
        player.move(to: found.start)
        return .result(dialog: "“\(found.title)”.")
    }
}

struct SetCaptionsIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Captions On or Off"
    static let description = IntentDescription("Shows or hides captions on the video playing in KoTube.")

    @Parameter(title: "Captions", description: "True to show captions, false to hide them.", default: true) var isOn: Bool

    static var parameterSummary: some ParameterSummary { Summary("Turn captions \(\.$isOn)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let session = try playingVideo().player as? PlaybackSession else { throw SiriActionError.notInThisPlayer("Captions") }
        guard isOn else {
            session.selectCaption(nil)
            return .result(dialog: "Captions are off.")
        }
        if session.selectedCaption == nil { session.toggleCaptions() }
        return .result(dialog: session.selectedCaption == nil ? "This video has no captions." : "Captions are on.")
    }
}

struct SetAudioOnlyIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Audio Only On or Off"
    static let description = IntentDescription("Plays just the sound of the video in KoTube, which uses less data, or brings its picture back.")

    @Parameter(title: "Audio Only", description: "True for sound alone, false for the picture as well.", default: true) var isOn: Bool

    static var parameterSummary: some ParameterSummary { Summary("Turn Audio Only \(\.$isOn)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let session = try playingVideo().player as? PlaybackSession else { throw SiriActionError.notInThisPlayer("Audio Only") }
        session.setAudioOnly(isOn)
        guard session.isAudioOnly == isOn else { return .result(dialog: "Audio Only isn’t available for this video.") }
        return .result(dialog: isOn ? "Playing the sound alone." : "The picture is back.")
    }
}

struct StopAtEndOfVideoIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop When This Video Ends"
    static let description = IntentDescription("Sets KoTube’s sleep timer to stop playing when the current video finishes, so nothing plays after it.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        _ = try playingVideo()
        SleepTimer.shared.set(.endOfVideo)
        return .result(dialog: "KoTube will stop when this video ends.")
    }
}

struct CancelSleepTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Cancel the Sleep Timer"
    static let description = IntentDescription("Turns off KoTube’s sleep timer, so playing carries on.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard SleepTimer.shared.isActive else { return .result(dialog: "No sleep timer is set.") }
        SleepTimer.shared.set(.off)
        return .result(dialog: "The sleep timer is off.")
    }
}

// MARK: - Keep

struct AddVideoToPlaylistIntent: AppIntent, UndoableIntent {
    static let title: LocalizedStringResource = "Add a Video to a Playlist"
    static let description = IntentDescription("Adds a video to one of your playlists in KoTube. Watch Later and Liked Videos are playlists too.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Video", description: "The video to add. Leave empty for the video that is playing now.") var video: VideoEntity?
    @Parameter(title: "Playlist", description: "The playlist to add it to, such as Watch Later.") var playlist: PlaylistEntity

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$video) to \(\.$playlist)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let video = try await subject(video)
        let context = LibraryStore.shared.mainContext
        switch LibraryActions.add(video, toList: playlist.id, in: context) {
        case .done:
            let list = playlist.id
            SiriUndo.shared.register(with: undoManager, named: "Add to \(playlist.name)") {
                _ = LibraryActions.remove(video.id, fromList: list, in: LibraryStore.shared.mainContext)
            }
            return .result(dialog: "Added “\(video.title)” to \(playlist.name).")
        case .alreadySo: return .result(dialog: "“\(video.title)” is already in \(playlist.name).")
        case .gone: throw SiriActionError.playlistGone
        case .notAllowed: throw SiriActionError.cannotEdit
        }
    }
}

struct RemoveVideoFromPlaylistIntent: AppIntent, UndoableIntent {
    static let title: LocalizedStringResource = "Remove a Video from a Playlist"
    static let description = IntentDescription("Takes a video out of one of your playlists in KoTube. The video itself and your history are not touched.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Video", description: "The video to take out. Leave empty for the video that is playing now.") var video: VideoEntity?
    @Parameter(title: "Playlist", description: "The playlist to take it out of, such as Watch Later.") var playlist: PlaylistEntity

    static var parameterSummary: some ParameterSummary { Summary("Remove \(\.$video) from \(\.$playlist)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let video = try await subject(video)
        let context = LibraryStore.shared.mainContext
        let place = LibraryActions.whenAdded(video.id, toList: playlist.id, in: context)
        switch LibraryActions.remove(video.id, fromList: playlist.id, in: context) {
        case .done:
            let list = playlist.id
            SiriUndo.shared.register(with: undoManager, named: "Remove from \(playlist.name)") {
                LibraryActions.putBack(video, inList: list, addedAt: place, in: LibraryStore.shared.mainContext)
            }
            return .result(dialog: "Removed “\(video.title)” from \(playlist.name).")
        case .alreadySo: return .result(dialog: "“\(video.title)” isn’t in \(playlist.name).")
        case .gone: throw SiriActionError.playlistGone
        case .notAllowed: throw SiriActionError.cannotEdit
        }
    }
}

struct CreatePlaylistIntent: AppIntent, UndoableIntent {
    static let title: LocalizedStringResource = "Make a New Playlist"
    static let description = IntentDescription("Makes a new, empty playlist in KoTube and returns it, ready to have videos added.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Name", description: "What to call the playlist.", requestValueDialog: "What should it be called?") var name: String

    static var parameterSummary: some ParameterSummary { Summary("Make a playlist called \(\.$name)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<PlaylistEntity?> {
        let context = LibraryStore.shared.mainContext
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return .result(value: nil, dialog: "A playlist needs a name.") }
        var made = LibraryActions.makePlaylist(named: wanted, in: context)
        if made == nil {
            // The name is taken. Asked what to do: use the one there is, or make another beside it.
            guard SiriContext.talksToSystem, let spare = LibraryActions.spareName(for: wanted, in: context) else {
                return .result(value: nil, dialog: "You already have a playlist called \(wanted).")
            }
            let existing = try await PlaylistEntityQuery().suggestedEntities().first { $0.name.compare(wanted, options: .caseInsensitive) == .orderedSame }
            let use = IntentChoiceOption(title: "Use \(existing?.name ?? wanted)")
            let another = IntentChoiceOption(title: "Make \(spare)")
            let chosen = try await requestChoice(between: [use, another, .cancel], dialog: "You already have a playlist called \(wanted).")
            if chosen == use {
                guard let existing else { return .result(value: nil, dialog: "You already have a playlist called \(wanted).") }
                return .result(value: existing, dialog: "Using \(existing.name).")
            }
            made = LibraryActions.makePlaylist(named: spare, in: context)
        }
        guard let list = made else { return .result(value: nil, dialog: "You already have a playlist called \(wanted).") }
        KoTubeShortcuts.namesMayHaveChanged()
        let newId = list.playlistId
        SiriUndo.shared.register(with: undoManager, named: "Make \(list.name)") {
            // Only while it's still empty: nothing added since is thrown away.
            let context = LibraryStore.shared.mainContext
            guard let list = context.playlist(newId), context.items(in: newId).isEmpty else { return }
            context.deletePlaylist(list)
            KoTubeShortcuts.namesMayHaveChanged()
        }
        return .result(value: PlaylistEntity(id: list.playlistId, name: list.name, count: 0), dialog: "Made the playlist \(list.name).")
    }
}

struct SetLikedIntent: AppIntent, UndoableIntent {
    static let title: LocalizedStringResource = "Like or Unlike a Video"
    static let description = IntentDescription("Adds a video to your Liked Videos in KoTube, or takes it out.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Video", description: "The video to like or unlike. Leave empty for the video that is playing now.") var video: VideoEntity?
    @Parameter(title: "Liked", description: "True to like it, false to take the like away.", default: true) var isLiked: Bool

    static var parameterSummary: some ParameterSummary { Summary("Set \(\.$video) liked to \(\.$isLiked)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let video = try await subject(video)
        let context = LibraryStore.shared.mainContext
        let was = context.isLiked(video.id)
        let place = LibraryActions.whenAdded(video.id, toList: Playlist.likedId, in: context)
        LibraryActions.setLiked(isLiked, video, in: context)
        if was != isLiked {
            SiriUndo.shared.register(with: undoManager, named: isLiked ? "Like" : "Unlike") {
                let context = LibraryStore.shared.mainContext
                // Liked again where it was among your Liked Videos.
                if was { LibraryActions.putBack(video, inList: Playlist.likedId, addedAt: place, in: context) }
                else { LibraryActions.setLiked(false, video, in: context) }
            }
        }
        return .result(dialog: isLiked ? "Liked “\(video.title)”." : "“\(video.title)” is no longer liked.")
    }
}

struct DownloadVideoIntent: AppIntent {
    static let title: LocalizedStringResource = "Download a Video"
    static let description = IntentDescription("Downloads a video in KoTube to watch without a connection. It shows on the Downloads page.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Video", description: "The video to download. Leave empty for the video that is playing now.") var video: VideoEntity?

    static var parameterSummary: some ParameterSummary { Summary("Download \(\.$video)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let video = try await subject(video)
        let downloads = DownloadManager.shared
        if let existing = downloads.item(video.id), existing.state != .failed, existing.state != .paused {
            return .result(dialog: existing.state == .finished ? "“\(video.title)” is already downloaded." : "“\(video.title)” is already downloading.")
        }
        guard Connection.isUp else { return .result(dialog: "There’s no connection to download with.") }
        downloads.download(video, height: SiriDownloads.height)
        // Until the system has the download (it carries on by itself from there, even with KoTube
        // closed): returned sooner, from Siri with KoTube in the background, KoTube could be put to sleep
        // while it was still getting ready, and the download would never begin.
        let began = ContinuousClock.now
        while ContinuousClock.now - began < .seconds(25) {
            let state = downloads.item(video.id)?.state
            if state != .queued && state != .preparing { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if downloads.item(video.id)?.state == .failed { return .result(dialog: "“\(video.title)” couldn’t be downloaded.") }
        return .result(dialog: "Downloading “\(video.title)”.")
    }
}

enum SiriDownloads {
    /// The picture size asked for when none is chosen: 720p, the size the page plays at.
    static let height = 720
}

// MARK: - Channels

struct SubscribeToPlayingChannelIntent: AppIntent, UndoableIntent {
    static let title: LocalizedStringResource = "Subscribe to This Channel"
    static let description = IntentDescription("Follows the channel of the video playing in KoTube, so its new videos show on Home.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let video = try playingVideo().summary
        guard let channelId = video.channelId, let name = video.author, !name.isEmpty else { throw SiriActionError.channelUnknown }
        let changed = LibraryActions.setSubscribed(true, channelId: channelId, name: name, in: LibraryStore.shared.mainContext)
        if changed {
            KoTubeShortcuts.namesMayHaveChanged()
            SiriUndo.shared.register(with: undoManager, named: "Subscribe to \(name)") {
                LibraryActions.setSubscribed(false, channelId: channelId, name: name, in: LibraryStore.shared.mainContext)
            }
        }
        return .result(dialog: changed ? "Subscribed to \(name)." : "You already follow \(name).")
    }
}

struct UnsubscribeIntent: AppIntent, UndoableIntent {
    static let title: LocalizedStringResource = "Unsubscribe from a Channel"
    static let description = IntentDescription("Stops following a channel in KoTube. It asks first. Your history and playlists keep its videos.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Channel", description: "One of the channels you follow.") var channel: ChannelEntity

    static var parameterSummary: some ParameterSummary { Summary("Unsubscribe from \(\.$channel)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = LibraryStore.shared.mainContext
        guard LibraryActions.isSubscribed(to: channel.id, in: context) else { return .result(dialog: "You don’t follow \(channel.name).") }
        try await requestConfirmation(dialog: "Unsubscribe from \(channel.name)?")
        let before = LibraryActions.subscription(to: channel.id, in: context)
        let (id, name, avatar, since, origin) = (channel.id, before?.name ?? channel.name, before?.avatarURL, before?.subscribedAt, before?.origin)
        LibraryActions.setSubscribed(false, channelId: channel.id, name: channel.name, in: context)
        KoTubeShortcuts.namesMayHaveChanged()
        SiriUndo.shared.register(with: undoManager, named: "Unsubscribe from \(name)") {
            LibraryActions.followAgain(channelId: id, name: name, avatarURL: avatar, since: since, origin: origin, in: LibraryStore.shared.mainContext)
            KoTubeShortcuts.namesMayHaveChanged()
        }
        return .result(dialog: "Unsubscribed from \(channel.name).")
    }
}

struct SetChannelNotificationsIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn a Channel’s Notifications On or Off"
    static let description = IntentDescription("Chooses whether KoTube tells you when a channel you follow uploads a new video.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Channel", description: "One of the channels you follow.") var channel: ChannelEntity
    @Parameter(title: "Notifications", description: "True to be told about new videos, false to stop.", default: true) var isOn: Bool

    static var parameterSummary: some ParameterSummary { Summary("Turn notifications for \(\.$channel) \(\.$isOn)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        if isOn, await !UploadNotifier.shared.requestPermission() {
            return .result(dialog: "Allow notifications for KoTube in Settings first.")
        }
        LibraryActions.setNotifies(isOn, channelId: channel.id, in: LibraryStore.shared.mainContext)
        // Told about every channel's new videos (a setting): this one is included whatever is chosen here.
        if !isOn, UserDefaults.standard.bool(forKey: UploadNotifier.allChannelsKeyForProfile) {
            return .result(dialog: "KoTube is set to tell you about every channel you follow, so \(channel.name) still will. Turn that off in Settings first.")
        }
        return .result(dialog: isOn ? "KoTube will tell you about new videos from \(channel.name)." : "Notifications for \(channel.name) are off.")
    }
}

/// One of your channel groups.
struct ChannelGroupEntity: AppEntity {
    let id: String
    let name: String
    let count: Int

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Channel Group"
    static let defaultQuery = ChannelGroupQuery()
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: count == 1 ? "1 channel" : "\(count) channels") }
}

struct ChannelGroupQuery: EntityStringQuery {
    @MainActor static func groups() -> [ChannelGroup] {
        let profile = Profiles.currentId
        return (try? LibraryStore.shared.mainContext.fetch(
            FetchDescriptor<ChannelGroup>(predicate: #Predicate { $0.profileId == profile }, sortBy: [SortDescriptor(\.name)]))) ?? []
    }

    @MainActor private func all() -> [ChannelGroupEntity] { Self.groups().map { ChannelGroupEntity(id: $0.groupId, name: $0.name, count: $0.channelIds.count) } }

    @MainActor func entities(for identifiers: [String]) async throws -> [ChannelGroupEntity] { all().filter { identifiers.contains($0.id) } }
    @MainActor func entities(matching string: String) async throws -> [ChannelGroupEntity] { all().filter { $0.name.localizedStandardContains(string) } }
    @MainActor func suggestedEntities() async throws -> [ChannelGroupEntity] { all() }
}

struct SetChannelInGroupIntent: AppIntent, UndoableIntent {
    static let title: LocalizedStringResource = "Put a Channel in a Group"
    static let description = IntentDescription("Adds a channel you follow to one of your channel groups in KoTube, or takes it out. Groups filter the videos on Home.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Channel", description: "One of the channels you follow.") var channel: ChannelEntity
    @Parameter(title: "Group", description: "One of your channel groups.") var group: ChannelGroupEntity
    @Parameter(title: "In the Group", description: "True to add the channel to the group, false to take it out.", default: true) var isIn: Bool

    static var parameterSummary: some ParameterSummary { Summary("Set \(\.$channel) in \(\.$group) to \(\.$isIn)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = LibraryStore.shared.mainContext
        guard let found = ChannelGroupQuery.groups().first(where: { $0.groupId == group.id }) else { throw SiriActionError.groupGone }
        guard found.channelIds.contains(channel.id) != isIn else {
            return .result(dialog: isIn ? "\(channel.name) is already in \(group.name)." : "\(channel.name) isn’t in \(group.name).")
        }
        context.setChannel(channel.id, in: found, to: isIn)
        context.saveOrLog()
        let (channelId, groupId, was) = (channel.id, group.id, !isIn)
        SiriUndo.shared.register(with: undoManager, named: isIn ? "Add to \(group.name)" : "Remove from \(group.name)") {
            guard let group = ChannelGroupQuery.groups().first(where: { $0.groupId == groupId }) else { return }
            let context = LibraryStore.shared.mainContext
            context.setChannel(channelId, in: group, to: was)
            context.saveOrLog()
        }
        return .result(dialog: isIn ? "Added \(channel.name) to \(group.name)." : "Took \(channel.name) out of \(group.name).")
    }
}

// MARK: - Ask

struct RecapSummaryIntent: AppIntent {
    static let title: LocalizedStringResource = "Recap for a Month or Year"
    static let description = IntentDescription("Says how much you watched in KoTube in a chosen month or year, across how many videos, and which channel you watched most.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Year", description: "The year, such as 2026. Leave empty for this year.", inclusiveRange: (2005, 2100)) var year: Int?
    @Parameter(title: "Month", description: "The month as a number from 1 to 12. Leave empty for the whole year.", inclusiveRange: (1, 12)) var month: Int?

    static var parameterSummary: some ParameterSummary { Summary("Recap for \(\.$month) \(\.$year)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let thisYear = Calendar.current.component(.year, from: .now)
        let thisMonth = Calendar.current.component(.month, from: .now)
        // A month named without a year is the last one there was: "December", asked in January, is last year's.
        let period: RecapPeriod = month.map { .month(year: year ?? ($0 > thisMonth ? thisYear - 1 : thisYear), month: $0) } ?? .year(year ?? thisYear)
        let recap = await LibraryMaintenance.background().recap(for: period, profile: Profiles.currentId)
        guard recap.totalSeconds >= 60, recap.videoCount > 0 else {
            return .result(dialog: "Nothing was watched in \(period.title).",
                           view: SiriCard(symbol: "sparkles.tv", headline: "Nothing watched", detail: period.title))
        }
        let time = RecapFormat.duration(recap.totalSeconds)
        let top = recap.topChannels.first?.name
        let most: String = top.map { " Most of it was \($0)." } ?? ""
        return .result(dialog: "\(time) in \(period.title), across \(videoCount(recap.videoCount)).\(most)",
                       view: SiriCard(symbol: "sparkles.tv", headline: time, detail: "Watched in \(period.title)",
                                      footnote: [videoCount(recap.videoCount), top].compactMap { $0 }.joined(separator: " · ")))
    }
}

// MARK: - Go to

/// The app's main pages.
enum KoTubePage: String, AppEnum {
    case home, library, watchLater, liked, downloads, recap, search

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Page"
    static let caseDisplayRepresentations: [KoTubePage: DisplayRepresentation] = [
        .home: "Home", .library: "Library", .watchLater: "Watch Later", .liked: "Liked Videos",
        .downloads: "Downloads", .recap: "Recap", .search: "Search",
    ]

    var link: DeepLink {
        switch self {
        case .home: .home
        case .library: .library
        case .watchLater: .playlistPage(id: Playlist.watchLaterId)
        case .liked: .playlistPage(id: Playlist.likedId)
        case .downloads: .downloads
        case .recap: .recap
        case .search: .search("")
        }
    }
}

struct OpenPageIntent: AppIntent {
    static let title: LocalizedStringResource = "Open a Page"
    static let description = IntentDescription("Opens one of KoTube’s main pages: Home, Library, Watch Later, Liked Videos, Downloads, Recap or Search.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Page", description: "The page to open.") var page: KoTubePage

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$page)") }

    @MainActor func perform() async throws -> some IntentResult {
        DeepLinkRouter.shared.open(page.link)
        return .result()
    }
}
#endif

// MARK: - Tools for Siri (iOS, iPadOS and macOS 27.3)

// Siri may call one of these when KoTube is named or in front. Once an app has any tool, Siri no
// longer listens for its set phrases (`KoTubeShortcuts`), so every one of those phrases has a tool here
// that does the same. The phrases stay for Spotlight, the Shortcuts app and the Action button.
// The build allows 40 tools and stops at 41. So a few actions with a twin are left out: Open Recap
// (Open a Page opens it), Play Liked Videos (Play Playlist plays it), and saving or liking the playing
// video (Add a Video to a Playlist and Like or Unlike a Video do both with no video named).
#if compiler(>=6.4.4) && (os(iOS) || os(macOS))
@available(iOS 27.3, macOS 27.3, *) extension ContinueWatchingIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension PlayWatchLaterIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension PickForMeIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SearchVideosIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension PlayVideoIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension OpenYouTubeLinkIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SetSleepTimerIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension PlayPlaylistIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension OpenPlaylistIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension OpenChannelIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension WhatIsPlayingIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension PlayPauseIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SkipIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SetSpeedIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension WatchTimeIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SwitchProfileIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension FindVideosIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension PlayNewestFromChannelIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension PlayNextIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension AddToQueueIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension GoToTimeIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension GoToChapterIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SetCaptionsIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SetAudioOnlyIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension StopAtEndOfVideoIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension CancelSleepTimerIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension AddVideoToPlaylistIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension RemoveVideoFromPlaylistIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension CreatePlaylistIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SetLikedIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension DownloadVideoIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SubscribeToPlayingChannelIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension UnsubscribeIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SetChannelNotificationsIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SetChannelInGroupIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension RecapSummaryIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension OpenPageIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension UpNextIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension NextVideoIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension DownloadPlaylistIntent: ToolIntent {}
#endif
