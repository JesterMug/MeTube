import MediaPlayer
import Observation
import SwiftData
import SwiftUI

/// What KoTube's player and YouTube's own can both be asked: for whatever acts on "the video playing"
/// (the lock screen, the menus, Siri, the sleep timer, the mini player) without minding which has it.
@MainActor protocol VideoTransport: AnyObject {
    var videoId: String { get }
    var isPlaying: Bool { get }
    /// Playing, or about to once it's where it's going.
    var isPlayingOn: Bool { get }
    var playSymbol: String { get }
    var playLabel: String { get }
    var currentPosition: Double { get }
    var duration: Double? { get }
    /// Closed for good: another video has taken its place.
    var isOver: Bool { get }
    /// At its end, with Replay for its button.
    var hasEnded: Bool { get }
    func resume()
    func pause()
    func togglePlayPause()
    func skip(by delta: Double)
    /// To a moment, not by hand (a link, another device).
    func move(to seconds: Double)
    func setSpeed(_ speed: Double)
    func toggleMute()
}

extension VideoTransport {
    var isPlayingOn: Bool { isPlaying }
}

extension PlaybackSession: VideoTransport {
    var isOver: Bool { isStopped }
    func move(to seconds: Double) { seek(to: seconds, byHand: false) }
}

/// The one video that's playing, app-wide. Watch pages attach to it; leaving a page hands it to the
/// mini player instead of pausing (when that's the chosen behaviour), and only one video is ever alive.
/// Also publishes the lock screen / Control Center info and answers their buttons and the media keys.
@MainActor @Observable
final class NowPlaying {
    static let shared = NowPlaying()

    /// The video loaded right now (playing or paused), if any.
    private(set) var model: WatchModel?
    /// Watch pages on screen; the mini player only shows while this is 0.
    private(set) var visiblePages = 0

    /// Opens the playing video's page (set by the root view); used when Picture in Picture is expanded.
    @ObservationIgnored var restoreFromPictureInPicture: (() -> Void)?

    /// Set at launch; new videos started from the mini player or remote controls load with it.
    @ObservationIgnored var context: ModelContext?

    /// iPhone: a watch page is shown, zoomed out of a thumbnail or the mini player. The mini player stays
    /// in place underneath until the page has zoomed back into it.
    var playerCoverShown = false

    /// The tab bar has collapsed (a page was scrolled down), with the player bar inside it, between the
    /// current tab and the search button. Reported by the bar itself: the floating video moves down with it.
    var tabBarCollapsed = false
    /// The video page in front is still loading its video (iPhone: it can't be pulled closed then).
    var pageLoading = false

    /// A page has put a bar of its own along the bottom (History's Select All / Remove): the mini
    /// player steps aside for it, and comes back when the bar goes. Playback carries on.
    var isTuckedAway = false

    var showsMiniPlayer: Bool { hasMiniPlayer && (visiblePages == 0 || playerCoverShown) && !isTuckedAway }

    /// Something for the mini player to show: KoTube's player, or YouTube's own. Or the next video, played
    /// from the mini player itself: it stays while that one loads, and says so if it can't play.
    private var hasMiniPlayer: Bool { model.map { $0.hasPlayer || carriesOn } ?? false }

    /// The video was changed with no page showing it (see `play`).
    private(set) var carriesOn = false
    /// The one before it was floating over the page, so this one's place there is kept while it loads.
    private(set) var keepsFloating = false

    /// The video playing (or paused), in whichever player has it.
    var playing: (any VideoTransport)? {
        #if !os(tvOS)
        if let embedded = model?.embedded, !embedded.isClosed { return embedded }
        #endif
        if let session = PlaybackSession.current { return session }
        #if !os(tvOS)
        if let embedded = EmbeddedPlayback.current, !embedded.isClosed { return embedded }
        #endif
        return nil
    }

    // MARK: Pages

    /// The model a new watch page for `summary` should use: the playing one if it's this video.
    #if os(tvOS)
    /// Apple TV: a video fills the screen, over the whole app.
    @ObservationIgnored var isPlayerUp = false
    /// Bumped to have it closed: something else was asked for, from outside the app.
    private(set) var closeRequests = 0
    func closePlayer() { closeRequests += 1 }

