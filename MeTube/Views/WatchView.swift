import AVKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Loads a video's streams and extras; shared by the per-platform watch pages.
@MainActor @Observable
final class WatchModel {
    let summary: VideoSummary
    private(set) var details: VideoDetails?
    private(set) var extras: WatchExtras?
    private(set) var playback: PlaybackSession?
    /// Why it can't play (nil while it can, or while it's loading).
    private(set) var problem: PlaybackProblem?
    /// False once the page is covered or gone: a video that finishes loading then must not start.
    var isVisible = true
    /// Playing when the page was covered, so coming back picks it up again.
    var wasPlayingWhenHidden = false

    init(summary: VideoSummary) { self.summary = summary }
    #if !os(tvOS)
    /// The video that was playing when this one couldn't, paused while the page says so.
    @ObservationIgnored fileprivate weak var silenced: WatchModel?

    /// The video before it isn't heard under this one's message.
    private func silenceOthers() {
        guard isVisible, let other = NowPlaying.shared.model, other !== self, other.playback?.isPlaying == true || other.embedded?.isPlaying == true,
              // (Watched together: paused here, it would pause for everyone.)
              !SharePlayModel.shared.isWatching(other.summary.id) else { return }
        other.pausePlayer()
        silenced = other
    }
    #endif

    /// Another video has taken its place for good: nothing of it plays, or starts playing when it's loaded.
    func retire() {
        isVisible = false
        loading?.cancel()
        playback?.stop()
        #if !os(tvOS)
        embedded?.close()
        #endif
    }

    func hide() {
        isVisible = false
        #if !os(tvOS)
        // What this page's message silenced carries on.
        if let silenced, NowPlaying.shared.model === silenced { silenced.playback?.resume(); silenced.embedded?.resume() }
        silenced = nil
        #endif
        #if !os(tvOS)
        if let embedded {
            wasPlayingWhenHidden = false
            // Handed to the mini player, as KoTube's player is.
            if PlaybackPreferences.keepsPlayingInMiniPlayer, NowPlaying.shared.model === self, !embedded.isClosed { return }
            // In its Picture in Picture window, it carries on there.
            if embedded.isInPictureInPicture { return }
            // (Watched together, leaving is this device's alone: it isn't paused for everyone.)
            if SharePlayModel.shared.isWatching(summary.id) {
                SharePlayModel.shared.unregister(embedded: embedded)
                embedded.leaveGroup()
                SharePlayModel.shared.steppedAway(from: summary.id)
            }
            embedded.pause()
            return
        }
        #endif
        #if !os(tvOS)
        // Leaving the page hands a loaded video to the mini player, which keeps it going.
        if PlaybackPreferences.keepsPlayingInMiniPlayer, NowPlaying.shared.model === self,
           let playback, !playback.isStopped {
            wasPlayingWhenHidden = false
            return
        }
        #endif
        // Still loading: it would have started, so start it on return.
        wasPlayingWhenHidden = playback.map { $0.player.rate != 0 } ?? true
        // Picture in Picture carries on in its own window.
        if playback?.isInPictureInPicture == true { return }
        playback?.leave()
    }

    /// Returns true when the page needs loading again (its player was handed off in SharePlay).
    func show() -> Bool {
        isVisible = true
        #if !os(tvOS)
        // (Come back to, it still can't play.)
        if problem != nil { silenceOthers() }
        // YouTube's player was closed while the page was covered (another video took over): loaded again.
        if embedded?.isClosed == true {
            keepPlace(unlessOver: true)
            embedded = nil
            details = nil
            wasPlayingWhenHidden = false
            return true
        }
        #endif
        if playback?.isStopped == true {
            keepPlace(unlessOver: true)
            playback = nil
            details = nil
            wasPlayingWhenHidden = false
            return true
        }
        if wasPlayingWhenHidden { playback?.resume() } else { playback?.activate() }
        wasPlayingWhenHidden = false
        return false
    }

    @ObservationIgnored private var announcedOpening = false
    /// It has been the video of a page before.
    var wasOpened: Bool { announcedOpening }
    /// Opened after a song playing as sound alone (see `AudioOnlyCarry`).
    @ObservationIgnored private var carriesAudioOnly = false

    /// Music, and not talk about it.
    private var isForListening: Bool {
        if let kind = extras?.kind, WatchKind.tag(for: kind) == WatchKind.podcast { return false }
        return isMusic || (extras?.category == nil && AudioOnlyCarry.shared.isFromRadio(summary.id))
    }

    /// The same song in Apple Music's catalogue, when this is a song and it's surely there.
    private(set) var appleMusicSong: AppleMusicSong?

    /// The radio YouTube Music plays after this song, when it's one: what Up Next is made of.
    private(set) var radio: MusicRadio?
    /// Being asked for: Up Next waits that moment, rather than changing under your finger.
    private var radioPending = false