    /// Apple TV: the video playing in Picture in Picture (its page has gone), for full screen to reopen.
    private(set) var pictureInPictureModel: WatchModel?

    func keepForPictureInPicture(_ model: WatchModel) { pictureInPictureModel = model }

    /// Picture in Picture ended: brought back to full screen (its page has the model again), or closed.
    func pictureInPictureEnded(restored: Bool) { pictureInPictureModel = nil }

    /// When `model`'s video ends in Picture in Picture, what's next follows it.
    func follow(_ model: WatchModel, context: ModelContext) {
        model.playback?.onFinished = { [weak model] in
            if let model { NowPlaying.shared.playNextInPictureInPicture(after: model, context: context) }
        }
    }

    /// A video ended in Picture in Picture (its page has gone): the next one plays in the same window.
    func playNextInPictureInPicture(after old: WatchModel, context: ModelContext) {
        guard pictureInPictureModel === old, let window = PlaybackSession.pictureInPicture, old.playback?.declinedUpNext != true,
              let next = old.follows else { return }
        played(from: old.shareSummary, to: next)
        old.carryUpNext(to: next)
        old.playback?.stop()
        let new = WatchModel(summary: next)
        Task {
            await new.load(context: context, autoplay: true)
            guard pictureInPictureModel === old, let session = new.playback else { return }
            session.takeOverPictureInPicture(from: window)
            pictureInPictureModel = new
            follow(new, context: context)
        }
    }

    /// The page for a video takes over the one playing in Picture in Picture, if it's that video.
    func tvModel(for summary: VideoSummary) -> WatchModel {
        if let kept = pictureInPictureModel, kept.summary.id == summary.id { return kept }
        return WatchModel(summary: summary)
    }
    #endif

    func model(for summary: VideoSummary) -> WatchModel {
        if let model, model.summary.id == summary.id { return model }
        return WatchModel(summary: summary)
    }

    func pageAppeared() {
        visiblePages += 1
    }
    func pageDisappeared() {
        visiblePages = max(0, visiblePages - 1)

    }

    /// Back and Forward through the videos played in this sitting (iPhone and iPad play the next
    /// video on the same page, so this is what the player's arrows go through), each latest last.
    /// Playing something new clears Forward, as in a browser. Kept until the player is closed.
    private(set) var backVideos: [VideoSummary] = []
    private(set) var forwardVideos: [VideoSummary] = []

    /// `new` is replacing `old` (Up Next, the queue, Autoplay, Next): `old` is where Back goes.
    func played(from old: VideoSummary, to new: VideoSummary) {
        guard old.id != new.id else { return }
        PlaybackSession.comesInTurn(new.id)
        remember(old, onBack: true, leaving: new)
        forwardVideos = []
    }

    /// The video before `current`, to go back to (`current` is then where Forward goes).
    func takeBack(from current: VideoSummary) -> VideoSummary? {
        guard let video = backVideos.popLast() else { return nil }
        remember(current, onBack: false, leaving: video)
        return video
    }

    /// The video gone back from, to go forward to again (`current` is then where Back goes).
    func takeForward(from current: VideoSummary) -> VideoSummary? {
        guard let video = forwardVideos.popLast() else { return nil }
        remember(current, onBack: true, leaving: video)
        return video
    }

    /// Whether a page's own Back (and Forward) goes to another video than the one it shows (`current`):
    /// `played` are the videos it has shown.
    func stepsBack(onPageOf played: Set<String>, from current: String) -> Bool {
        backVideos.last.map { $0.id != current && played.contains($0.id) } ?? false
    }
    func stepsForward(onPageOf played: Set<String>, from current: String) -> Bool {
        forwardVideos.last.map { $0.id != current && played.contains($0.id) } ?? false
    }