    /// For a song (not an hour of music): its radio. One request; none offline, or while enough has
    /// come along from the song before.
    private func loadRadio() async {
        defer { if radioPending { withAnimation(.soft) { radioPending = false } } }
        guard wantsRadio else { return }
        // Up Next waits for it, but never for long: then YouTube's own list stands in (and the radio
        // still takes its place when it comes).
        let patience = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, radioPending { withAnimation(.soft) { radioPending = false } }
        }
        defer { patience.cancel() }
        let found = try? await YouTubeEngine.shared.musicRadio(summary.id)
        guard let found, found.tracks.count >= 3 else { return }
        radio = found
        AudioOnlyCarry.shared.offers(found.tracks, after: summary.id, songs: true)
    }

    private var wantsRadio: Bool {
        guard isMusic, !isOffline, radio == nil, let length = details?.lengthSeconds else { return false }
        return length < 12 * 60 && PlayQueue.shared.carried(for: summary.id) < 10
    }

    private func findOnAppleMusic() async {
        guard isMusic, let details else { return }
        let found = await AppleMusic.shared.song(videoId: details.id, title: details.title, channel: details.author, length: details.lengthSeconds,
                                                 credits: [extras?.song, radio?.song].compactMap { $0 })
        if found != nil { withAnimation(.soft) { appleMusicSong = found } }
        #if !os(tvOS)
        // A song nothing names (an upload with no credits): named by its sound.
        guard found == nil, AppleMusic.isEnabled, extras?.song == nil, !isOffline, let length = details.lengthSeconds, length < 12 * 60 else { return }
        // Apple refuses some of these for a moment: asked again while the video is open.
        for wait in [0, 15, 45, 120, 240] {
            if wait > 0 {
                try? await Task.sleep(for: .seconds(wait))
                guard playback?.isStopped == false, isVisible || NowPlaying.shared.model === self else { return }
            }
            guard !DataSaver.isActive, !Connection.shared.isMobile else { return }
            if let heard = await SongFinder.song(videoId: details.id, manifest: details.hlsManifestUrl.flatMap(URL.init(string:)), length: length) {
                guard self.details?.id == details.id else { return }
                await AppleMusic.shared.remember(heard, for: details.id)
                withAnimation(.soft) { appleMusicSong = heard }
                return
            }
            guard length > 60, SongFinder.isUnanswered(details.id) else { return }
        }
        #endif
    }

    /// A song: YouTube files it under Music, or (before it has said) its title and channel say so.
    var isMusic: Bool {
        if let category = extras?.category { return category == "Music" }
        guard let details else { return false }
        return WatchKind.looksLikeSong(WatchKind.Viewing(videoId: details.id, title: details.title, channelId: details.channelId,
                                                          channelName: details.author, length: details.lengthSeconds, tagged: nil))
    }

    /// Up Next as listed on the page, and the queue Autoplay works through: what was carried over
    /// from the video before (as arranged), then this video's own picks in the order Autoplay would
    /// play them (after a song, songs).
    var upNextList: [VideoSummary] {
        let related = extras?.related ?? []
        let playing = VideoSummary(id: summary.id, title: details?.title ?? summary.title, author: details?.author ?? summary.author,
                                   channelId: details?.channelId ?? summary.channelId, duration: nil, thumbnail: nil, views: nil, published: nil)
        guard extras != nil else { return [] }
        #if !os(tvOS)
        // No connection: only what's downloaded can play next (songs after a song, videos after a video).
        if !Connection.shared.isConnected {
            let downloads = DownloadManager.shared
            let others = downloads.items.filter { $0.state == .finished && $0.isMusic == isMusic }
                .sorted { $0.addedAt > $1.addedAt }.map(\.summary)
            var seen: Set<String> = [summary.id]
            return (PlayQueue.shared.upNext(for: summary.id, lineup: related) + others)
                .filter { downloads.isDownloaded($0.id) && seen.insert($0.id).inserted }
        }
        #endif
        if radioPending { return PlayQueue.shared.upNext(for: summary.id, lineup: []) }
        if let radio {
            let songs = AutoplayMemory.shared.radioLineup(after: playing, radio: radio.tracks)
            if !songs.isEmpty { return PlayQueue.shared.upNext(for: summary.id, lineup: songs) }
        }
        let lineup = related.isEmpty ? [] : AutoplayMemory.shared.lineup(after: playing, isMusic: isMusic, length: details?.lengthSeconds, related: related)
        return PlayQueue.shared.upNext(for: summary.id, lineup: lineup)
    }

    /// The video to follow this one: the queue, then (with Autoplay) the first of Up Next.
    var upNext: VideoSummary? {
        // (Watched together, it's what the one whose videos these are has next.)
        if let next = SharePlayModel.shared.nextInGroup(after: summary.id) { return next }
        // Autoplay plays Up Next from the top, asked for only when nothing is queued and no playlist
        // is playing.
        let list = upNextList
        return PlayQueue.shared.next(after: summary.id, related: list) { $0.first }
    }

    /// What starts by itself when this ends (see `PlayQueue.follows`). `upNext` is what Next goes to.
    var follows: VideoSummary? {
        // (Watched together, one device moves everyone on.)
        if SharePlayModel.shared.waitsForLead(after: summary.id) { return nil }
        let list = upNextList
        return PlayQueue.shared.follows(after: summary.id, related: list) { $0.first }
    }

    /// Moving on to `video` from Up Next while Autoplay runs it (nothing queued, no playlist
    /// playing): the rest of Up Next comes along as that video's Up Next.
    func carryUpNext(to video: VideoSummary) {
        let queue = PlayQueue.shared
        guard queue.autoplays, queue.isEmpty, queue.list == nil else { return }
        let list = upNextList
        guard list.contains(where: { $0.id == video.id }) else { return }
        queue.carryUpNext(from: summary.id, to: video.id, shown: list)
    }

    /// The details last loaded, kept while another stream route is tried (that clears `details`), so
    /// the title and channel stay on the page even if the retry fails.
    private var known: VideoDetails? { details ?? lastDetails }
    @ObservationIgnored private var lastDetails: VideoDetails?

    var title: String { DeArrow.shared.title(id: summary.id, original: known?.title ?? summary.title) }
    var author: String { known?.author ?? summary.author ?? "" }
    var channelId: String? { known?.channelId ?? summary.channelId }
    var stats: String {
        [known?.viewCount.map { counted($0, "view") }, extras?.published].compactMap { $0 }.joined(separator: " · ")
    }

    /// Under the channel name: "16.9M subscribers · 3.1M views · Nov 19, 2026".
    var channelMeta: String {
        [extras?.subscriberCount, known?.viewCount.map(compactViews), extras?.published].compactMap { $0 }.joined(separator: " · ")
    }

    /// DEBUG `--demo-embedded`: every video in YouTube's embedded player.
    private static var demoEmbedded: Bool {
        #if DEBUG
        CommandLine.arguments.contains("--demo-embedded")
        #else
        false
        #endif
    }

    /// DEBUG `--demo-avoid hls`: these routes are skipped, as when YouTube refuses them.
    private static var avoidedRoutes: [String] {
        #if DEBUG
        DemoLaunch.value("--demo-avoid")?.split(separator: ",").map(String.init) ?? []
        #else
        []
        #endif
    }

    /// DEBUG `--demo-route <name>`: play every video through that route only.
    private static var forcedRoute: String? {
        #if DEBUG
        DemoLaunch.value("--demo-route")
        #else
        nil
        #endif
    }

    /// Playing a downloaded copy (works with no network).
    private(set) var isOffline = false

    /// Playback routes that failed for this video (YouTube refused their streams); reloading avoids them.
    private var failedRoutes: [String] = []
    @ObservationIgnored private var loadContext: ModelContext?

    /// KoTube's own player, on the streams the engine found.
    private func startSession(_ details: VideoDetails, context: ModelContext, autoplay: Bool, package: URL? = nil) throws {
        let source = try source(for: details)
        #if !os(tvOS)
        source.localPackage = package
        #endif
        self.details = details
        // History shows the count too (it keeps none of its own).
        if let views = details.viewCount { ViewCountStore.shared.learned(details.id, views: views) }
        // (Fetched again in the mini player, with no page up: it carries on there.)
        let isWanted = isVisible || NowPlaying.shared.model === self
        #if !os(tvOS)
        if autoplay, isWanted { EmbeddedPlayback.current?.pause() }
        #endif
        // Watched together: wherever this device goes, everyone goes.
        if autoplay, isWanted { SharePlayModel.shared.opened(shareSummary) }
        playback = PlaybackSession(source: source, details: details, context: context, autoplay: autoplay && isWanted,
                                   audioOnly: carriesAudioOnly && failedRoutes.isEmpty && !details.isLive && isForListening)
        PlaybackSession.followInPictureInPicture(playback)
        playback?.onStreamFailed = { [weak self] trouble in self?.streamFailed(trouble) }
        playback?.onNeedsReload = { [weak self] in self?.wantsReload += 1 }
        playback?.onNearEnd = { [weak self] in if let self, let next = self.follows ?? SharePlayModel.shared.nextInGroup(after: self.summary.id) {
            NextVideo.shared.want(next.id)
            // What it is decides whether it's sound alone too.
            if AudioOnlyCarry.shared.current != nil { Task { _ = try? await YouTubeEngine.shared.watchExtras(next.id) } }
        } }
        #if DEBUG
        if CommandLine.arguments.contains("--demo-audio-only"), DemoLaunch.value("--demo-video") == summary.id { playback?.setAudioOnly(true) }
        // `--demo-audio-flip <seconds>`: Audio Only on and off every so often, to watch the change.
        if let every = DemoLaunch.value("--demo-audio-flip").flatMap(Double.init), let session = playback {
            Task { @MainActor [weak session] in
                while let session, !session.isStopped {
                    try? await Task.sleep(for: .seconds(every))
                    session.setAudioOnly(!session.isAudioOnly)
                }
            }
        }
        NSLog("[audio] %@ %@", summary.id, playback?.isAudioOnly == true ? "sound alone" : "picture")
        NSLog("[playback] %@ via route %@", summary.id, details.route ?? "?")
        NSLog("[speed] %@", SpeedMeter.shared.estimate.map { "\(Int($0 / 1000)) kbps" } ?? "unknown")
        if DemoLaunch.value("--demo-route") != nil,
           let format = details.formats.first(where: { $0.hasVideo && !$0.hasAudio && $0.mimeType.contains("mp4") && $0.contentLength != nil }) {
            print("[route-url] \(format.contentLength ?? 0) \(format.url)")
        }
        #endif
        #if !os(tvOS)
        playback?.setStoryboard(details.storyboard)
        #endif
    }

    /// A player of either kind (KoTube's, or YouTube's own) has the video.
    var hasPlayer: Bool {
        #if os(tvOS)
        playback != nil
        #else
        playback != nil || embedded != nil
        #endif
    }

    /// Pauses whichever player has it.
    func pausePlayer() {
        playback?.pause()
        #if !os(tvOS)
        embedded?.pause()
        #endif
    }

    #if !os(tvOS)
    /// YouTube's own player, for a video KoTube's can't play in full (see `EmbeddedPlayback`).
    private(set) var embedded: EmbeddedPlayback?

    private func startEmbedded(context: ModelContext, autoplay: Bool) {
        let known = known
        // (Its stream cut off in the mini player or the background, with no page up: it carries on there.)
        let isWanted = isVisible || NowPlaying.shared.model === self
        // One video at a time, whichever player it's in.
        if autoplay, isWanted {
            // (Its page, come back to, carries on with it.)
            if let other = NowPlaying.shared.model, other !== self, other.playback?.isPlaying == true { other.wasPlayingWhenHidden = !other.isVisible }
            PlaybackSession.current?.pause()
        }
        PlaybackSession.followInPictureInPicture(nil)
        // Watched together: wherever this device goes, everyone goes.
        if autoplay, isWanted { SharePlayModel.shared.opened(shareSummary) }
        // (Come to by itself as the sleep timer stopped what was playing: it waits, as in KoTube's player.)
        let isHeld = SleepTimer.shared.holdsPlayback && PlaybackSession.comesInTurnNow(summary.id)
        let player = EmbeddedPlayback(videoId: summary.id, title: known?.title ?? summary.title, author: known?.author ?? summary.author,
                                      channelId: known?.channelId ?? summary.channelId, lengthSeconds: known?.lengthSeconds ?? summary.duration.flatMap(parseDuration),
                                      context: context, autoplay: autoplay && isWanted && !isHeld)
        player.onFailed = { [weak self] code in self?.embeddedFailed(code: code) }
        embedded?.close()
        embedded = player
        // The video playing now: the lock screen and the mini player follow it.
        if isWanted { NowPlaying.shared.adopt(self) }
    }

    /// YouTube's player refused it too, or never answered.
    private func embeddedFailed(code: Int?) {
        Log.playback.notice("YouTube's player failed for \(self.summary.id): code \(code.map(String.init) ?? "none", privacy: .public), connection refused \(self.isRefusedForNow, privacy: .public)")
        embedded?.close()
        embedded = nil
        // (Never having answered is the connection's doing.)
        fail(PlaybackProblem(embedCode: code, isRefusedForNow: isRefusedForNow, isUp: Connection.isUp))
    }
    #endif

    /// YouTube keeps stopping the stream at the same place, or there's no other way of getting it left:
    /// it stops there, and says so (Mac, iPhone and iPad try YouTube's own player first).
    private func stoppedPartWay() {
        Log.playback.notice("stream keeps stopping at \(Int(self.playback?.time ?? 0)) for \(self.summary.id); not reloading it again")
        let route = details?.route
        #if !os(tvOS)
        let window = playback?.isInPictureInPicture == true ? PlaybackSession.pictureInPicture?.1 : nil
        #endif
        keepPlace()
        playback?.stop(leaving: false)
        playback = nil
        details = nil
        #if os(tvOS)
        // Only the HLS route plays in full here, with no YouTube player to hand over to. Turned down a
        // moment ago, it may not be now: asked for once more, after a pause, before giving up.
        if route != "hls", !askedForFullRoute, Self.forcedRoute == nil, let context = loadContext {
            askedForFullRoute = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.problem == nil, self.playback == nil, self.details == nil else { return }
                do {
                    let fresh = try await YouTubeEngine.shared.video(self.summary.id, route: "hls", fresh: true)
                    guard self.problem == nil, self.playback == nil, self.details == nil else { return }
                    Log.playback.notice("HLS route came back for \(self.summary.id)")
                    // A new start on it: its own hiccups get fetched again, as any stream's do.
                    self.recovery.startOver()
                    try self.startSession(fresh, context: context, autoplay: true)
                } catch {
                    Log.playback.notice("HLS route still refused: \(error.logged, privacy: .public)")
                    guard self.playback == nil, self.details == nil else { return }
                    self.fail(.stoppedPartWay)
                }
            }
            return
        }
        #else
        if let loadContext {
            (window as? PlayerLayerHost)?.endPictureInPicture()
            startEmbedded(context: loadContext, autoplay: true)
            return
        }
        #endif
        fail(.stoppedPartWay)
    }
    #if os(tvOS)
    /// The HLS route was asked for again after the others stopped part way (once a viewing).
    @ObservationIgnored private var askedForFullRoute = false
    #endif

    /// Try Again after it couldn't play: from the start, on every route.
    func prepareRetry() {
        problem = nil
        asksAnyway = true
        failedRoutes = []
        recovery.startOver()
        #if os(tvOS)
        askedForFullRoute = false
        #endif
        details = nil
        // Tried again from the start: nothing held from before.
        for kind in ["video", "page", "extras"] { RequestCache.shared.forget("\(kind)|\(summary.id)") }
        #if !os(tvOS)
        if embedded != nil { keepPlace(unlessOver: true) }
        embedded?.close()
        embedded = nil
        #endif
    }

    /// Loaded again now, it carries on from here: a song would start over, and a video near its end would count
    /// as finished. (`unlessOver`: one that had finished starts again all the same.)
    private func keepPlace(unlessOver: Bool = false) {
        #if os(tvOS)
        let place = playback?.place ?? 0, length = playback?.duration
        #else
        let place = embedded?.currentPosition ?? playback?.place ?? 0, length = embedded?.duration ?? playback?.duration
        #endif
        guard place > 0, !unlessOver || length.map({ Watched.isFinished(position: place, length: $0) }) != true else { return }
        PlaybackSession.nextStart = (summary.id, place, .now)
    }

    /// It can't play: said on the page, and a private or removed video is remembered for History.
    private func fail(_ problem: PlaybackProblem) {
        self.problem = problem
        failedAt = .now
        UnavailableVideos.shared.note(problem, for: summary.id)
        PlaybackSession.followInPictureInPicture(nil)
        // (Its turn in the queue is over all the same, or it would come round again after every video.)
        PlayQueue.shared.started(summary.id)
        #if !os(tvOS)
        silenceOthers()
        #endif
        // One that will never play, come to as the next of several: what's after it follows, once this has been read.
        if problem.isLasting, PlaybackSession.comesInTurnNow(summary.id), !SleepTimer.shared.holdsPlayback {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard let self, self.problem == problem, self.follows != nil else { return }
                // (A list on repeat with nothing in it that plays would go round for good.)
                Self.passes = Self.passes.filter { $0.timeIntervalSinceNow > -120 }
                guard Self.passes.count < 8 else { return }
                Self.passes.append(.now)
                self.passedOver += 1
                NowPlaying.shared.passedOver(self)
            }
        }
        // (The lock screen says so too, rather than showing the one before it still playing.)
        if NowPlaying.shared.model === self { NowPlaying.shared.refreshInfo() }
    }

    /// Bumped when it can't play and what follows it should.
    private(set) var passedOver = 0
    /// When the last few were.
    private static var passes: [Date] = []
    /// Bumped when Play was pressed on a player that was stopped for another video: it's loaded again.
    private(set) var wantsReload = 0

    @ObservationIgnored private var failedAt = Date.distantPast
    /// It couldn't play for want of a connection, a moment ago: worth starting by itself once there is one.
    /// (Not much later: nobody expects a video to begin when a sleeping Mac wakes up.)
    var waitsForConnection: Bool { problem?.isConnection == true && Date.now.timeIntervalSince(failedAt) < 180 }

    /// To a moment in it, in whichever player has it (a time written in the description or a comment).
    func seek(to seconds: Double) {
        playback?.seek(to: seconds)
        #if !os(tvOS)
        embedded?.seek(to: seconds)
        #endif
    }

    #if !os(tvOS)
    /// The downloaded copy was opened afresh once already.
    @ObservationIgnored private var reopenedDownload = false

    /// The downloaded copy won't play. Opened once more (the system's player can have been the trouble);
    /// after that the file is damaged: it's streamed instead, or says so with no connection.
    private func downloadFailed() {
        guard let playback, let context = loadContext else { return }
        if !reopenedDownload, let details, let package = DownloadManager.shared.localPackage(for: summary.id), let again = try? source(for: details) {
            reopenedDownload = true
            again.localPackage = package
            return playback.refresh(with: again)
        }
        DownloadManager.shared.foundDamaged(summary.id)
        keepPlace()
        playback.stop(leaving: false)
        self.playback = nil
        lastDetails = details
        details = nil
        isOffline = false
        guard Connection.isUp else { return fail(.damagedDownload) }
        Task { await load(context: context, autoplay: true) }
    }
    #endif

    /// What has gone wrong with its stream so far, on any route, and so what to do next.
    @ObservationIgnored private var recovery = StreamRecovery()
    @ObservationIgnored private var refreshing = false

    /// The stream went wrong while playing. Its links are fetched again first, and it carries on from
    /// the same moment; only if that doesn't help is another way of getting it tried.
    private func streamFailed(_ trouble: StreamWatch.Trouble) {
        #if !os(tvOS)
        if isOffline { return downloadFailed() }
        #endif
        guard !isOffline, !refreshing, let playback, let details, let route = details.route else { return }
        let time = playback.place
        let step = recovery.step(for: trouble, at: time, length: details.lengthSeconds, isFull: details.playsInFull)
        Log.playback.notice("stream \(trouble.rawValue, privacy: .public) at \(Int(time)) on \(route, privacy: .public): \(String(describing: step), privacy: .public)")
        switch step {
        case .finish: playback.finishHere()
        case .nextRoute: tryNextRoute()
        case .again(let wait, let plain): fetchAgain(playback, route: route, after: wait, plain: plain)
        }
    }

    /// Fresh links for the stream playing, after `wait` seconds and once there's a connection. A request that
    /// doesn't get through is made again: it says nothing of the video.
    private func fetchAgain(_ playback: PlaybackSession, route: String, after wait: Double, plain: Bool) {
        refreshing = true
        Task { [weak self] in
            defer { self?.refreshing = false }
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            for pause in [2.0, 5, 10, nil] {
                for _ in 0..<60 where !Connection.isUp { try? await Task.sleep(for: .seconds(1)) }
                guard let self, self.playback === playback, !playback.isStopped else { return }
                do {
                    NextVideo.shared.forget()
                    let fresh = try await YouTubeEngine.shared.video(self.summary.id, avoid: self.failedRoutes, route: route, fresh: true)
                    guard self.playback === playback else { return }
                    let source = try self.source(for: fresh)
                    source.isPlain = plain
                    return playback.refresh(with: source)
                } catch {
                    guard self.playback === playback else { return }
                    guard let pause, EngineTrouble.isConnection(error) else { return self.tryNextRoute() }
                    Log.playback.notice("stream not fetched again (\(error.logged, privacy: .public)); asking once more")
                    try? await Task.sleep(for: .seconds(pause))
                }
            }
        }
    }

    private func source(for details: VideoDetails) throws -> HLSSource {
        let picked = PlaybackPreferences.qualityHeight
        return try HLSSource(details: details, startHeight: picked == 0 ? (Connection.shared.isMobile && SpeedMeter.shared.estimate == nil ? 720 : 1080) : picked,
                             adaptsStart: picked == 0,
                             startsAtLeast: picked == 0 && !Connection.shared.isMobile && !Connection.shared.isLowData ? 720 : nil)
    }

    /// Reload on the next route, carrying on from the same point.
    private func tryNextRoute() {
        guard !isOffline else { return }
        guard let route = details?.route, !failedRoutes.contains(route), let context = loadContext else { return stoppedPartWay() }
        Log.playback.notice("route \(route, privacy: .public) failed for \(self.summary.id); trying the next one")
        failedRoutes.append(route)
        let wasPlaying = playback?.carriesOnPlaying ?? true
        keepPlace()
        playback?.stop(leaving: false)
        playback = nil
        lastDetails = details
        details = nil
        Task { await load(context: context, autoplay: wasPlaying) }
    }

    /// Loads it, once: the page showing a video and whatever started it (the next one, from the lock
    /// screen or in the background) may both ask, and then wait for the same load.
    func load(context: ModelContext, autoplay: Bool) async {
        while let running = loading {
            await running.value
            // Loaded; or it failed while the rest of the page was still coming, and another try is wanted.
            guard details == nil, problem == nil, !Task.isCancelled else { return }
            #if !os(tvOS)
            guard embedded == nil else { return }
            #endif
            // Over, whether or not whoever began it has had a turn to say so. (Waiting for something that's over
            // gives nobody a turn: asked again and again, it froze the app.)
            if loading == running { loading = nil }
        }
        let task = Task { await loadNow(context: context, autoplay: autoplay) }
        loading = task
        // A page that's left stops waiting, and its load with it, as before.
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if loading == task { loading = nil }
    }
    @ObservationIgnored private var loading: Task<Void, Never>?

    /// YouTube is turning this connection away for now (the bot check), rather than keeping this video to itself.
    var isRefusedForNow: Bool { wasRefused || details?.skippedRoutes.contains(where: EngineTrouble.isRefusal) == true }
    private var wasRefused = false
    /// Try Again: YouTube is asked whatever it said a moment ago.
    @ObservationIgnored private var asksAnyway = false

    private func fetchDetails() async throws -> VideoDetails {
        wasRefused = false
        if failedRoutes.isEmpty, Self.forcedRoute == nil, Self.avoidedRoutes.isEmpty, let ready = await NextVideo.shared.take(summary.id) { return ready }
        let details: VideoDetails
        do {
            details = try await YouTubeEngine.shared.video(summary.id, avoid: failedRoutes + Self.avoidedRoutes, route: Self.forcedRoute, embeds: NextVideo.embeds)
        } catch {
            if EngineTrouble.isRefusal(error.localizedDescription) { EngineRest.videos.refused() }
            throw error
        }
        EngineRest.videos.heard(full: details.playsInFull, skipped: details.skippedRoutes)
        if !details.skippedRoutes.isEmpty {
            Log.playback.notice("route \(details.route ?? "-", privacy: .public) for \(self.summary.id), passed over \(Log.clean(details.skippedRoutes.joined(separator: "; ")), privacy: .public)")
        }
        return details
    }

    private func loadNow(context: ModelContext, autoplay: Bool) async {
        // Found on a Shorts shelf or link: known as a Short before it plays.
        if summary.isShort == true { ShortVideos.note([summary.id]) }
        guard details == nil else { return }
        #if !os(tvOS)
        guard embedded == nil else { return }  // already playing in YouTube's player
        #endif
        loadContext = context
        // Once per video: a reload (another stream route, a SharePlay hand-off) isn't the video being opened again.
        if !announcedOpening {
            announcedOpening = true
            carriesAudioOnly = AudioOnlyCarry.shared.opening(summary.id)
            TasteSignals.came(to: summary.id, by: FoundBy.how(summary))
            TastePassedOver.opened(summary.id)
            PlayQueue.shared.opening(summary.id, asPlayed: summary.asPlayed == true) { context.playable($0) }
            // Autoplay chooses by what has played and what the library says (read now, off the main thread).
            AutoplayMemory.shared.note(summary)
            AutoplayMemory.shared.refreshLibrary()
        }
        #if !os(tvOS)
        let download = DownloadManager.shared.item(summary.id)
        let package = DownloadManager.shared.localPackage(for: summary.id)
        #endif
        async let extrasTask = try? YouTubeEngine.shared.watchExtras(summary.id)
        #if DEBUG
        // `--demo-refusal now|embed|owner`: what's said when YouTube refuses, without asking it.
        if let refusal = DemoLaunch.value("--demo-refusal") {
            extras = await extrasTask
            fail(["now": .refusedForNow, "embed": .refusedAndNotEmbeddable, "owner": .onlyOnYouTube][refusal] ?? .refused)
            return
        }
        #endif
        do {
            let details: VideoDetails
            #if !os(tvOS)
            if let package, let saved = download?.details {
                details = saved
                isOffline = true
                #if DEBUG
                print("[downloads] playing offline copy at \(package.lastPathComponent)")
                #endif
            } else {
                #if DEBUG
                if Self.demoEmbedded, DemoLaunch.value("--demo-embedded") == "bare" { throw RefusedForNow() }
                #endif
                // (What was fetched before the refusal still plays: see `NextVideo`.)
                if EngineRest.skipsAsking(isRefused: EngineRest.videos.isRefused(), isAskedFor: asksAnyway || Self.forcedRoute != nil,
                                          hasTitle: !summary.title.isEmpty, hasPlayer: NextVideo.embeds), !NextVideo.shared.has(summary.id) {
                    Log.playback.notice("YouTube refused a moment ago: \(self.summary.id) goes straight to its own player")
                    throw RefusedForNow()
                }
                details = try await fetchDetails()
            }
            #else
            details = try await fetchDetails()
            #endif
            try Task.checkCancellation()
            #if !os(tvOS)
            if !isOffline, Self.forcedRoute == nil, Self.demoEmbedded || ["ios", "tv"].contains(details.route ?? "") {
                // These streams stop about a minute in (YouTube serves them in full only to its own
                // apps, as with videos made for children): YouTube's own player plays it instead.
                self.details = details
                startEmbedded(context: context, autoplay: autoplay)
            } else {
                try startSession(details, context: context, autoplay: autoplay, package: package)
            }
            #else
            try startSession(details, context: context, autoplay: autoplay)
            #endif
            PlayQueue.shared.started(summary.id)
            // With its real title and channel (a video opened from a link arrives with neither).
            AutoplayMemory.shared.note(VideoSummary(id: summary.id, title: details.title, author: details.author, channelId: details.channelId,
                                                    duration: nil, thumbnail: nil, views: nil, published: nil), music: isMusic)
            #if !os(tvOS)
            if playback != nil, isVisible || NowPlaying.shared.model === self { NowPlaying.shared.adopt(self) }
            #endif
            UnavailableVideos.shared.cleared(summary.id)
        } catch {
            // Left, or another video chosen, before it had loaded: there's nothing to say or play.
            guard !Task.isCancelled else { return }
            wasRefused = error is RefusedForNow || EngineTrouble.isRefusal(error.localizedDescription)
            #if !os(tvOS)
            // Refused (the bot check, a video YouTube won't serve to other players): YouTube's own
            // player is tried before giving up. Offline it fails too, and says so.
            let problem = error is RefusedForNow ? .refusedForNow : PlaybackProblem(error, afterStreamFailure: !failedRoutes.isEmpty)
            if problem.triesYouTubePlayer, !isOffline {
                startEmbedded(context: context, autoplay: autoplay)
                PlayQueue.shared.started(summary.id)
            } else {
                fail(problem)
            }
            #else
            fail(PlaybackProblem(error, afterStreamFailure: !failedRoutes.isEmpty))
            #endif
        }
        var loaded = await extrasTask
        loaded?.fill(description: details?.description, tag: await VideoKinds.known(summary.id, channelId: channelId))
        radioPending = loaded?.category == "Music" && !isOffline
        extras = loaded
        if radioPending { radioPending = wantsRadio }
        // What YouTube says this is (a song, a podcast episode, its category), for the watch log.
        if let extras { remember(extras) }
        ChannelAvatars.shared.learned(channelId, avatar: extras?.channelAvatar)
        #if !os(tvOS)
        // Offline: what was saved with the download. Online, the saved copy is kept up to date.
        if let loaded { DownloadManager.shared.refreshed(loaded, for: summary.id) } else { extras = download?.extras }
        #endif
        if let extras {
            AudioOnlyCarry.shared.offers(extras.related, after: summary.id, songs: false)
            carryOnAsBefore()
            playback?.setInfo(description: extras.description)
            #if os(tvOS)
            Task { [id = summary.id] in if let votes = await ReturnYouTubeDislike.votes(for: id) { playback?.setVotes(votes) } }
            #endif
            playback?.setChapters(extras.chapters)

        }
        // Collaboration videos come without an owner avatar; use the saved one for followed channels.
        if let channelId, let saved = context.subscription(for: channelId) { fallbackAvatar = saved.avatarURL }
        // Last, and on its own: nothing on the page waits for it.
        Task {
            // (A song by its title and channel has its radio first. For anything else, what YouTube calls it may show
            // it to be one after all.)
            let isSongAlready = isMusic && !carriesAudioOnly
            if !isSongAlready { await askCategory() }
            await loadRadio()
            await findOnAppleMusic()
            if isSongAlready { await askCategory() }
        }
    }

    private func remember(_ extras: WatchExtras) {
        VideoKinds.remember(extras.kind, for: summary.id)
        if let details, let kind = extras.kind(of: details) { YouTubeEngine.shared.keep(kind, of: summary.id) }
    }

    /// What YouTube files the video under, asked when nothing else says, and only of one that's stayed with: at once
    /// if it could be a song, else a little into it.
    private func askCategory() async {
        guard let details, !details.isLive, !isOffline, let extras, extras.category == nil, !extras.isPodcast else { return }
        let words = Set((details.tags ?? []).flatMap { $0.lowercased().split(separator: " ") })
        let maySing = (details.lengthSeconds ?? 0) < 12 * 60 && !words.isDisjoint(with: ["music", "song", "songs", "lyrics", "cover", "remix", "ost", "soundtrack", "karaoke"])
        // (Whether it goes on as sound alone waits on this.)
        if !maySing, !carriesAudioOnly { try? await Task.sleep(for: .seconds(20)) }
        guard isVisible || NowPlaying.shared.model === self, let category = await YouTubeEngine.shared.category(of: summary.id) else { return }
        self.extras?.category = category
        if let extras = self.extras { remember(extras) }
        carryOnAsBefore()
    }

    /// Come to from a song playing as sound alone: another song goes on as sound too, and anything else has its picture.
    private func carryOnAsBefore() {
        guard carriesAudioOnly, failedRoutes.isEmpty, details?.isLive == false, extras?.category != nil || isMusic, AudioOnlyCarry.shared.current == summary.id else { return }
        playback?.carryAudioOnly(isMusic: isForListening)
    }

    /// The summary with the loaded title filled in (deep links and SharePlay joins start without one).
    var shareSummary: VideoSummary {
        VideoSummary(id: summary.id, title: title, author: author.isEmpty ? nil : author, channelId: channelId,
                     duration: summary.duration, thumbnail: summary.thumbnail, views: summary.views, published: summary.published)
    }

    private(set) var fallbackAvatar: String?
    var channelAvatar: String? { extras?.channelAvatar ?? fallbackAvatar }
}

#if os(tvOS)

/// A video's artwork behind the Apple TV player: the same picture, at the same size, as
/// its card, so it's already loaded and draws in the very first frame (never a black screen first).
private struct TVArtwork: View {
    let videoId: String

    /// Sizes the app shows a video's picture at on Apple TV (cards, the Home hero, this page), best first.
    private static let shown: [(name: String, maxPixels: Int)] = [
        ("maxresdefault", 1920), ("hq720", 1000), ("maxresdefault", 1280), ("hqdefault", 1000), ("hqdefault", 160),
    ]

    /// Whichever of those is already in memory, read synchronously.
    private var alreadyLoaded: CGImage? {
        for size in Self.shown {
            if let url = URL(string: "https://i.ytimg.com/vi/\(videoId)/\(size.name).jpg"),
               let image = ImageCache.shared.cached(url, maxPixels: size.maxPixels) { return image }
        }
        return nil
    }

    var body: some View {
        if let image = alreadyLoaded {
            Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
        } else {
            RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(videoId)/hq720.jpg"), maxPixels: 1000,
                        fallback: URL(string: "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg")) { Color(white: 0.08) }
        }
    }
}

/// tvOS (HIG: Playing video): playback starts at once, in full screen. The system's player has everything about the
/// video in its own panels, and leaving it goes back to where the video was started from.
struct WatchView: View {
    let summary: VideoSummary

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var model: WatchModel
    /// The player has drawn its first frame (see the artwork behind it).
    @State private var firstFrameShown = false
    @State private var showPlayer = true