    /// Puts `video` last on Back's list (or Forward's), each video once on either list and never the
    /// one being opened.
    private func remember(_ video: VideoSummary, onBack: Bool, leaving opened: VideoSummary) {
        let gone: Set = [video.id, opened.id]
        backVideos.removeAll { gone.contains($0.id) }
        forwardVideos.removeAll { gone.contains($0.id) }
        if onBack {
            backVideos.append(video)
            if backVideos.count > 50 { backVideos.removeFirst() }
        } else {
            forwardVideos.append(video)
        }
    }

    /// `model` is now the video: whatever was playing before is stopped for good.
    func adopt(_ new: WatchModel) {
        // (The same video again, on a new stream: its player is a new one.)
        guard model !== new else { attachCallbacks(); refreshInfo(); return }
        // Still loading: it would have started, over this one, once it had.
        if let old = model, old.playback == nil { old.retire() } else { model?.playback?.stop() }
        carriesOn = false
        model = new
        attachCallbacks()
        refreshInfo()
    }

    /// Bumped when the video changes from outside any page (mini player Next, the lock screen, autoplay
    /// while minimised): the page showing follows that. Not when a page opens its own video (which
    /// the page it covers must not take for its own).
    private(set) var changedOutsidePages = 0

    /// Plays `video` in the now-playing slot (mini player Next, remote Next, autoplay while minimised).
    /// `stepping`: back to one played before, which keeps its own lists.
    func play(_ video: VideoSummary, stepping: Bool = false) {
        changedOutsidePages += 1
        if !stepping, let current = model?.shareSummary { played(from: current, to: video) }
        let new = WatchModel(summary: video)
        new.isVisible = true  // it should start playing even with no page on screen
        // Playing in Picture in Picture: the next video takes over its window.
        let window = PlaybackSession.pictureInPicture
        #if os(iOS)
        keepsFloating = model?.floatsVideo == true
        #endif
        adopt(new)
        carriesOn = true
        guard let context else { return }
        #if os(iOS)
        // In the background, finding the next video needs a little time of its own: nothing is playing meanwhile.
        let time = BackgroundTime("Next video")
        #endif
        Task {
            await new.load(context: context, autoplay: true)
            if let window, let session = new.playback { session.takeOverPictureInPicture(from: window) }
            attachCallbacks()
            refreshInfo()
            #if os(iOS)
            time.end()
            #endif
        }
    }

    /// The next video: the queue, then (with Autoplay) Up Next.
    func playNext() {
        guard let next = model?.upNext else { return }
        model?.carryUpNext(to: next)
        play(next)
    }

    /// Into a video by more than this, Previous goes to its start first, as in any music player.
    private static let restartsAfter = 5.0

    /// The lock screen's and media keys' Previous: the start of this one, or (just begun) the one before
    /// it, in the playlist being played or among the videos played.
    @discardableResult
    func playPrevious() -> Bool {
        guard let model else { return false }
        if let playing, playing.currentPosition > Self.restartsAfter { playing.move(to: 0); return true }
        let current = model.shareSummary
        let listed = PlayQueue.shared.previous(before: current.id)
        if let before = backVideos.last, listed == nil || listed?.id == before.id {
            guard let video = takeBack(from: current) else { return false }
            PlaybackSession.comesInTurn(video.id)
            play(video, stepping: true)
        } else if let listed {
            play(listed)
        } else if let playing {
            playing.move(to: 0)
        } else {
            return false
        }
        return true
    }

    /// Play, pressed on the lock screen (or Try Again in the mini player) for a video that couldn't play: tried again.
    @discardableResult
    func tryAgain() -> Bool {
        guard let model, !model.hasPlayer, model.problem?.canRetry == true, let context else { return false }
        model.prepareRetry()
        refreshInfo()
        #if os(iOS)
        let time = BackgroundTime("Try again")
        #endif
        Task {
            await model.load(context: context, autoplay: true)
            if self.model === model {
                attachCallbacks()
                refreshInfo()
            }
            #if os(iOS)
            time.end()
            #endif
        }
        return true
    }

    /// The mini player's close: stop and forget.
    func stop() {
        if let id = model?.summary.id { SharePlayModel.shared.steppedAway(from: id) }
        model?.retire()
        model = nil
        carriesOn = false
        backVideos = []
        forwardVideos = []
        #if !os(tvOS)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        #endif
    }

    /// Nobody is looking at the page: the video is in Picture in Picture, or the app is in the
    /// background or hidden. What's next then starts at once, with no card to wait through.
    var goesStraightOn: Bool {
        if model?.playback?.isInPictureInPicture == true { return true }
        #if !os(tvOS)
        if model?.embedded?.isInPictureInPicture == true { return true }
        #endif
        #if os(macOS)
        return NSApp.isHidden || !NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && $0.occlusionState.contains(.visible) }
        #else
        return UIApplication.shared.applicationState == .background
        #endif
    }

    /// Called when a video ends. On a watch page the Up Next card handles it; otherwise go straight on.
    private func finished() {
        guard visiblePages == 0 || goesStraightOn, model?.follows != nil else { return }
        playNext()
    }

    /// A video that can't play was next: on to the one after it. (A page showing one that never became the video
    /// playing moves on by itself.)
    func passedOver(_ failed: WatchModel) {
        guard model === failed else { return }
        playNext()
    }

    private func attachCallbacks() {
        #if !os(tvOS)
        if let embedded = model?.embedded {
            embedded.onEnded = { [weak self] in self?.finished() }
            embedded.onStateChange = { [weak self] in self?.refreshInfo() }
            return
        }
        #endif
        guard let session = model?.playback else { return }
        session.onFinished = { [weak self] in self?.finished() }
        session.onStateChange = { [weak self] in self?.refreshInfo() }
        applyBackgroundPolicy()
    }

    /// Whether the video keeps playing (as sound) with the app in the background or the screen locked.
    func applyBackgroundPolicy() {
        #if os(iOS)
        model?.playback?.player.audiovisualBackgroundPlaybackPolicy =
            PlaybackPreferences.backgroundPlayback ? .continuesIfPossible : .pauses
        #endif
    }

    // MARK: Lock screen, Control Center, media keys

    #if !os(tvOS)
    @ObservationIgnored private var commandsInstalled = false
    @ObservationIgnored private var artworkFor: String?
    @ObservationIgnored private var artwork: MPMediaItemArtwork?

    /// Title, channel, artwork, position and rate for the system's Now Playing.
    func refreshInfo() {
        installCommands()
        if let model { showCommands(for: model) }
        if let model, let embedded = model.embedded {
            refreshInfo(model, embedded)
            return
        }
        guard let model else { return }
        guard let session = model.playback else {
            // On its way, or it can't play: this one all the same, not the one before it still playing.
            var info: [String: Any] = [
                MPMediaItemPropertyTitle: model.title,
                MPMediaItemPropertyArtist: model.problem?.title ?? model.author,
                MPNowPlayingInfoPropertyPlaybackRate: 0.0,
                MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            ]
            if artworkFor == model.summary.id, let artwork { info[MPMediaItemPropertyArtwork] = artwork }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            MPNowPlayingInfoCenter.default().playbackState = .paused
            loadArtwork(for: model.summary.id)
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: model.title,
            MPMediaItemPropertyArtist: model.author,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: session.currentPosition,
            MPNowPlayingInfoPropertyPlaybackRate: session.isPlayingOn ? session.speed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: session.speed,
            MPNowPlayingInfoPropertyMediaType: (session.isAudioOnly ? MPNowPlayingInfoMediaType.audio : .video).rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: session.isLive,
        ]
        if let duration = session.duration, !session.isLive { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if artworkFor == model.summary.id, let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = session.isPlayingOn ? .playing : .paused
        loadArtwork(for: model.summary.id)
    }

    /// YouTube's own player's: what it reports (no live streams).
    private func refreshInfo(_ model: WatchModel, _ embedded: EmbeddedPlayback) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: model.title,
            MPMediaItemPropertyArtist: model.author,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: embedded.time,
            MPNowPlayingInfoPropertyPlaybackRate: embedded.isPlaying ? embedded.speed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: embedded.speed,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if let duration = embedded.duration { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if artworkFor == model.summary.id, let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = embedded.isPlaying ? .playing : .paused
        loadArtwork(for: model.summary.id)
    }

    /// The lock screen's and media keys' buttons, for whichever player has the video.
    private var player: (session: PlaybackSession?, embedded: EmbeddedPlayback?)? {
        guard let model else { return nil }
        if let embedded = model.embedded { return (nil, embedded) }
        if let session = model.playback { return (session, nil) }
        return nil
    }

    private func loadArtwork(for id: String) {
        guard artworkFor != id, let url = URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg") else { return }
        artworkFor = id
        artwork = nil
        Task {
            let found = await ImageCache.shared.image(for: url, maxPixels: 600)
            guard artworkFor == id else { return }
            // (Didn't come: asked for again with the next change of what's playing.)
            guard let image = found else { artworkFor = nil; return }
            #if os(macOS)
            let platformImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            #else
            let platformImage = UIImage(cgImage: image)
            #endif
            let size = CGSize(width: image.width, height: image.height)
            artwork = MPMediaItemArtwork(boundsSize: size) { @Sendable _ in platformImage }
            refreshInfo()
        }
    }

    private func installCommands() {
        guard !commandsInstalled else { return }
        commandsInstalled = true
        let center = MPRemoteCommandCenter.shared()
        func handle(_ command: MPRemoteCommand, _ action: @escaping @MainActor (NowPlaying) -> Bool) {
            command.isEnabled = true
            command.addTarget { [weak self] _ in
                // (The system calls on the main thread, but doesn't promise to.)
                guard Thread.isMainThread else {
                    Task { @MainActor in if let self { _ = action(self) } }
                    return .success
                }
                return MainActor.assumeIsolated { guard let self else { return .commandFailed }; return action(self) ? .success : .noActionableNowPlayingItem }
            }
        }
        handle(center.playCommand) { $0.player.map { $0.session?.resume(); $0.embedded?.play(); return true } ?? $0.tryAgain() }
        handle(center.pauseCommand) { $0.player.map { $0.session?.pause(); $0.embedded?.pause(); return true } ?? false }
        handle(center.togglePlayPauseCommand) { $0.player.map { $0.session?.togglePlayPause(); $0.embedded?.togglePlayPause(); return true } ?? $0.tryAgain() }
        handle(center.nextTrackCommand) { now in
            guard now.model?.upNext != nil else { return false }
            now.playNext()
            return true
        }
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.preferredIntervals = [10]
        handle(center.skipForwardCommand) { $0.player.map { $0.session?.skip(by: 10); $0.embedded?.skip(by: 10); return true } ?? false }
        handle(center.skipBackwardCommand) { $0.player.map { $0.session?.skip(by: -10); $0.embedded?.skip(by: -10); return true } ?? false }
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            guard Thread.isMainThread else {
                Task { @MainActor in
                    self?.player?.session?.seek(to: position)
                    self?.player?.embedded?.seek(to: position)
                }
                return .success
            }
            return MainActor.assumeIsolated {
                guard let player = self?.player else { return .noActionableNowPlayingItem }
                player.session?.seek(to: position)
                player.embedded?.seek(to: position)
                return .success
            }
        }
        handle(center.previousTrackCommand) { $0.playPrevious() }
    }

    /// A song has Previous and Next on the lock screen, as in any music player. A video has Back and
    /// Forward 10 Seconds (there's only room for one pair, so the other is switched off).
    private func showCommands(for model: WatchModel) {
        let summary = model.shareSummary
        let song = PlaybackSession.isSong(id: summary.id, title: summary.title, channelId: summary.channelId, author: summary.author,
                                          length: model.miniTransport?.duration.map { Int($0) } ?? summary.duration.flatMap(parseDuration))
        let center = MPRemoteCommandCenter.shared()
        guard center.previousTrackCommand.isEnabled != song || center.skipForwardCommand.isEnabled == song else { return }
        center.previousTrackCommand.isEnabled = song
        center.skipForwardCommand.isEnabled = !song
        center.skipBackwardCommand.isEnabled = !song
    }
    #else
    func refreshInfo() {}
    #endif
}