    /// Bumped to load the same video again.
    @State private var reloads = 0

    private func retry() {
        model.prepareRetry()
        reloads += 1
    }

    init(summary: VideoSummary) {
        self.summary = summary
        // Full screen from Picture in Picture: the same video, same player.
        _model = State(initialValue: NowPlaying.shared.tvModel(for: summary))
    }

    var body: some View {
        // (Nothing here but the video's artwork: the player covers it, and leaving that leaves this.)
        Color.clear
        .background {
            TVArtwork(videoId: model.summary.id)
                .overlay { LinearGradient(stops: [.init(color: .black.opacity(0.1), location: 0.2), .init(color: .black.opacity(0.9), location: 1)], startPoint: .top, endPoint: .bottom) }
                .ignoresSafeArea()
        }
        // Leaving the player (Back, or the system closing it) leaves this page too: Back returns to where
        // the video was started from, in one step.
        .fullScreenCover(isPresented: $showPlayer, onDismiss: {
            if model.playback?.isInPictureInPicture == true {
                // Shrunk into the corner: it keeps playing there while you browse.
                NowPlaying.shared.keepForPictureInPicture(model)
                NowPlaying.shared.follow(model, context: context)
            } else if SharePlayModel.shared.isWatching(model.summary.id) {
                // (Watched together, leaving is this device's alone: it isn't paused for everyone.)
                model.playback?.leave()
            } else {
                model.playback?.pause()
            }
            withTransaction(Self.instant) { dismiss() }
        }) {
            ZStack {
                // Nothing of the page behind ever shows through.
                Color.black.ignoresSafeArea()
                // The video's artwork until its first frame is drawn (the player's own background is
                // clear), rather than a black screen while the stream starts.
                // Gone once the first frame is drawn: a picture that doesn't fill the screen then has
                // black around it, as in Apple's own player, not the blurred artwork. Back while Audio
                // Only plays, coming into focus as the picture goes.
                if !firstFrameShown || model.playback?.isAudioOnly == true {
                    TVArtwork(videoId: model.summary.id)
                        .overlay(Color.black.opacity(0.35))
                        .blur(radius: 18)
                        .ignoresSafeArea()
                        .transition(.softFocus)
                }
                if let playback = model.playback {
                    PlayerView(session: playback, onClose: {
                        // Back cuts straight to where the video was started from: the player and this
                        // page go in the same instant, rather than one sliding away after the other.
                        withTransaction(Self.instant) { showPlayer = false }
                    }, onFirstFrame: {
                        withAnimation(.easeOut(duration: 0.3)) { firstFrameShown = true }
                    }).ignoresSafeArea()
                } else if let problem = model.problem {
                    EmptyPage(problem.title, symbol: problem.symbol, problem.message) {
                        if problem.canRetry { Button("Try Again", systemImage: "arrow.clockwise") { retry() }.actionButtonStyle(prominent: .metubeRed) }
                    }
                } else {
                    ProgressView()  // black screen + centered spinner (HIG)
                }
            }
        }
        .task(id: "\(model.summary.id)#\(reloads)") { await model.load(context: context, autoplay: true) }
        // The connection it was waiting for is back.
        .onChange(of: Connection.shared.isConnected) { _, isUp in if isUp, model.waitsForConnection { retry() } }
        // Near the end the player offers what's next (`TVUpNextProposal`). It's told what that is, and
        // again whenever that changes (more of Up Next loaded, Autoplay switched in its bar).
        .onChange(of: upNextKey, initial: true) { offerUpNext() }
        .onChange(of: model.playback?.finishedCount) { _, count in
            // A video too short to be offered anything ahead of its end goes straight on (Autoplay or the
            // queue), unless Cancel was chosen; the one that ended is where Back goes.
            guard (count ?? 0) > 0, model.playback?.declinedUpNext != true, let next = model.follows else { return }
            playNext(next)
        }
        // It can't play, and was the next of several: on to the one after it.
        .onChange(of: model.passedOver) { _, count in if count > 0, let next = model.follows { playNext(next) } }
        // Something else was asked for from outside the app (the Top Shelf, Siri).
        .onChange(of: showPlayer, initial: true) { _, up in NowPlaying.shared.isPlayerUp = up }
        // Someone watching together went to another video: in this same player.
        .onChange(of: SharePlayModel.shared.openRequests) {
            guard showPlayer, let video = SharePlayModel.shared.sharedVideo, video.id != model.summary.id else { return }
            NowPlaying.shared.played(from: model.shareSummary, to: video)
            step(to: video)
        }
        .onChange(of: NowPlaying.shared.closeRequests) { withTransaction(Self.instant) { showPlayer = false } }
        // The video showing is what "this" means to Siri.
        .onScreenVideo(id: model.summary.id, title: model.title)
        // Back and Forward in the player's bar, for the video playing and as the lists change.
        .onChange(of: stepsKey, initial: true) { attachSteps() }
        // Presenting the player covers this page (which fires onDisappear): only leave for real.
        .onDisappear {
            if !showPlayer, model.playback?.isInPictureInPicture != true {
                model.playback?.leave()
                model.playback?.detachPage()
            }
        }
        // (Let go while the page was away: given again now it's back.)
        .onAppear {
            offerUpNext()
            attachSteps()
        }
    }

    @State private var autoplayRevision = 0

    private var upNextKey: String {
        "\(model.playback.map { ObjectIdentifier($0).hashValue } ?? 0)|\(model.upNext?.id ?? "")|\(model.follows != nil)|\(model.upNextList.map(\.id).hashValue)|\(PlayQueue.shared.revision)|\(autoplayRevision)"
    }

    private func offerUpNext() {
        guard let session = model.playback else { return }
        session.autoplayChanged = { autoplayRevision += 1 }
        // Autoplay off and nothing queued: what's next is still suggested, at the end.
        let autoplays = model.follows != nil
        session.saved = model.shareSummary
        // (What's queued and the rest of the playlist come before what Autoplay would find.)
        let coming = PlayQueue.shared.lined(after: model.summary.id) + model.upNextList
        guard let next = model.upNext ?? coming.first(where: { $0.id != model.summary.id }) else { session.upNext = nil; session.nextVideos = []; return }
        var seen: Set<String> = [next.id, model.summary.id]
        let others = coming.filter { seen.insert($0.id).inserted }
        session.nextVideos = [next] + others.prefix(24)
        session.upNext = PlaybackSession.UpNext(video: next, others: Array(others.prefix(4)), autoplays: autoplays, play: { video in playNext(video) },
                                                closed: { [weak session] in session?.proposalShowing = false })
    }

    /// The next video in this same player; the one playing now is where Back goes.
    private func playNext(_ video: VideoSummary) {
        NowPlaying.shared.played(from: model.shareSummary, to: video)
        model.carryUpNext(to: video)
        step(to: video)
    }

    /// Changes when the video playing does, or whether there's anywhere to go back or forward to.
    private var stepsKey: String {
        "\(model.playback.map { ObjectIdentifier($0).hashValue } ?? 0)|\(NowPlaying.shared.backVideos.isEmpty)|\(NowPlaying.shared.forwardVideos.isEmpty)"
    }

    private func attachSteps() {
        guard let session = model.playback else { return }
        session.stepBack = NowPlaying.shared.backVideos.isEmpty ? nil : {
            if let video = NowPlaying.shared.takeBack(from: model.shareSummary) { step(to: video) }
        }
        session.stepForward = NowPlaying.shared.forwardVideos.isEmpty ? nil : {
            if let video = NowPlaying.shared.takeForward(from: model.shareSummary) { step(to: video) }
        }
    }

    /// Another video in the same player: this one stops (keeping its place) and that one loads.
    private func step(to video: VideoSummary) {
        model.playback?.stop()
        // (Its artwork until its own first frame, not black.)
        firstFrameShown = false
        model = WatchModel(summary: video)
    }

    private static var instant: Transaction {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        return transaction
    }
}

#else

struct WatchView: View {
    let summary: VideoSummary

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    #if os(macOS)
    @Environment(FloatingSidebar.self) private var sidebarPanel: FloatingSidebar?
    #endif
    @State private var model: WatchModel
    @State private var showUpNext = false
    @State private var counted = false
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The lists are beside the video, in view with it.
    @State private var hasPanelBeside = false
    /// The video's comments, wherever on the page they are.
    @State private var comments: CommentsFeed?
    /// The page is scrolled down: something is under the toolbar.
    @State private var isScrolled = false
    /// The list in the panel beside the video.
    @State private var tab = WatchTab.next
    /// The page's own sizes, grown and shrunk with the reader's text size.
    @ScaledMetric(relativeTo: .title2) private var titleScale: CGFloat = 1
    @ScaledMetric(relativeTo: .subheadline) private var detailScale: CGFloat = 1
    #if os(iOS)
    /// How far the page has been pulled down past its top (iPhone), for pull-down-to-minimise.
    @State private var pullDistance: CGFloat = 0
    #endif
    /// Bumped to load the page again (after a SharePlay hand-off stopped its player).
    @State private var reloads = 0
    #if os(iOS)
    @State private var phoneFullScreen = false
    /// The full-screen cover is turned to landscape; until then its picture stays hidden, so the turn
    /// shows plain black rather than a sideways player.
    @State private var fullScreenTurned = false
    #endif
    private let queue = PlayQueue.shared
    private static let appleMusicSetting = WatchedSetting(AppleMusic.enabledKey, default: true)
    private var appleMusic: Bool { Self.appleMusicSetting.value }
    #if os(macOS)
    @State private var isOnScreen = false
    @Environment(\.pageRoute) private var route
    @Environment(\.windowHistory) private var windowHistory
    /// The videos this page has shown, for the window's Back and Forward.
    @State private var playedHere: Set<String> = []
    private var history: WindowHistory? { windowHistory ?? WindowHistory.current }
    /// How many pages deep in the window it was opened.
    @State private var depth: Int?

    /// The player fills the window, over the page.
    private var fillsWindow: Bool { appState.playerFullScreen && isOnScreen && (model.playback != nil || model.embedded != nil || isLoadingVideo) }

    /// On top of the window's pages (the same video can be open further down as well).
    private var isInFront: Bool {
        guard let route, let history else { return true }
        return history.front == route && (depth == nil || depth == history.depth)
    }
    #endif
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.videoTransition) private var videoTransition
    @Environment(\.minimizeVideo) private var minimizeVideo
    /// iPhone: the description opens as a sheet from "more" under the title.
    @State private var showDescription = false
    #endif

    init(summary: VideoSummary) {
        self.summary = summary
        // The playing video, if this page is for it (opened from the mini player), else a new one.
        _model = State(initialValue: NowPlaying.shared.model(for: summary))
    }

    var body: some View {
        // A ZStack, not a Group: the lifecycle modifiers below must attach once to the page, not to
        // whichever branch is showing (switching branches would fire onDisappear mid-page).
        ZStack {
            #if os(macOS)
            // The page stays under full screen, unseen: left, it's where it was, with its description as
            // open and its comments as loaded.
            page.returnsOnCollapse()
                .opacity(fillsWindow ? 0 : 1)
                .allowsHitTesting(!fillsWindow)
                .accessibilityHidden(fillsWindow)
            if fillsWindow {
                // Full screen: the window itself goes full screen (native animation) showing only the player.
                GeometryReader { geo in
                    if let playback = model.playback {
                        GlassPlayer(session: playback, channelName: model.author, isFullScreen: true, title: model.title,
                                    safeInsets: geo.safeAreaInsets, video: model.shareSummary,
                                    onExitFullScreen: { setFullScreen(false) }, onToggleFullScreen: { setFullScreen(false) }, onNext: skipToNext,
                                    onBack: goBack, onForward: goForward)
                            .overlay { upNextOverlay }
                            .ignoresSafeArea()
                    } else if let embedded = model.embedded {
                        ZStack {
                            Color.black
                            EmbeddedPlayerView(playback: embedded, rank: .fullScreen).accessibilityHidden(true)
                            EmbeddedMacControls(playback: embedded, video: model.shareSummary, isFullScreen: true, title: model.title, channelName: model.author, safeInsets: geo.safeAreaInsets,
                                                onToggleFullScreen: { setFullScreen(false) }, onNext: skipToNext, onBack: goBack, onForward: goForward)
                        }
                        // (The page's own keys are under this, and don't hear of them.)
                        .onKeyPress(phases: .all) { press in
                            if press.key == .escape {
                                if press.phase == .down { setFullScreen(false) }
                                return .handled
                            }
                            return embedded.handle(press, fullScreen: { setFullScreen(false) })
                        }
                        .overlay { upNextOverlay }
                        .ignoresSafeArea()
                    } else {
                        // The next video on its way: full screen stays, rather than the page showing for a moment.
                        loadingFullScreen
                    }
                }
                .transition(.opacity)
            }
            #else
            page.returnsOnCollapse()
            #endif
        }
        // The video showing is what "this" means to Siri while the page is up, and (iPhone, iPad and
        // Mac) what Handoff offers your other devices.
        .background { WatchingActivity(model: model) }
        // A time written in the description or a comment jumps there.
        .environment(\.seekInVideo, SeekInVideo(videoId: model.summary.id) { [model] seconds in model.seek(to: seconds) })
        #if os(iOS)
        // iPhone width: the video and its title are the page, with no bars; the player has its own close
        // button. iPad width: the system's bar stays, so its back button is the way out (the player there
        // has none, and without the bar there was no way to leave).
        .toolbar(isCompact ? .hidden : .visible, for: .navigationBar)
        .toolbar(isCompact ? .hidden : .automatic, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .zoomDestination(id: summary.id, in: videoTransition)
        #else
        .navigationTitle(model.title)
        // The title is large right under the video; the toolbar keeps just its buttons.
        .toolbar(removing: .title)
        .toolbar(appState.playerFullScreen && isOnScreen ? .hidden : .automatic, for: .windowToolbar)
        // (With no title in it, this keeps the window's search at the far end.)
        .toolbar { ToolbarSpacer(.flexible) }
        // (The green button or ⌃⌘F makes just the window full screen, page and all; only the player's
        // own button fills it with the video.)
        // It can't play here: back to the page, which says why.
        .onChange(of: appState.playerFullScreen && isOnScreen && model.playback == nil && model.embedded == nil && !isLoadingVideo) { _, stuck in
            if stuck { setFullScreen(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            // (Two windows: only the one this page's player fills.)
            if let left = note.object as? NSWindow, let mine = appState.playerWindow, left !== mine { return }
            appState.windowFullScreenForPlayer = false
            guard appState.playerFullScreen else { return }
            withAnimation(.soft) { appState.playerFullScreen = false }
        }
        #endif
        // Player keys also work while focus is elsewhere on the page (but not while typing).
        .onKeyPress(phases: .all) { press in
            if let playback = model.playback { return playback.handle(press) }
            #if os(iOS)
            return model.embedded?.handle(press, fullScreen: { setPhoneFullScreen(!phoneFullScreen) }) ?? .ignored
            #else
            return model.embedded?.handle(press) ?? .ignored
            #endif
        }
        .onAppear { pageAppeared() }
        .onDisappear { pageDisappeared() }
        #if os(macOS)
        // A page opened over this one doesn't make it disappear here: the window's place says so.
        .onChange(of: isInFront, initial: true) { _, inFront in
            if inFront, depth == nil { depth = history?.depth }
            if inFront { pageAppeared() } else if depth != nil { pageDisappeared() }
        }
        #endif
        // ⌘R: a video that couldn't play, or that's in YouTube's own player, is tried again from the
        // start of the routes (a video playing in KoTube's player is left playing).
        .reloadsOnRequest { retryIfNotPlayingHere() }
        // The connection it was waiting for is back.
        .onChange(of: Connection.shared.isConnected) { _, isUp in if isUp, model.waitsForConnection { retryIfNotPlayingHere() } }
        #if os(macOS)
        // The window's Back and Forward step through the videos played here first.
        .onChange(of: [NowPlaying.shared.backVideos.last?.id, NowPlaying.shared.forwardVideos.last?.id, model.summary.id, isOnScreen ? "on" : nil], initial: true) {
            guard isOnScreen else { return }
            history?.stepsFor = summary.id
            // (Only this page's own: past the first of them, Back is the page before this one.)
            history?.pageBack = NowPlaying.shared.stepsBack(onPageOf: playedHere, from: model.summary.id) ? goBack : nil
            history?.pageForward = NowPlaying.shared.stepsForward(onPageOf: playedHere, from: model.summary.id) ? goForward : nil
        }
        .onChange(of: model.summary.id, initial: true) { _, id in playedHere.insert(id) }
        #endif
        #if os(iOS)
        // Something else asked for from outside (a notification, a widget, Siri): out of full screen, or it opens behind it.
        .onChange(of: DeepLinkRouter.shared.serial) {
            guard phoneFullScreen else { return }
            if case .video(let id, _, _)? = DeepLinkRouter.shared.latest, id == model.summary.id { return }
            setPhoneFullScreen(false)
        }
        // Told to the video layer, which can't be pulled closed while it's so (see RootView).
        .onChange(of: isLoadingVideo, initial: true) { _, loading in NowPlaying.shared.pageLoading = loading }
        .onDisappear { NowPlaying.shared.pageLoading = false }
        #endif
        .houseLights(.video(model.summary.id), isDown: model.playback?.isPlaying ?? model.embedded?.isPlaying ?? false)
        .task(id: "\(model.summary.id)#\(reloads)") { await model.load(context: context, autoplay: true) }
        .onChange(of: model.playback?.finishedCount) { _, count in
            guard (count ?? 0) > 0, model.follows != nil, NowPlaying.shared.model === model, !NowPlaying.shared.goesStraightOn else { return }
            withAnimation(.soft) { showUpNext = true }
        }
        .onChange(of: model.embedded?.endedCount) { _, count in
            guard (count ?? 0) > 0, model.follows != nil, NowPlaying.shared.model === model, !NowPlaying.shared.goesStraightOn else { return }
            withAnimation(.soft) { showUpNext = true }
        }
        // The card goes when there's nothing to go to, or when you start watching again.
        .onChange(of: model.follows?.id) { _, next in if next == nil { showUpNext = false } }
        // The lock screen's or mini player's Next changed the video while this page is showing: follow it.
        .onChange(of: NowPlaying.shared.changedOutsidePages) {
            guard counted, let playing = NowPlaying.shared.model, playing !== model else { return }
            showUpNext = false
            model.embedded?.pause()
            withAnimation(.soft) { model = playing }
        }
        .onChange(of: model.playback?.isPlaying ?? model.embedded?.isPlaying) { _, playing in if playing == true { showUpNext = false } }
        .onChange(of: model.passedOver) { _, count in
            guard count > 0, counted, NowPlaying.shared.model !== model, let next = model.follows else { return }
            play(next)
        }
        .onChange(of: model.wantsReload) { _, count in if count > 0, model.show() { reloads += 1 } }
        #if os(iOS)
        .fullScreenCover(isPresented: $phoneFullScreen) {
            GeometryReader { geo in
            ZStack {
                Color.black
                if let playback = model.playback {
                    GlassPlayer(session: playback, channelName: model.author, isFullScreen: true, title: model.title,
                                safeInsets: geo.safeAreaInsets, video: model.shareSummary,
                                onExitFullScreen: { setPhoneFullScreen(false) }, onToggleFullScreen: { setPhoneFullScreen(false) }, onNext: skipToNext,
                                onBack: goBack, onForward: goForward)
                        .overlay { upNextOverlay }
                        .opacity(fullScreenTurned ? 1 : 0)
                        .animation(.easeOut(duration: 0.18), value: fullScreenTurned)
                } else if let embedded = model.embedded {
                    ZStack {
                        EmbeddedPlayerView(playback: embedded, rank: .fullScreen)
                            .padding(.leading, geo.safeAreaInsets.leading)
                            .padding(.trailing, geo.safeAreaInsets.trailing)
                        EmbeddedControls(playback: embedded, video: model.shareSummary, isFullScreen: true, safeInsets: geo.safeAreaInsets, title: model.title,
                                         onNext: skipToNext,
                                         onToggleFullScreen: { setPhoneFullScreen(false) })
                    }
                    // (The page's own keys are under this, and don't hear of them.)
                    .onKeyPress(phases: .all) { press in
                        if press.key == .escape {
                            if press.phase == .down { setPhoneFullScreen(false) }
                            return .handled
                        }
                        return embedded.handle(press, fullScreen: { setPhoneFullScreen(false) })
                    }
                    .overlay { upNextOverlay }
                    .opacity(fullScreenTurned ? 1 : 0)
                    .animation(.easeOut(duration: 0.18), value: fullScreenTurned)
                } else {
                    // The next video on its way, with the way out there all the same.
                    ProgressView().controlSize(.large).tint(.white)
                    VStack {
                        HStack {
                            Spacer()
                            Button { setPhoneFullScreen(false) } label: {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .font(.system(size: 17, weight: .semibold))
                                    .frame(width: 44, height: 44)
                                    .contentShape(.circle)
                            }
                            .buttonStyle(.bouncy)
                            .foregroundStyle(.white)
                            .glassEffect(.overPicture.interactive(), in: .circle)
                            .accessibilityLabel("Exit Full Screen")
                        }
                        Spacer()
                    }
                    .padding(16)
                    .padding(geo.safeAreaInsets)
                }
            }
            .ignoresSafeArea()
            }
            // It can't play: back to the page, which says why.
            .onChange(of: model.problem != nil, initial: true) { _, stuck in if stuck { setPhoneFullScreen(false) } }
            // A vertical video after a wide one, or the other way round: the screen turns for it.
            .onChange(of: model.playback.map { $0.aspectRatio < 1 }) { _, vertical in
                if let vertical { Orientation.setFullScreen(true, vertical: vertical) }
            }
            .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { landscape in
                if landscape || UIDevice.current.userInterfaceIdiom != .phone { fullScreenTurned = true }
            }
            .onAppear {
                // A vertical video (a Short) fills the screen upright; nothing to turn.
                let vertical = (model.playback?.aspectRatio ?? 16.0 / 9.0) < 1
                fullScreenTurned = vertical || UIDevice.current.userInterfaceIdiom != .phone
                Orientation.setFullScreen(true, vertical: vertical)
                // If the turn never reports (it should), don't leave the picture hidden.
                Task { try? await Task.sleep(for: .milliseconds(800)); fullScreenTurned = true }
            }
            .onDisappear { Orientation.setFullScreen(false) }
            // Nothing over the picture: no clock or battery, and the home indicator dimmed.
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
        }
        #endif
        #if os(iOS)
        .sheet(isPresented: $showDescription) { descriptionSheet }
        .onChange(of: model.summary.id) { showDescription = false }
        #endif
        .feels(.tap, trigger: model.summary.id)
        .feels(.done, trigger: queue.revision)
    }

    /// Counted once per visit, so a repeated onAppear/onDisappear from SwiftUI can't unbalance it.
    private func pageAppeared() {
        guard !counted else { return }
        counted = true
        #if DEBUG
        // `--demo-next <seconds>`: the next video, after that long (Back then has somewhere to go).
        // `--demo-next-times <count>`: and again. `--demo-skips <count>`: skipping about in each first.
        if let wait = DemoLaunch.value("--demo-next").flatMap(Double.init), DemoLaunch.value("--demo-video") == model.summary.id {
            let times = DemoLaunch.value("--demo-next-times").flatMap(Int.init) ?? 1, skips = DemoLaunch.value("--demo-skips").flatMap(Int.init) ?? 0
            Task { @MainActor in
                for _ in 0..<times {
                    try? await Task.sleep(for: .seconds(wait))
                    for skip in 0..<skips {
                        model.playback?.skip(by: skip % 3 == 2 ? -5 : 5)
                        try? await Task.sleep(for: .milliseconds(350))
                    }
                    skipToNext?()
                }
            }
        }
        #if os(macOS)
        // `--demo-fill-window <seconds>`: the full-screen player, in the window as it is, then the page again after as long.
        if let wait = DemoLaunch.value("--demo-fill-window").flatMap(Double.init), DemoLaunch.value("--demo-video") == model.summary.id {
            Task { @MainActor in
                for on in [true, false] {
                    try? await Task.sleep(for: .seconds(wait))
                    withAnimation(.soft) { appState.playerFullScreen = on }
                }
            }
        }
        #endif
        // `--demo-full-screen-flip <seconds>`: full screen on and off a few times, to watch the change.
        if let every = DemoLaunch.value("--demo-full-screen-flip").flatMap(Double.init), DemoLaunch.value("--demo-video") == model.summary.id {
            Task { @MainActor in
                for _ in 0..<6 {
                    try? await Task.sleep(for: .seconds(every))
                    #if os(macOS)
                    setFullScreen(!appState.playerFullScreen)
                    #elseif os(iOS)
                    setPhoneFullScreen(!appState.playerFullScreen)
                    #endif
                }
            }
        }
        #endif
        #if os(macOS)
        isOnScreen = true
        #endif
        appState.immersiveScreens += 1
        NowPlaying.shared.pageAppeared()
        // Come back to, and the group watching together has gone on to another video since: this page shows that one, rather than taking
        // everyone back to its own.
        if model.wasOpened, let playing = NowPlaying.shared.model, playing !== model, playing.hasPlayer, SharePlayModel.shared.isWatching(playing.summary.id) { model = playing }
        // Come back to: the video come back from stops, rather than playing on until this one has loaded.
        if model.hasPlayer, let other = NowPlaying.shared.model, other !== model { other.pausePlayer() }
        if model.show() { reloads += 1 }
        // (Left aside while this page was: with the others again.)
        if let embedded = model.embedded, embedded.isReady, embedded.together == nil { SharePlayModel.shared.register(embedded: embedded) }
        // Back on an older page: its video becomes the one playing again.
        if model.hasPlayer { NowPlaying.shared.adopt(model) }
    }

    private func pageDisappeared() {
        #if os(iOS)
        if phoneFullScreen { return }  // covered by its own full-screen player, not left
        #endif
        guard counted else { return }
        counted = false
        #if os(macOS)
        isOnScreen = false
        if appState.playerFullScreen {
            setFullScreen(false)
            // The exit notification is heard by the page in front, which this no longer is: reset here.
            appState.playerFullScreen = false
        }
        // (A page in front by now has set its own.)
        if history?.stepsFor == summary.id { history?.clearSteps() }
        #endif
        appState.immersiveScreens -= 1
        NowPlaying.shared.pageDisappeared()
        model.hide()
    }

    /// Tries the video again in KoTube's own player: after it couldn't play, or when it's playing in
    /// YouTube's (Retry on that note, or ⌘R). Nothing for one already playing here.
    private func retryIfNotPlayingHere() {
        guard model.problem != nil || model.embedded != nil else { return }
        model.prepareRetry()
        reloads += 1
    }

    /// Plays `video` on this same page (queue, autoplay, Play Now): no pile of pages. The video it
    /// replaces is where Back goes (unless this is Back or Forward itself, which keep their own lists).
    private func play(_ video: VideoSummary, stepping: Bool = false) {
        // (The same one again, as a playlist of one on repeat has it: loaded afresh, not by its ID alone.)
        if video.id == model.summary.id { reloads += 1 }
        if !stepping {
            NowPlaying.shared.played(from: model.shareSummary, to: video)
            model.carryUpNext(to: video)
        }
        showUpNext = false
        model.retire()
        let next = WatchModel(summary: video)
        // (Picked where one couldn't play: what that silenced carries on once this is left, if this can't either.)
        next.silenced = model.silenced
        withAnimation(.soft) { model = next }
    }

    @ViewBuilder private var page: some View {
        if isCompact {
            // iPhone: the player stays pinned under the status bar and only the page
            // below it scrolls, so the video never slides away or under the clock.
            VStack(spacing: 0) {
                player
                    .background(Color.black.ignoresSafeArea(edges: [.top, .horizontal]))
                    .zIndex(1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        infoColumn()
                        lists(own: false).padding(.horizontal, Layout.pagePadding)
                    }
                    .padding(.top, 16)
                    .padding(.bottom, 32)
                }
                .scrollIndicators(.hidden)
                #if os(iOS)
                // Pulling the page down past its top (the video stays pinned above) also shrinks the video.
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                    pullDistance = -offset
                }
                .onScrollPhaseChange { old, new in
                    if old == .interacting, new != .interacting, pullDistance > 70 { minimizeVideo?() }
                }
                #endif
            }
        } else {
            regularPage
        }
    }

    /// Mac and iPad. Default, wide and theatre are one view tree arranged by one layout, so switching
    /// (T, resizing) keeps the same player, comments and Up Next: no restarted PiP, lost focus, reset
    /// countdown or re-fetched comments, and nothing made again.
    ///
    /// Up Next sits beside the video whenever there's room for both: the player at least 560 points
    /// wide next to a column of 300 to 380 (growing with the window). It used to wait for 1100 points,
    /// which with the sidebar open took a very wide window, so it was usually down below.
    private var regularPage: some View {
        GeometryReader { geo in
            let room = geo.size.width - 2 * Self.margin - Self.gap
            let sideWidth = min(380, max(300, room * 0.3))
            let top = Self.top
            let wide = !isTheatre && (room - sideWidth >= 560 || isShort(geo.size, room: room - sideWidth))
            // Beside something: a column with a scroll of its own.
            let columns = wide || (isTheatre && geo.size.width - 2 * Layout.pagePadding - 40 - 360 >= 560)
            ScrollView {
                WatchPageLayout(shape: isTheatre ? .theatre(height: geo.size.height - 40) : wide ? .beside(width: sideWidth) : .below) {
                    player
                        #if os(macOS)
                        .opacity(VideoFlight.current?.hides(model.summary.id) == true ? 0 : 1)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if isInFront { VideoFlight.current?.stage = $0 } }
                        #endif
                    VStack(alignment: .leading, spacing: 0) { infoColumn(hasComments: columns) }.frame(maxWidth: .infinity, alignment: .leading)
                    // (Always one of the three, with nothing in it for a video that's gone.)
                    VStack(spacing: 0) { panel(height: columns ? max(320, geo.size.height - Self.top) : nil) }
                        // Beside the video it stays where it is as the page scrolls.
                        .visualEffect { content, place in
                            content.offset(y: wide ? max(0, -place.frame(in: .scrollView(axis: .vertical)).minY + top) : 0)
                        }
                        #if os(macOS)
                        .opacity(sidebarPanel?.settling == true ? 0 : 1)
                        #endif
                }
                .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView(axis: .vertical)).minY < -4 } action: { isScrolled = $0 }
                .padding(isTheatre ? EdgeInsets(top: 16, leading: 0, bottom: 16, trailing: 0)
                                   : EdgeInsets(top: Self.top, leading: Self.margin, bottom: Self.margin, trailing: Self.margin))
            }
            // (Nothing's under the toolbar until the page scrolls, so nothing is drawn behind it.)
            .scrollEdgeEffectHidden(!isScrolled, for: .top)
            .onChange(of: wide, initial: true) { _, wide in hasPanelBeside = wide }
        }
    }

    /// The page's measures: round the video, and between it and the panel.
    private static let margin: CGFloat = 36, gap: CGFloat = 32, top: CGFloat = 14

    /// A short, wide window (iPhone Duo open): the video across the top would leave little room for
    /// anything else, so Up Next goes beside a smaller one.
    private func isShort(_ size: CGSize, room: CGFloat) -> Bool {
        #if os(iOS)
        room >= 440 && (size.width - 2 * Layout.pagePadding) * 9 / 16 > size.height * 0.6
        #else
        false
        #endif
    }

    private var isTheatre: Bool {
        #if os(macOS)
        appState.theatreMode
        #else
        false
        #endif
    }

    #if os(iOS)
    /// Enter or leave iPhone full screen without the cover sliding: it appears and goes at once, and the
    /// screen turns underneath (the way the system's own players do it), so there's one smooth rotation.
    private func setPhoneFullScreen(_ on: Bool) {
        var instant = Transaction(animation: nil)
        instant.disablesAnimations = true
        if !on { Orientation.setFullScreen(false) }
        withTransaction(instant) { phoneFullScreen = on }
    }
    #endif

    #if os(macOS)
    private var loadingFullScreen: some View {
        ZStack {
            Color.black
            RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(model.summary.id)/hq720.jpg"), maxPixels: 1280,
                        lastResort: URL(string: "https://i.ytimg.com/vi/\(model.summary.id)/hqdefault.jpg")) { Color.black }
                .scaledToFit()
                .opacity(0.4)
            ProgressView().controlSize(.large).tint(.white)
            // (Escape leaves full screen while it loads too.)
            Button("Exit Full Screen") { setFullScreen(false) }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Loading video")
    }

    private func toggleTheatre() {
        var instant = Transaction(animation: nil)
        instant.disablesAnimations = true
        // Laid out before anything is drawn, so the page never shows at an in-between size.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        withTransaction(instant) { appState.theatreMode.toggle() }
        WindowControl.keyWindow?.contentView?.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }

    private func setFullScreen(_ on: Bool) {
        if on {
            appState.playerWindow = WindowControl.keyWindow
            withAnimation(.soft) { appState.playerFullScreen = true }
            if !WindowControl.isFullScreen {
                appState.windowFullScreenForPlayer = true
                WindowControl.setFullScreen(true)
            }
        } else if appState.windowFullScreenForPlayer, WindowControl.isFullScreen {
            WindowControl.setFullScreen(false)  // the exit notification restores the page
        } else {
            // Already full screen before the player was: the window stays so, showing the page.
            appState.windowFullScreenForPlayer = false
            withAnimation(.soft) { appState.playerFullScreen = false }
        }
    }
    #endif

    /// The player is filling the screen over this page, with an Up Next card of its own.
    private var isUnderFullScreen: Bool {
        #if os(iOS)
        phoneFullScreen
        #else
        fillsWindow
        #endif
    }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    /// `hasComments`: they go under everything else about the video, where Up Next is beside it.
    private func infoColumn(hasComments: Bool = false) -> some View {
            VStack(alignment: .leading, spacing: 16) {
                if model.embedded != nil { embeddedNotice }
                VStack(alignment: .leading, spacing: 5) {
                    if model.title.isEmpty, isLoadingDetails {
                        // Opened from a link, the page knows only the video's ID until its details
                        // arrive: the title's and channel's places are kept, so nothing below moves.
                        Text(verbatim: "A video's title, while it loads\nover two lines")
                            .font(.system(size: (isCompact ? 23 : 27) * titleScale, weight: .bold)).tracking(-0.5)
                            .redacted(reason: .placeholder)
                            .accessibilityHidden(true)
                    } else {
                        Text(model.title)
                            .font(.system(size: (isCompact ? 23 : 27) * titleScale, weight: .bold)).tracking(-0.5)
                            .selectableText()
                    }
                    #if os(iOS)
                    if isCompact {
                        if isLoadingDetails, description == nil {
                            Text(verbatim: "1.2M views · 3 days ago · more").font(.subheadline)
                                .redacted(reason: .placeholder)
                                .accessibilityHidden(true)
                        } else {
                            moreLine
                        }
                    }
                    #endif
                }
                if model.channelId == nil, isLoadingDetails {
                    channelPlaceholder
                } else if isCompact {
                    channelRow
                } else {
                    wideChannelRow
                }
                if isCompact { actions(fills: true) } else { QuietDescription(stats: model.stats, text: description).id(model.summary.id) }
                // Under the description: it arrives a moment after the page, and what's being read
                // above it mustn't move.
                if let song = model.appleMusicSong, appleMusic {
                    AppleMusicRow(song: song).transition(.opacity)
                }
                // (A live stream has a chat instead, and a private or removed video has none.)
                if model.details?.isLive != true, !isGone {
                    if isCompact {
                        CommentsCard(videoId: model.summary.id, feed: $comments).id(model.summary.id)
                    } else if hasComments {
                        CommentsSection(videoId: model.summary.id, feed: $comments).id(model.summary.id).padding(.top, 10)
                    }
                }
            }
            .frame(maxWidth: Layout.readableWidth + 200, alignment: .leading)
            .padding(.horizontal, isCompact ? Layout.pagePadding : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var description: String? { model.extras?.description ?? model.details?.description }

    /// That this video is in YouTube's player rather than KoTube's: a few words, with the rest in a pop-up.
    private var embeddedNotice: some View {
        EmbeddedNotice(isRefusedForNow: model.isRefusedForNow, onRetry: retryIfNotPlayingHere)
            .transition(.opacity)
    }

    /// Nothing playing yet in either player, and nothing gone wrong: the video is still on its way.
    private var isLoadingVideo: Bool { model.playback == nil && model.embedded == nil && model.problem == nil }

    /// The video's details haven't arrived yet (and haven't failed).
    private var isLoadingDetails: Bool { model.details == nil && model.problem == nil && model.embedded == nil }

    /// The channel row's shape while the page doesn't know the channel yet.
    private var channelPlaceholder: some View {
        HStack(spacing: 14) {
            Circle().fill(.quaternary).frame(width: isCompact ? 38 : 44, height: isCompact ? 38 : 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "Channel name").font(.system(size: 15 * detailScale, weight: .semibold))
                if isCompact { Text(verbatim: "1.2M subscribers").font(.system(size: 12.5 * detailScale)) }
            }
            .redacted(reason: .placeholder)
            Spacer(minLength: 8)
        }
        .accessibilityHidden(true)
    }

    #if os(iOS)
    /// iPhone: views and date under the title, and "more" for the description (in a sheet, so the
    /// chapters, comments and Up Next stay close to the video).
    @ViewBuilder private var moreLine: some View {
        let line = [model.details?.viewCount.map(compactViews), model.extras?.published]
            .compactMap { $0 }.joined(separator: " · ")
        let hasMore = !(description ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasMore {
            Button { showDescription = true } label: {
                Text("\(line.isEmpty ? "" : line + " · ")\(Text("more").fontWeight(.semibold).foregroundStyle(.primary))")
                    .font(.subheadline)
                    .foregroundStyle(.muted)
                    .multilineTextAlignment(.leading)
                    .contentShape(Rectangle().inset(by: -12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(line.isEmpty ? "Description" : line)
            .accessibilityHint("Shows the description")
        } else if !line.isEmpty {
            Text(line).font(.subheadline).foregroundStyle(.muted)
        }
    }

    private var descriptionSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(model.title).font(.title3.weight(.bold)).selectableText()
                    DescriptionBox(stats: model.stats, text: description, alwaysExpanded: true)
                }
                .padding(Layout.pagePadding)
            }
            .navigationTitle("Description")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Closed like the Comments sheet: only read here, nothing to confirm.
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { showDescription = false }
                }
            }
        }
        // A time in the description jumps there, and the sheet goes so you can see it.
        .environment(\.seekInVideo, SeekInVideo(videoId: model.summary.id) { [model] seconds in
            model.seek(to: seconds)
            showDescription = false
        })
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    #endif

    /// Shown while full screen over this page has YouTube's player. (Over the box, not beside it: its own shape would
    /// make the player taller.)
    private var embeddedArtwork: some View {
        Color.black.overlay {
            RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(model.summary.id)/hqdefault.jpg"), maxPixels: 720) { Color.black }
                .scaledToFill()
        }
    }

    private var player: some View {
        ZStack {
            if let playback = model.playback {
                #if os(macOS)
                // (Back and Forward are the window's own, in its toolbar: they step through the same videos.
                // In full screen there's no toolbar, so the player has them there.)
                GlassPlayer(session: playback, channelName: model.author, cornerRadius: isTheatre ? 0 : 26,
                            isCovered: fillsWindow, video: model.shareSummary, isTheatre: isTheatre, onToggleTheatre: { toggleTheatre() }, onToggleFullScreen: { setFullScreen(true) }, onNext: skipToNext, onChapters: hasPanelBeside ? showChapters : nil)
                #else
                GlassPlayer(session: playback, channelName: model.author, cornerRadius: isCompact ? 0 : 26, isCovered: phoneFullScreen,
                            video: model.shareSummary, onClose: isCompact ? { if let minimizeVideo { minimizeVideo() } else { dismiss() } } : nil,
                            onToggleFullScreen: { setPhoneFullScreen(true) }, onNext: skipToNext, onChapters: hasPanelBeside ? showChapters : nil, onBack: goBack, onForward: goForward)
                #endif
            } else if let embedded = model.embedded {
                #if os(iOS)
                ZStack {
                    embeddedArtwork
                    EmbeddedPlayerView(playback: embedded).accessibilityHidden(true)
                    EmbeddedControls(playback: embedded, video: model.shareSummary, isCovered: phoneFullScreen,
                                     onClose: isCompact ? { if let minimizeVideo { minimizeVideo() } else { dismiss() } } : nil,
                                     onBack: goBack, onForward: goForward, onNext: skipToNext,
                                     onToggleFullScreen: { setPhoneFullScreen(true) })
                }
                .clipped()
                #else
                ZStack {
                    embeddedArtwork
                    EmbeddedPlayerView(playback: embedded).accessibilityHidden(true)
                    EmbeddedMacControls(playback: embedded, video: model.shareSummary, isCovered: fillsWindow, isTheatre: isTheatre,
                                        onToggleTheatre: { toggleTheatre() }, onToggleFullScreen: { setFullScreen(true) }, onNext: skipToNext)
                }
                .clipShape(.rect(cornerRadius: isTheatre ? 0 : 26, style: .continuous))
                .onAppear {
                    embedded.commands = PlayerCommands(toggleTheatre: { if !appState.playerFullScreen { toggleTheatre() } }, toggleFullScreen: { setFullScreen(!appState.playerFullScreen) })
                }
                #endif
            } else {
                // The artwork fills the box without shaping it: placed beside the other layers, a 4:3
                // thumbnail made the player open too tall and then shrink once the video loaded.
                Rectangle().fill(.black)
                    .overlay {
                        RemoteImage(url: model.summary.thumbnail.flatMap(URL.init(string:)) ?? URL(string: "https://i.ytimg.com/vi/\(model.summary.id)/hqdefault.jpg"),
                                    maxPixels: 720) { Color.black }
                            .scaledToFill()
                            .opacity(model.problem == nil ? 1 : 0.25)
                    }
                    .clipped()
                if let problem = model.problem {
                    PlaybackProblemView(problem: problem, videoId: model.summary.id) {
                        model.prepareRetry()
                        reloads += 1
                    }
                } else {
                    ProgressView().controlSize(.large).tint(.white)
                }
                #if os(iOS)
                // Still loading, or it can't play: minimise, Back and Forward are there all the same.
                // (On Mac they're in the window's toolbar.)
                VStack {
                    HStack {
                        VideoStepBar(onClose: isCompact ? { if let minimizeVideo { minimizeVideo() } else { dismiss() } } : nil,
                                     onBack: goBack, onForward: goForward)
                        Spacer()
                    }
                    Spacer()
                }
                .padding(12)
                #endif
            }
        }
        .overlay { if !isUnderFullScreen { upNextOverlay } }
        // The video's own shape, so there are no black bars at the sides when not full screen. Kept
        // between 4:5 and 2.4:1 so very tall or very wide videos don't take over (or vanish from) the page.
        .aspectRatio(min(max(model.playback?.aspectRatio ?? 16.0 / 9.0, 0.8), 2.4), contentMode: .fit)
        .animation(.soft, value: model.playback?.aspectRatio)
        .clipShape(.rect(cornerRadius: isCompact || isTheatre ? 0 : 26, style: .continuous))
        // The shadow of a plain shape behind it: cast by the picture itself, it was worked out again for
        // every frame of the video.
        .background {
            if !isCompact, !isTheatre {
                RoundedRectangle(cornerRadius: Corner.panel, style: .continuous).fill(.black)
                    .shadow(color: .black.opacity(0.5), radius: 40, y: 20)
            }
        }
    }

    /// The Mac's channel row keeps the channel's name and details to a line each.
    private var macOneLine: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    @ViewBuilder private var channelRow: some View {
        if let channelId = model.channelId {
            // (At the largest text sizes Subscribe goes underneath: beside it, a name was cut in the middle of a word.)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
            layout {
                channelLink(channelId).frame(maxWidth: .infinity, alignment: .leading)
                SubscribeButton(channelId: channelId, name: model.author, avatarURL: model.channelAvatar, isPlain: true)
            }
        }
    }

    /// iPad and Mac: the channel, what can be done with the video, and Subscribe, on one line when it fits with the
    /// channel's name in full. Otherwise the actions go under it. Nothing is squeezed.
    private var wideChannelRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                if let id = model.channelId { channelLink(id) }
                Spacer(minLength: 8)
                actions()
                if let id = model.channelId { subscribe(id) }
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    if let id = model.channelId { channelLink(id) }
                    Spacer(minLength: 0)
                    if let id = model.channelId { subscribe(id) }
                }
                actions()
            }
        }
    }

    private func actions(fills: Bool = false) -> some View {
        WatchActions(video: model.shareSummary, details: model.details, fills: fills)
    }

    private func subscribe(_ channelId: String) -> some View {
        SubscribeButton(channelId: channelId, name: model.author, avatarURL: model.channelAvatar, isPlain: true)
            .fixedSize()
    }

    /// The channel's picture, name and details, opening its page.
    private func channelLink(_ channelId: String) -> some View {
        NavigationLink(value: Route.channel(id: channelId, name: model.author)) {
            HStack(spacing: 14) {
                AvatarView(url: model.channelAvatar, name: model.author, size: isCompact ? 38 : 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.author).font(.system(size: 15 * detailScale, weight: .semibold)).lineLimit(macOneLine ? 1 : 2)
                    if !model.channelMeta.isEmpty {
                        Text(isCompact ? (model.extras?.subscriberCount ?? "") : model.channelMeta)
                            .font(.system(size: (isCompact ? 12.5 : 13) * detailScale)).foregroundStyle(.muted).lineLimit(macOneLine ? 1 : 2)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }



    /// The player's Next button: whatever would play when this ends (queued, the playlist's next, or
    /// Autoplay's choice). Nil, and so no button, when nothing would.
    private var skipToNext: (() -> Void)? {
        guard let next = model.upNext else { return nil }
        return { play(next) }
    }

    /// The player's Back and Forward: through the videos played on this page, each where you left
    /// it. Nil, and so that arrow dimmed or gone, when there's nowhere to go.
    private var goBack: (() -> Void)? {
        guard !NowPlaying.shared.backVideos.isEmpty else { return nil }
        return { if let video = NowPlaying.shared.takeBack(from: model.shareSummary) { play(video, stepping: true) } }
    }
    private var goForward: (() -> Void)? {
        guard !NowPlaying.shared.forwardVideos.isEmpty else { return nil }
        return { if let video = NowPlaying.shared.takeForward(from: model.shareSummary) { play(video, stepping: true) } }
    }

    @ViewBuilder private var upNextOverlay: some View {
        if showUpNext, let next = model.follows {
            UpNextOverlay(video: next, compact: isCompact, onPlay: { play(next) },
                          onCancel: { withAnimation(.soft) { showUpNext = false } })
        }
    }

    /// Private or removed, with nothing came back for it: Up Next and Comments are left out.
    private var isGone: Bool { model.problem?.isLasting == true && model.extras == nil }

    // MARK: The panel

    private func showChapters() { withAnimation(.click) { tab = .chapters } }

    private func tabs(own: Bool) -> [WatchTab] {
        WatchTab.allCases.filter { item in
            switch item {
            case .next: true
            case .chapters: (model.playback?.chapters.count ?? 0) > 1
            // (A live stream has a chat instead. With the lists beside the video its comments are under it, and iPhone
            // has them in a sheet: see `CommentsCard`.)
            case .comments: model.details?.isLive != true && !isCompact && !own
            }
        }
    }
    private func shownTab(own: Bool) -> WatchTab { tabs(own: own).contains(tab) ? tab : .next }

    /// Up Next or the chapters beside the video, with a scroll of their own so the video stays in view.
    /// Under the video (`height` nil), with the comments as well, it's part of the page.
    @ViewBuilder private func panel(height: CGFloat?) -> some View {
        if !isGone { lists(own: height != nil).frame(height: height, alignment: .top) }
    }

    /// `own`: they scroll by themselves (beside the video), rather than with the page (iPhone).
    @ViewBuilder private func lists(own: Bool) -> some View {
        if !isGone {
            VStack(spacing: 14) {
                listsHeader(own: own).barTextSize()
                if own {
                    ScrollViewReader { reader in
                        // (Room at the sides for a row's highlight.)
                        ScrollView { list(own: true) { reader.scrollTo($0, anchor: .center) }.padding(.bottom, 24).padding(.horizontal, 8) }
                            .scrollIndicators(.hidden)
                    }
                        .padding(.horizontal, -8)
                        .id("\(shownTab(own: true).rawValue)\(model.summary.id)")
                        // The rows fade out at the foot, where more follow.
                        .mask {
                            VStack(spacing: 0) {
                                Color.black
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
                            }
                        }
                } else {
                    list(own: false)
                }
            }
            .animation(.soft, value: queue.canUndoUpNext)
        }
    }

    private func list(own: Bool, show: ((Double) -> Void)? = nil) -> some View {
        Group {
            switch shownTab(own: own) {
            case .next: relatedList
            case .chapters: if let playback = model.playback { ChapterRows(session: playback, show: show) }
            case .comments: CommentsTab(videoId: model.summary.id, feed: $comments)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
    }

    /// The lists' names, with Autoplay beside them (under them where there isn't the room). With Up Next alone, it's a heading.
    private func listsHeader(own: Bool) -> some View {
        let tabs = tabs(own: own), shown = shownTab(own: own)
        let names = WatchTabBar(tabs: tabs, tab: Binding(get: { shown }, set: { tab = $0 }))
        return Group {
            if tabs.count < 2 {
                HStack(spacing: 6) {
                    Text("Up Next").sectionTitle()
                    Spacer(minLength: 8)
                    upNextButtons
                }
            } else if shown != .next {
                names
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { names; upNextButtons }
                    VStack(spacing: 10) {
                        names
                        HStack(spacing: 6) { AutoplayButton(); Spacer(minLength: 8); upNextExtras }
                    }
                }
            }
        }
    }

    private var upNextButtons: some View { HStack(spacing: 4) { upNextExtras; AutoplayButton() } }

    /// Undo for a few seconds after something's taken out, else clearing it all.
    @ViewBuilder private var upNextExtras: some View {
        if queue.canUndoUpNext {
            Button("Undo") { withAnimation(.soft) { queue.undoUpNextChange() } }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .frame(minHeight: 36)
                .contentShape(Rectangle().inset(by: -5))
                .fixedSize()
                .transition(.opacity)
        } else if queue.autoplays, !model.upNextList.isEmpty {
            Menu {
                Button("Clear Up Next", systemImage: "trash", role: .destructive) {
                    withAnimation(.soft) { queue.clearUpNext(playing: model.summary.id, shown: model.upNextList) }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 34, height: 36).contentShape(Rectangle().inset(by: -5))
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .foregroundStyle(.muted)
            .fixedSize()
            .accessibilityLabel("Up Next Options")
            .help("More for Up Next")
            .transition(.opacity)
        }
    }

    private var relatedList: some View {
        VStack(alignment: .leading, spacing: 6) {
            if queue.list != nil {
                PlayingListSection(current: model.summary.id, onPlay: { play($0) })
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if !queue.isEmpty {
                QueueSection(onPlay: { play($0) })
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if !Connection.shared.isConnected, model.upNextList.isEmpty {
                Text("More videos show here once you're back online.")
                    .font(.callout)
                    .foregroundStyle(.muted)
            } else if model.extras != nil {
                // The one that will play when this ends is marked, while Autoplay is on.
                let playsNext = queue.autoplays && queue.isEmpty && queue.list == nil ? model.upNext?.id : nil
                let list = model.upNextList
                ForEach(Array(list.enumerated()), id: \.element.id) { index, video in
                    let arrange = UpNextArrangement(
                        isFirst: index == 0, isLast: index == list.count - 1, autoplays: queue.autoplays,
                        remove: { queue.removeFromUpNext(video.id, playing: model.summary.id, shown: list) },
                        move: { queue.moveInUpNext(video.id, to: $0 <= -2 ? 0 : index + $0, playing: model.summary.id, shown: list) },
                        drop: { queue.dropInUpNext($0, on: video.id, playing: model.summary.id, shown: list) })
                    #if os(iOS)
                    RelatedRow(video: video, playsNext: video.id == playsNext, arrangement: arrange) { play($0) }
                    #else
                    RelatedRow(video: video, playsNext: video.id == playsNext, arrangement: arrange)
                    #endif
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .animation(.soft, value: queue.revision)
        .animation(.soft, value: queue.canUndoUpNext)
    }
}

/// "In YouTube's player", over the title. Pressed, it says why, what that leaves out, and has Try Again: often it was a
/// passing refusal (the bot check), and the video plays in KoTube's player; one only YouTube's player may show (made
/// for children) comes back to it.
private struct EmbeddedNotice: View {
    let isRefusedForNow: Bool
    let onRetry: () -> Void
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: {
            HStack(spacing: 5) {
                Text("In YouTube's player")
                Image(systemName: "info.circle").imageScale(.small)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.fill.quaternary, in: .capsule)
            .contentShape(Rectangle().inset(by: -10))
        }
        .buttonStyle(.bouncy)
        .accessibilityHint("Says why, and lets you try KoTube's player again")
        .popover(isPresented: $isOpen, arrowEdge: .top) {
            details.presentationCompactAdaptation(.popover)
        }
    }

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Playing in YouTube's Player").font(.headline)
                Group {
                    Text(isRefusedForNow
                         ? "YouTube has had a lot of requests from your connection, so for now it only plays videos in its own player. This usually passes by itself."
                         : "YouTube only lets its own player show this video in full.")
                    Text("You can't skip sponsors or choose the quality here.")
                }
                .font(.subheadline)
                .foregroundStyle(.muted)
                Button {
                    isOpen = false
                    onRetry()
                } label: {
                    Label("Try KoTube's Player", systemImage: "arrow.clockwise").font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.accentWords)
                #if os(macOS)
                .help("Ask YouTube again for this video's streams (⌘R)")
                #endif
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(18)
            .frame(width: 300, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 300)
    }
}

struct DescriptionBox: View {
    let stats: String
    let text: String?
    /// Shown whole, with no Show More (the iPhone's description sheet).
    var alwaysExpanded = false
    @State private var expanded = false
    @Environment(\.seekInVideo) private var seek

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !stats.isEmpty { Text(stats).font(.subheadline.weight(.semibold)) }
            if let text = text.map(RichText.tidied), !text.isEmpty {
                #if !os(tvOS)
                // The video's hashtags up front: each searches for itself.
                let tags = RichText.hashtags(in: text)
                if !tags.isEmpty { HashtagRow(tags: tags) }
                #endif
                // Collapsed, blank lines would waste the three-line preview. Links, @channels,
                // #hashtags and times in it all work (see `RichText`).
                let whole = expanded || alwaysExpanded
                Text(RichText.attributed(whole ? text : text.replacingOccurrences(of: #"\n\s*\n"#, with: "\n", options: .regularExpression),
                                         timestamps: seek != nil))
                    .lineSpacing(3)
                    .lineLimit(whole ? nil : 3)
                    .selectableText()
                if !alwaysExpanded {
                    Button { withAnimation(.soft) { expanded.toggle() } } label: {
                        Text(expanded ? "Show Less" : "Show More").contentShape(Rectangle().inset(by: -12))
                    }
                        .buttonStyle(.borderless)
                        .font(.subheadline.weight(.semibold))
                        .tint(.primary)
                }
            }
        }
        .richTextLinks()
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Content layer: a quiet fill, not glass (HIG: Materials).
        .quietCard()
        .collapsesInPlace(isOpen: expanded)
    }
}

#if !os(tvOS)
/// A video's hashtags: each searches for itself.
struct HashtagRow: View {
    let tags: [String]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(tags, id: \.self) { tag in
                    Button { DeepLinkRouter.shared.open(.search("#\(tag)")) } label: {
                        Text("#\(tag)")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.tint.opacity(0.14), in: .capsule)
                            .foregroundStyle(.tint)
                            .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}
#endif

/// Arranging a video in Up Next: taking it out, moving it, or dropping another on its place.
struct UpNextArrangement {
    var isFirst: Bool
    var isLast: Bool
    /// Autoplay is on: Up Next is what plays, so arranging it means something.
    var autoplays: Bool
    var remove: () -> Void
    /// By an offset (-1 up, 1 down), or to the top with -2.
    var move: (Int) -> Void
    /// Another Up Next video (its ID) dropped here takes this place.
    var drop: (String) -> Void
}

/// A playlist's row on iPhone, with how far its video has been watched. (It follows that by itself: a video playing moves
/// on every half minute, and the page isn't drawn again for it.)
struct WatchedRow: View {
    let video: VideoSummary
    var pictureWidth: CGFloat = 132

    var body: some View { RelatedRow(video: video, pictureWidth: pictureWidth, progress: WatchProgress.shared.byVideo[video.id]) }
}

struct RelatedRow: View {
    let video: VideoSummary
    /// Autoplay will play this one next: it says so above the title.
    var playsNext = false
    /// In Up Next, which can be arranged.
    var arrangement: UpNextArrangement? = nil
    /// iPhone and iPad: play in place on the same page instead of pushing a page.
    var onPlay: ((VideoSummary) -> Void)? = nil
    /// Its picture's width (a playlist's rows have a page of their own, and a bigger one).
    var pictureWidth: CGFloat = 132
    /// How far it's been watched, on its picture.
    var progress: Double? = nil

    var body: some View {
        Group {
            if let onPlay {
                Button { onPlay(video) } label: { row }
                    .buttonStyle(.plain)
                    .videoMenu(video) { arrangeItems }
            } else {
                NavigationLink(value: Route.video(video)) { row }
                    .buttonStyle(.plain)
                    .videoMenu(video) { arrangeItems }
            }
        }
        .modifier(UpNextDragging(video: video, arrangement: arrangement))
    }

    /// Up Next's own: take it out, or move it (with Autoplay on, where the order is what plays).
    @ViewBuilder private var arrangeItems: some View {
        if let arrangement, arrangement.autoplays {
            Section {
                if !arrangement.isFirst {
                    Button("Move to Top", systemImage: "arrow.up.to.line") { withAnimation(.soft) { arrangement.move(-2) } }
                    Button("Move Up", systemImage: "arrow.up") { withAnimation(.soft) { arrangement.move(-1) } }
                }
                if !arrangement.isLast {
                    Button("Move Down", systemImage: "arrow.down") { withAnimation(.soft) { arrangement.move(1) } }
                }
                Button("Remove from Up Next", systemImage: "minus.circle", role: .destructive) { withAnimation(.soft) { arrangement.remove() } }
            }
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var hovered = false

    private var row: some View {
        let row = ThumbnailRowLayout(typeSize)
        // (The one that plays next has a button beside it, and less room.)
        let watched = [video.views, playsNext ? nil : video.published].compactMap { $0 }.joined(separator: " · ")
        return row.layout {
            VideoThumbnail(video: video, progress: progress, cornerRadius: Corner.picture, maxPixels: row.isStacked ? VideoThumbnail.fullWidth : pictureWidth < 150 ? 299 : Int(pictureWidth * 3)).frame(width: row.isStacked ? nil : pictureWidth)
            VStack(alignment: .leading, spacing: 3) {
                Text(video.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(row.isStacked ? 3 : 2)
                if let author = video.author { Text(author).font(.caption).foregroundStyle(.muted).lineLimit(1) }
                // Which one plays when this ends, and how many have watched it.
                if playsNext || !watched.isEmpty {
                    let next = Text(playsNext ? "Plays next" : "").fontWeight(.semibold).foregroundStyle(.accentWords)
                    Text("\(next)\(playsNext && !watched.isEmpty ? " · " : "")\(watched)").font(.caption).foregroundStyle(.muted).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: row.isStacked ? nil : pictureWidth * 9 / 16, alignment: .leading)
            if playsNext, let arrangement, !row.isStacked {
                // Not this one: the next in Up Next plays instead.
                Button { withAnimation(.soft) { arrangement.remove() } } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.muted)
                        .frame(width: 26, height: 26)
                        .background(.fill.tertiary, in: .circle)
                        .contentShape(Rectangle().inset(by: -9))
                }
                .buttonStyle(.plain)
                .frame(minHeight: 74)
                .accessibilityLabel("Skip")
                .accessibilityHint("Takes this video out of Up Next")
                #if os(macOS)
                .help("Don't play this next")
                #endif
            }
        }
        .padding(8)
        .background(.primary.opacity(hovered ? 0.06 : 0), in: .rect(cornerRadius: Corner.card, style: .continuous))
        .contentShape(Rectangle())
        .padding(.horizontal, -8)
        .onHover { hovered = $0 }
        .animation(.press, value: hovered)
    }
}

/// Up Next's videos can be dragged into another order (with Autoplay on, where the order is what
/// plays): drop one on another's place.
private struct UpNextDragging: ViewModifier {
    let video: VideoSummary
    let arrangement: UpNextArrangement?
    @State private var targeted = false

    func body(content: Content) -> some View {
        if let arrangement, arrangement.autoplays {
            content
                .draggable(UpNextVideoID(id: video.id)) {
                    VideoThumbnail(video: video, cornerRadius: Corner.picture).frame(width: 160)
                }
                .dropDestination(for: UpNextVideoID.self) { dropped, _ in
                    guard let id = dropped.first?.id, id != video.id else { return false }
                    withAnimation(.soft) { arrangement.drop(id) }
                    return true
                } isTargeted: { targeted = $0 }
                .overlay(alignment: .top) {
                    if targeted {
                        Capsule().fill(Color.metubeRed).frame(height: 3).offset(y: -9).transition(.opacity)
                    }
                }
        } else {
            content
        }
    }
}

/// A video being dragged within Up Next (its own type, so it can't be dropped anywhere else).
struct UpNextVideoID: Codable, Transferable {
    let id: String
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .data)
    }
}

#endif

/// The watch page's player, details and Up Next, arranged: Up Next beside the video or below it, or
/// (theatre) the video across the whole page with the two side by side under it.
private struct WatchPageLayout: SwiftUI.Layout {
    enum Shape: Equatable {
        case beside(width: CGFloat)
        case below
        case theatre(height: CGFloat)
    }

    let shape: Shape

    /// The frames last worked out, and the width they were for: measured once a pass (three whole
    /// columns, comments and all), not once to size the page and again to place it. Emptied by SwiftUI
    /// whenever one of the three changes.
    struct Cache {
        var width: CGFloat = -1
        var shape: Shape?
        var frames: [CGRect] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func frames(_ width: CGFloat, _ views: Subviews, _ cache: inout Cache) -> [CGRect] {
        if cache.width == width, cache.shape == shape, cache.frames.count == views.count { return cache.frames }
        cache = Cache(width: width, shape: shape, frames: frames(width, views))
        return cache.frames
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 800
        return CGSize(width: width, height: frames(width, subviews, &cache).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews, &cache)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    private func frames(_ width: CGFloat, _ views: Subviews) -> [CGRect] {
        guard views.count == 3 else { return views.map { CGRect(origin: .zero, size: $0.sizeThatFits(.init(width: width, height: nil))) } }
        func size(_ view: LayoutSubview, _ width: CGFloat, _ height: CGFloat? = nil) -> CGSize {
            let width = max(0, width)
            return CGSize(width: width, height: view.sizeThatFits(ProposedViewSize(width: width, height: height)).height)
        }
        switch shape {
        case .beside(let side):
            let main = width - side - 32
            let player = size(views[0], main), info = size(views[1], main), related = size(views[2], side)
            return [CGRect(origin: .zero, size: player), CGRect(origin: CGPoint(x: 0, y: player.height + 18), size: info),
                    CGRect(origin: CGPoint(x: main + 32, y: 0), size: related)]
        case .below:
            let player = size(views[0], width), info = size(views[1], width), related = size(views[2], width)
            let under = player.height + 18 + info.height
            return [CGRect(origin: .zero, size: player), CGRect(origin: CGPoint(x: 0, y: player.height + 18), size: info),
                    CGRect(origin: CGPoint(x: 0, y: under + 28), size: related)]
        case .theatre(let height):
            let player = views[0].sizeThatFits(ProposedViewSize(width: width, height: height))
            let pad = Layout.pagePadding, main = width - 2 * pad - 40 - 360
            let place = CGPoint(x: (width - player.width) / 2, y: 0)
            // Too narrow for two: one under the other.
            guard main >= 560 else {
                let info = size(views[1], width - 2 * pad), related = size(views[2], width - 2 * pad)
                return [CGRect(origin: place, size: player), CGRect(origin: CGPoint(x: pad, y: player.height + 24), size: info),
                        CGRect(origin: CGPoint(x: pad, y: player.height + 24 + info.height + 28), size: related)]
            }
            let info = size(views[1], main), related = size(views[2], 360)
            return [CGRect(origin: place, size: player),
                    CGRect(origin: CGPoint(x: pad, y: player.height + 24), size: info),
                    CGRect(origin: CGPoint(x: pad + main + 40, y: player.height + 24), size: related)]
        }
    }
}
