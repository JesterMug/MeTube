#if !os(tvOS)
import Foundation
import GroupActivities
import SwiftData
import SwiftUI
import WebKit

/// A video played in YouTube's own embedded player, for the videos YouTube won't serve in full to
/// KoTube's player (those made for children, or when its streams are refused). History and watch
/// time are kept the same way as for KoTube's player. KoTube draws the controls and drives YouTube's
/// player through its API (see `EmbeddedControls`, and the Mac's `EmbeddedMacControls`).
///
/// It has one web view, made with it and handed from place to place (the video page, full screen,
/// the floating video), so the video carries on where it is instead of loading again.
@MainActor @Observable
final class EmbeddedPlayback {
    /// The one on screen (the last made, while its page is up).
    private(set) static weak var current: EmbeddedPlayback?

    let videoId: String
    /// Where it starts: where you left it, unless that was the end.
    let start: Double
    let autoplay: Bool
    private(set) var isPlaying = false
    /// Waiting for the video to come (loading, or after a seek).
    private(set) var isBuffering = true
    /// Played to its end (the play button replays it).
    private(set) var hasEnded = false
    /// Where it is, as last reported (twice a second while it plays).
    private(set) var time: Double = 0
    private(set) var duration: Double?
    /// Bumped each time it plays to the end (the page offers Up Next).
    private(set) var endedCount = 0
    /// Skips back and forward so far: the skip arrows turn on each.
    private(set) var skipsBack = 0
    private(set) var skipsAhead = 0
    /// Its sound, 0...1 as KoTube's player's, and whether it's muted.
    private(set) var volume: Float = PlaybackPreferences.volume
    private(set) var isMuted = false
    /// The captions it has (once it has said), and the one showing.
    private(set) var captions: [Caption] = []
    private(set) var caption: String?
    struct Caption: Identifiable, Equatable { let id: String; let name: String }
    /// What the player on screen does for the keys and the menus.
    @ObservationIgnored var commands = PlayerCommands()
    /// In its Picture in Picture window, and whether it can go there.
    private(set) var isInPictureInPicture = false
    private(set) var canPictureInPicture = false
    /// YouTube's player refused it too (embedding turned off, private, removed), with its error code
    /// (nil when it never answered).
    var onFailed: ((Int?) -> Void)?
    /// Told when it plays to its end, and when it starts, stops or moves (the lock screen follows).
    @ObservationIgnored var onEnded: (() -> Void)?
    @ObservationIgnored var onStateChange: (() -> Void)?

    /// YouTube's player, in a page of its own.
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private var record: WatchRecord
    @ObservationIgnored private let watchTime: WatchTimeTracker
    /// Where it is (for Handoff and saving); not observed.
    @ObservationIgnored private(set) var position: Double = 0
    @ObservationIgnored private var lastSaved: Double = 0
    /// The player has reported in; if it never does (offline, blocked), the page says it can't play.
    @ObservationIgnored private var heard = false
    /// Closed for good (another video took its place): nothing it says counts any more.
    @ObservationIgnored private(set) var isClosed = false
    /// YouTube's player frame, where its `<video>` is (for Picture in Picture).
    @ObservationIgnored private var videoFrame: WKFrameInfo?
    @ObservationIgnored let title: String
    @ObservationIgnored let author: String?
    @ObservationIgnored private let channelId: String?
    @ObservationIgnored private let lengthSeconds: Int?
    /// Where it was left, when its length isn't known yet: whether to go there is decided once the player says how long it is.
    @ObservationIgnored private var leftAt: Double?
    /// As the player says: a live stream's length is only how long it has been on.
    @ObservationIgnored private var isLive = false
    #if os(iOS)
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Playing as the app was left: picked up again as sound if the system pauses it.
    @ObservationIgnored private var playingWhenLeft = false
    #endif

    init(videoId: String, title: String, author: String?, channelId: String?, lengthSeconds: Int?,
         context: ModelContext, autoplay: Bool) {
        self.videoId = videoId
        self.title = title
        self.author = author
        self.channelId = channelId
        self.lengthSeconds = lengthSeconds
        self.context = context
        // Watched together, it joins the others where they are (unless it was opened here, for them).
        let isShared = SharePlayModel.shared.isWatching(videoId), joins = SharePlayModel.shared.joins(videoId)
        #if DEBUG
        let isHeld = DemoLaunch.value("--demo-together") == "paused"
        #else
        let isHeld = false
        #endif
        self.autoplay = autoplay && !joins && !isHeld
        watchTime = WatchTimeTracker(videoId: videoId, title: title, channelId: channelId, channelName: author,
                                     lengthSeconds: lengthSeconds)
        let record = context.watchRecord(for: videoId) ?? {
            let new = WatchRecord(videoId: videoId, title: title, author: author, channelId: channelId, lengthSeconds: lengthSeconds)
            context.insert(new)
            return new
        }()
        record.lastWatched = .now
        if !title.isEmpty { record.title = title }
        record.lengthSeconds = lengthSeconds ?? record.lengthSeconds
        record.author = author ?? record.author
        record.channelId = channelId ?? record.channelId
        self.record = record
        context.saveOrLog()
        // Picks up where you left off, by the same rule as KoTube's player (a song starts over). Refused its details,
        // KoTube has the length only from the last time it played.
        duration = (lengthSeconds ?? record.lengthSeconds).map(Double.init)
        let place = Self.place(for: record, known: lengthSeconds, joins: joins, in: context)
        start = place.start
        leftAt = place.undecided
        position = start
        time = start
        speed = isShared ? 1 : min(max(channelId.flatMap { context.channelSettings(for: $0)?.speed } ?? PlaybackPreferences.defaultSpeed, 0.25), 2)
        let messages = MessageProxy()
        webView = Self.makeWebView(messages: messages)
        messages.playback = self
        webView.loadHTMLString(page, baseURL: URL(string: "https://dev.metube.app/"))
        Self.current = self
        #if os(iOS)
        watchAppState()
        // Started with the app already in the background (the next video, or one whose stream was cut off).
        if autoplay, UIApplication.shared.applicationState == .background { playingWhenLeft = true }
        #endif
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, !self.heard, !self.isClosed else { return }
            self.onFailed?(nil)
        }
    }

    /// Where it starts, and where it was left if only its length can say whether to go there (`undecided`).
    static func place(for record: WatchRecord, known: Int?, joins: Bool, in context: ModelContext) -> (start: Double, undecided: Double?) {
        guard !joins else { return (0, nil) }
        let length = known ?? record.lengthSeconds
        let start = PlaybackSession.startingPlace(id: record.videoId, title: record.title, channelId: record.channelId, author: record.author,
                                                  length: length, left: record.position, in: context)
        return (start, length == nil && start == 0 && record.position > 5 ? record.position : nil)
    }

    // MARK: Messages from the page

    /// A message from the page's player script (or the player frame's, about its `<video>`).
    fileprivate func received(_ message: [String: Any], from frame: WKFrameInfo) {
        guard !isClosed else { return }
        switch message["type"] as? String {
        case "tick":
            #if os(iOS)
            if !heard, playingWhenLeft, UIApplication.shared.applicationState == .background { carryOnInBackground() }
            #endif
            if !heard {
                ready()
                heard = true
                SharePlayModel.shared.register(embedded: self)
                #if DEBUG
                if CommandLine.arguments.contains("--demo-together") { TogetherCheck.demo(self) }
                #endif
            }
            let state = message["state"] as? Int ?? -1
            let playing = state == 1
            playerState = state
            if message["live"] as? Bool == true { isLive = true }
            if let reported = message["time"] as? Double, reported.isFinite, reported >= 0 {
                if reported > 0 {
                    if reported != position { heardAt = .now }
                    position = reported
                }
                // (Held still while a seek is on its way, so the bar doesn't jump back and forth.)
                if seekTarget == nil || abs(reported - (seekTarget ?? 0)) < 1.5 {
                    seekTarget = nil
                    if abs(reported - time) >= 0.2 { time = reported }
                }
            }
            if let length = message["duration"] as? Double, length.isFinite, length > 0, duration != length {
                duration = length
                pickUp(length: length)
            }
            // (Just changed here: what it says a moment later can still be from before.)
            if Date.now.timeIntervalSince(soundChanged) > 1 {
                if let level = message["volume"] as? Double, level.isFinite, abs(Float(level / 100) - volume) > 0.005 { volume = Float(min(max(level / 100, 0), 1)) }
                if let muted = message["muted"] as? Bool, muted != isMuted { isMuted = muted }
            }
            // (Not started, or held back from starting on its own: the play button, not a spinner.)
            let buffering = state == 3 || waitsForOthers
            if buffering != isBuffering { isBuffering = buffering }
            if playing, hasEnded { hasEnded = false }
            if playing { hasSettled = true }
            if playing != isPlaying {
                heardAt = .now
                #if DEBUG
                NSLog("[embed] %@ at %.1f", playing ? "playing" : "stopped", position)
                #endif
                isPlaying = playing
                onStateChange?()
            }
            StayAwake.shared.set(playing, for: self)
            watchTime.tick(playing: playing)
            save(force: !playing)
        case "ended":
            heard = true
            isPlaying = false
            isBuffering = false
            hasEnded = true
            if let length = duration { time = length }
            StayAwake.shared.set(false, for: self)
            save(force: true)
            // Sleep timer set to the end of this video: nothing follows it.
            if SleepTimer.shared.stopsAtEndOfVideo() {
                onStateChange?()
                return
            }
            endedCount += 1
            onStateChange?()
            onEnded?()
        case "error":
            heard = true
            save(force: true)
            onFailed?(message["code"] as? Int)
        case "captions":
            let found = (message["tracks"] as? [[String: Any]] ?? []).prefix(200).compactMap { track -> Caption? in
                guard let code = track["code"] as? String, Self.isLanguage(code) else { return nil }
                let name = track["name"] as? String ?? ""
                return Caption(id: code, name: name.isEmpty ? Locale.current.localizedString(forIdentifier: code) ?? code : String(name.prefix(80)))
            }
            var seen = Set<String>()
            let each = found.filter { seen.insert($0.id).inserted }
            if each != captions { captions = each }
            #if DEBUG
            NSLog("[embed] %d captions", each.count)
            #endif
        case "video":
            videoFrame = frame
            let possible = message["canPip"] as? Bool ?? false
            let floating = message["pip"] as? Bool ?? false
            if canPictureInPicture != possible { canPictureInPicture = possible }
            if isInPictureInPicture != floating {
                isInPictureInPicture = floating
                if floating { Self.pictureInPicture = self } else if Self.pictureInPicture === self { Self.pictureInPicture = nil }
            }
        default:
            break
        }
    }

    /// Its length, come after it started: on to where it was left.
    private func pickUp(length: Double) {
        guard let left = leftAt else { return }
        leftAt = nil
        guard !isLive, position < 30 else { return }
        let place = PlaybackSession.startingPlace(id: videoId, title: title, channelId: channelId, author: author, length: Int(length), left: left, in: context)
        guard place > 0 else { return }
        seek(to: place)
        // (Waiting to be played, it starts by itself when it's sent somewhere.)
        if together == nil, !autoplay, !isPlaying { run("player.pauseVideo()") }
    }

    /// YouTube's player is there to be told things. What was asked of it before is asked now.
    private func ready() {
        if speed != 1 { run("player.setPlaybackRate(\(speed))") }
        if pausedEarly { run("player.pauseVideo()") } else if autoplay { startForSure() }
        pausedEarly = false
    }

    /// Asked to begin part way in, YouTube's player now and then stays there without starting: it's sent to the place
    /// again, and told to play.
    private func startForSure() {
        Task { [weak self] in
            for wait in [2.5, 4, 6] {
                try? await Task.sleep(for: .seconds(wait))
                guard let self, !self.isClosed, !self.hasSettled else { return }
                self.run("if(player.getPlayerState()!==1){player.seekTo(\(self.position > 0 ? self.position : self.start),true);player.playVideo()}")
            }
        }
    }
    /// It has played, or been paused or moved since: nothing is done for it now.
    @ObservationIgnored private var hasSettled = false
    /// Paused before its player was there to hear it, which would have started all the same.
    @ObservationIgnored private var pausedEarly = false

    /// A seek on its way: the time shown stays there until the player reports it.
    @ObservationIgnored private var seekTarget: Double?

    /// The one in its Picture in Picture window, kept while it's there (its page may have gone).
    private(set) static var pictureInPicture: EmbeddedPlayback?

    // MARK: Controls

    private func run(_ script: String) {
        guard !isClosed else { return }
        webView.evaluateJavaScript("if(window.player&&player.playVideo){\(script)};report()")
    }

    func play() {
        guard !isClosed else { return }
        // One video at a time, whichever player it's in.
        PlaybackSession.current?.pause()
        // (Left aside when its page was: back in with the others.)
        if together == nil, isReady { SharePlayModel.shared.register(embedded: self) }
        if let together { return together.play() }
        playHere()
    }

    func playHere() {
        guard !isClosed else { return }
        pausedEarly = false
        if hasEnded {
            hasEnded = false
            time = 0
            run("player.seekTo(0,true);player.playVideo()")
        } else {
            run("player.playVideo()")
        }
        isPlaying = true
        onStateChange?()
    }

    /// The page was left or covered, or the pause button: stopped, and where it was saved.
    func pause() {
        if let together { together.pause() } else { pauseHere() }
    }

    func pauseHere() {
        run("player.pauseVideo()")
        if !heard { pausedEarly = true }
        hasSettled = true
        #if os(iOS)
        playingWhenLeft = false
        #endif
        isPlaying = false
        StayAwake.shared.set(false, for: self)
        save(force: true)
        onStateChange?()
    }

    func togglePlayPause() {
        if isPlaying || waitsForOthers { pause() } else { play() }
    }

    /// What the play/pause button shows and says.
    var playSymbol: String { hasEnded ? "arrow.counterclockwise" : isPlaying || waitsForOthers ? "pause.fill" : "play.fill" }
    var playLabel: String { hasEnded ? "Replay" : isPlaying || waitsForOthers ? "Pause" : "Play" }

    func seek(to seconds: Double) {
        if let together { together.seek(to: max(0, min(seconds, (duration ?? seconds) - 1))) } else { seekHere(to: seconds) }
    }

    func seekHere(to seconds: Double) {
        let clamped = max(0, min(seconds, (duration ?? seconds) - 1))
        hasEnded = false
        seekTarget = clamped
        time = clamped
        position = clamped
        heardAt = .now
        leftAt = nil
        run("player.seekTo(\(clamped),true)")
        onStateChange?()
    }

    func skip(by delta: Double) {
        if delta < 0 { skipsBack += 1 } else { skipsAhead += 1 }
        seek(to: time + delta)
    }

    /// The channel's own, or your usual one, as in KoTube's player. (YouTube's player goes up to 2×.)
    private(set) var speed = 1.0

    func setSpeed(_ speed: Double) {
        // (Chosen for the group, it says nothing of how you watch the channel.)
        if let together { return together.setSpeed(min(max(speed, 0.25), 2)) }
        takeSpeed(speed)
        if let channelId, !SharePlayModel.shared.isWatching(videoId) { context.setSpeed(self.speed, forChannel: channelId) }
    }

    func takeSpeed(_ speed: Double) {
        let speed = min(max(speed, 0.25), 2)
        guard speed != self.speed else { return }
        self.speed = speed
        run("player.setPlaybackRate(\(speed))")
        onStateChange?()
    }

    // MARK: Watched together

    /// Kept in step with the others in SharePlay by this, while there are any.
    @ObservationIgnored private(set) var together: EmbeddedTogether?
    /// Everyone starts together, once they all can.
    var waitsForOthers = false { didSet { if waitsForOthers != oldValue { isBuffering = waitsForOthers || playerState == 3 } } }
    /// What the player last said it was doing (YouTube's own numbers: 1 playing, 2 paused, 3 fetching).
    @ObservationIgnored private var playerState = -1
    /// When it last said where it is.
    @ObservationIgnored private var heardAt = Date.distantPast

    /// `asksAlone`: see `EmbeddedTogether`.
    func join(_ session: GroupSession<WatchTogether>?, asksAlone: Bool = false) {
        guard !isClosed else { return }
        together?.end()
        // (Opened here for everyone, and on its way: it's started for everyone, not by itself.)
        let isStarting = autoplay && !hasSettled && !isMoving
        let group = EmbeddedTogether(self, session: session, asksAlone: asksAlone)
        together = group
        if isStarting { group.begin() }
    }

    func leaveGroup() {
        together?.end()
        together = nil
    }

    @ObservationIgnored private var soundChanged = Date.distantPast

    func toggleMute() {
        // (Turned all the way down is as silent as muted.)
        if isSilent, volume < 0.02 { return setVolume(0.5) }
        soundChanged = .now
        isMuted.toggle()
        run(isMuted ? "player.mute()" : "player.unMute()")
    }

    var isSilent: Bool { isMuted || volume < 0.02 }

    func setVolume(_ value: Float) {
        soundChanged = .now
        volume = min(max(value, 0), 1)
        isMuted = volume == 0
        // (The next video starts as loud, in whichever player.)
        PlaybackPreferences.volume = volume
        run("\(isMuted ? "player.mute()" : "player.unMute()");player.setVolume(\(Int((volume * 100).rounded())))")
    }

    func changeVolume(by delta: Float) { setVolume((isMuted ? 0 : volume) + delta) }

    /// Nil: off.
    func showCaption(_ code: String?) {
        guard code.map(Self.isLanguage) ?? true else { return }
        caption = code
        run("window.chosen=\(code.map { "{languageCode:'\($0)'}" } ?? "null");captions()")
    }

    /// Its captions stand clear of KoTube's controls while those are up, as they do for YouTube's own. `inset`: how far
    /// the controls are from the picture's foot.
    func liftCaptions(_ isLifted: Bool, inset: CGFloat = 0) {
        guard let videoFrame, !isClosed else { return }
        webView.evaluateJavaScript("document.documentElement.style.setProperty('--kotube-lift','\(isLifted ? Self.captionLift + Int(min(max(inset, 0), 200)) : 0)px')", in: videoFrame, in: .page)
    }

    func toggleCaptions() {
        if caption != nil { return showCaption(nil) }
        let mine = Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        let best = mine.lazy.compactMap { code in self.captions.first { $0.id == code || $0.id.hasPrefix(code + "-") } }.first ?? captions.first
        if let best { showCaption(best.id) }
    }

    /// "en", "pt-BR": all that's ever written into the page.
    private static func isLanguage(_ code: String) -> Bool {
        (2...24).contains(code.utf8.count) && code.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 }
    }

    /// Into its Picture in Picture window, or back.
    func togglePictureInPicture() {
        guard let videoFrame else { return }
        webView.evaluateJavaScript("window.kotubePictureInPicture&&kotubePictureInPicture()", in: videoFrame, in: .page)
    }

    /// Another video has taken its place, or the player was closed: it stops for good, saved where
    /// it was, and its web view is let go.
    func close() {
        guard !isClosed else { return }
        // (It goes from here, not for everyone.)
        SharePlayModel.shared.unregister(embedded: self)
        leaveGroup()
        if isPlaying || isInPictureInPicture { pause() } else { save(force: true) }
        isClosed = true
        isPlaying = false
        StayAwake.shared.set(false, for: self)
        if Self.pictureInPicture === self { Self.pictureInPicture = nil }
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        webView.removeFromSuperview()
        holder = nil
        slots = []
        #if os(iOS)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        #endif
    }

    // MARK: Background

    #if os(iOS)
    /// Leaving the app pauses a web page's video. With background playback on, it carries on as sound:
    /// it's played again once the system has paused it.
    private func watchAppState() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.playingWhenLeft = self?.isPlaying ?? false }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.carryOnInBackground() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.playingWhenLeft = false }
        })
    }

    private func carryOnInBackground() {
        guard playingWhenLeft, !isClosed, PlaybackPreferences.backgroundPlayback, !isInPictureInPicture else { return }
        // The system pauses it a moment after the app goes: asked again until it plays (or a few tries).
        Task { [weak self] in
            for _ in 0..<6 {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, self.playingWhenLeft, !self.isClosed else { return }
                self.run("if(player.getPlayerState()!==1){player.playVideo()}")
            }
        }
    }
    #endif

    // MARK: Saving

    /// Every 30 s while playing, and on pause, the end, or leaving (as KoTube's player saves).
    @ObservationIgnored private var heldBack = false

    private func save(force: Bool) {
        // (Not over the place it was left, before that's been gone to.)
        guard leftAt == nil, position > 0, force || abs(position - lastSaved) >= 30, position != lastSaved else { return }
        guard WatchLog.maySave(videoId, at: position) else { heldBack = true; return }
        if heldBack {
            heldBack = false
            watchTime.startNewSitting()
        }
        lastSaved = position
        // History can be cleared (or iCloud can merge this record away) while it plays.
        record = context.stillStored(record) ?? {
            let new = WatchRecord(videoId: videoId, title: title, author: author, channelId: channelId, lengthSeconds: lengthSeconds)
            context.insert(new)
            return new
        }()
        record.position = position
        if record.lengthSeconds == nil, !isLive, let duration, duration > 0 { record.lengthSeconds = Incoming.length(duration.rounded()) }
        record.lastWatched = .now
        watchTime.write(into: context, now: force)
        context.saveOrLog()
    }

    // MARK: Places

    /// The places the web view can be shown (see `EmbeddedPlayerView`), as `PlayerLayerHost` hands a
    /// video's picture layer between them: the highest ranked in a window has it, the newest of equals.
    private final class Weak { weak var slot: EmbedSlot?; init(_ slot: EmbedSlot) { self.slot = slot } }
    @ObservationIgnored private var slots: [Weak] = []
    @ObservationIgnored private var entries = 0
    /// The place showing the web view now (the others show the artwork).
    private(set) var holder: ObjectIdentifier?
    /// The place keeping it after leaving its window, a moment (see `PlayerLayerHost.leftWindow`).
    @ObservationIgnored private weak var grace: EmbedSlot?
    @ObservationIgnored private var graceEnd: Task<Void, Never>?

    func shows(in slot: EmbedSlot) -> Bool { holder == ObjectIdentifier(slot) }

    func entered(_ slot: EmbedSlot, view: PlatformView) {
        guard !isClosed else { return }
        if grace === slot { grace = nil }
        entries += 1
        slot.order = entries
        slot.view = view
        slots.removeAll { $0.slot == nil || $0.slot === slot }
        slots.append(Weak(slot))
        place()
    }

    func left(_ slot: EmbedSlot) {
        slots.removeAll { $0.slot == nil || $0.slot === slot }
        if grace === slot { grace = nil }
        place()
    }

    func leftWindow(_ slot: EmbedSlot) {
        guard shows(in: slot) else { place(); return }
        grace = slot
        graceEnd?.cancel()
        graceEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, self.grace != nil else { return }
            self.grace = nil
            self.place()
        }
    }

    /// Moves the web view to the best place showing. With none, it stays where it was (still playing).
    private func place() {
        guard !isClosed else { return }
        let best = slots.compactMap(\.slot)
            .filter { $0.view?.window != nil || $0 === grace }
            .max { ($0.rank.rawValue, $0.order) < ($1.rank.rawValue, $1.order) }
        guard let best, let view = best.view else { return }
        if webView.superview !== view {
            view.addSubview(webView)
        }
        webView.frame = view.bounds
        #if os(iOS)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #else
        webView.autoresizingMask = [.width, .height]
        #endif
        if holder != ObjectIdentifier(best) { holder = ObjectIdentifier(best) }
    }

    // MARK: The page

    private static func makeWebView(messages: MessageProxy) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        #endif
        configuration.userContentController.add(messages, name: "kotube")
        // In YouTube's player frame: tells where its `<video>` is, and moves it into Picture in Picture.
        configuration.userContentController.addUserScript(WKUserScript(source: videoFrameScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        #if os(macOS)
        let view = UntouchedWebView(frame: .zero, configuration: configuration)
        #else
        let view = WKWebView(frame: .zero, configuration: configuration)
        #endif
        #if os(iOS)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        // KoTube's controls are over it: YouTube's player takes no touches of its own.
        view.isUserInteractionEnabled = false
        #else
        view.setValue(false, forKey: "drawsBackground")
        #endif
        return view
    }

    #if os(macOS)
    /// KoTube's controls are over it: YouTube's player takes no clicks, scrolls or keys of its own.
    private final class UntouchedWebView: WKWebView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { false }
    }
    #endif

    /// How far up captions go for KoTube's controls: over the bar, with a little to spare.
    #if os(macOS)
    private static let captionLift = 84
    #else
    private static let captionLift = 64
    #endif

    private static let videoFrameScript = """
    (function(){
      if (window.top === window || !/youtube/.test(location.host)) return;
      var style = document.createElement('style');
      style.textContent = '.ytp-caption-window-bottom{transition:transform .25s;transform:translateY(calc(-1 * var(--kotube-lift, 0px)))}';
      document.documentElement.appendChild(style);
      function floating(v){ return v.webkitPresentationMode === 'picture-in-picture' || document.pictureInPictureElement === v }
      function say(v){
        try{ window.webkit.messageHandlers.kotube.postMessage({type:'video', pip: floating(v),
          canPip: !!((v.webkitSupportsPresentationMode && v.webkitSupportsPresentationMode('picture-in-picture')) || document.pictureInPictureEnabled)}) }catch(e){}
      }
      function hook(v){
        if (v.__kotube) return; v.__kotube = true;
        v.addEventListener('webkitpresentationmodechanged', function(){ say(v) });
        v.addEventListener('enterpictureinpicture', function(){ say(v) });
        v.addEventListener('leavepictureinpicture', function(){ say(v) });
        v.addEventListener('loadedmetadata', function(){ say(v) });
        say(v);
      }
      function look(){ var v = document.querySelector('video'); if (v) hook(v) }
      new MutationObserver(look).observe(document.documentElement, {childList:true, subtree:true});
      look();
      window.kotubePictureInPicture = function(){
        var v = document.querySelector('video'); if (!v) return;
        if (v.webkitSetPresentationMode) { v.webkitSetPresentationMode(floating(v) ? 'inline' : 'picture-in-picture') }
        else if (floating(v)) { document.exitPictureInPicture() } else if (v.requestPictureInPicture) { v.requestPictureInPicture() }
      };
    })();
    """

    private var page: String {
        var muted = false
        #if DEBUG
        muted = CommandLine.arguments.contains("--demo-silent")
        #endif
        // Sent to where it starts once it's there. (Told to begin part way in, it sits for ten seconds or more far oftener.)
        let goes = autoplay && start > 0 ? "player.seekTo(\(start),true);player.playVideo();" : ""
        let id = videoId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        // (iPhone and iPad have the device's own volume.)
        #if os(macOS)
        let sound = "player.setVolume(\(Int((volume * 100).rounded())));"
        #else
        let sound = ""
        #endif
        // Its captions are only told of once it has loaded them, and it shows some of its own choosing as it does:
        // set to what was chosen here (none, to begin with) then, and again a moment into playing.
        let loadsCaptions = "if(e.data===1&&!window.asked){window.asked=true;try{player.loadModule('captions')}catch(x){}setTimeout(captions,700);setTimeout(captions,2500)}"
        let setsCaptions = "try{player.setOption('captions','track',window.chosen||{})}catch(e){}"
        return """
        <!DOCTYPE html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}#player{position:absolute;inset:0;width:100%;height:100%}</style>
        </head><body><div id="player"></div><script>
        function post(m){window.webkit.messageHandlers.kotube.postMessage(m)}
        var tag=document.createElement('script');tag.src='https://www.youtube.com/iframe_api';document.head.appendChild(tag);
        function report(){if(window.player&&player.getCurrentTime){post({type:'tick',time:player.getCurrentTime(),duration:player.getDuration(),state:player.getPlayerState(),volume:player.getVolume(),muted:player.isMuted(),live:isLive()})}}
        function isLive(){try{return player.getVideoData().isLive===true}catch(e){return false}}
        function captions(){\(setsCaptions)}
        function tracks(){try{var l=player.getOption('captions','tracklist')||[];post({type:'captions',tracks:l.map(function(t){return {code:t.languageCode,name:t.displayName||t.languageName||''}})})}catch(e){}}
        function onYouTubeIframeAPIReady(){
          window.player=new YT.Player('player',{width:'100%',height:'100%',videoId:'\(id)',host:'https://www.youtube-nocookie.com',
            playerVars:{autoplay:\(autoplay ? 1 : 0),playsinline:1,controls:0,disablekb:1,fs:0,iv_load_policy:3,start:\(autoplay ? 0 : Int(start)),rel:0,mute:\(muted ? 1 : 0),origin:'https://dev.metube.app'},
            events:{onReady:function(){\(sound)\(goes)report()},
                    onApiChange:function(){tracks();captions()},
                    onStateChange:function(e){report();\(loadsCaptions)if(e.data===0){post({type:'ended'})}},
                    onError:function(e){post({type:'error',code:e.data})}}});
          var last='';
          setInterval(function(){if(window.player&&player.getCurrentTime){var k=player.getPlayerState()+':'+player.getCurrentTime().toFixed(1)+':'+player.getDuration()+':'+player.getVolume()+player.isMuted();if(k!==last){last=k;report()}}},500);
        }
        </script></body></html>
        """
    }

    /// Hands the page's messages on, holding the playback weakly (the web view's configuration keeps it).
    private final class MessageProxy: NSObject, WKScriptMessageHandler {
        weak var playback: EmbeddedPlayback?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                guard let body = message.body as? [String: Any] else { return }
                playback?.received(body, from: message.frameInfo)
            }
        }
    }
}

extension EmbeddedPlayback: VideoTransport {
    var currentPosition: Double { position }
    var isOver: Bool { isClosed }
    func resume() { play() }
    func move(to seconds: Double) { seek(to: seconds) }
}

extension EmbeddedPlayback: GroupPlayer {
    var isReady: Bool { heard && !isClosed }
    /// (It says where it is twice a second as it plays, less often out of sight: quiet for longer, it has stopped, or an
    /// advert has its place.)
    var isMoving: Bool { playerState == 1 && Date.now.timeIntervalSince(heardAt) < 2.5 }
    var isHeldBack: Bool { playerState == 2 }
    var isFetching: Bool { playerState == 3 }
    var livePosition: Double { position + (isMoving ? min(Date.now.timeIntervalSince(heardAt), 2.5) * speed : 0) }
}

extension EmbeddedPlayback: PlayerVolume {
    var isKeyingVolume: Bool { false }
}

/// A place the embedded player's web view can be shown (see `EmbeddedPlayback.entered`).
@MainActor
final class EmbedSlot {
    let rank: PictureSlot.Rank
    fileprivate weak var view: PlatformView?
    fileprivate var order = 0
    init(_ rank: PictureSlot.Rank) { self.rank = rank }
}

/// A place for YouTube's player: takes its one web view while it's the best place on screen.
struct EmbeddedPlayerView {
    let playback: EmbeddedPlayback
    var rank: PictureSlot.Rank = .page

    /// Takes the web view while it's in a window, and gives it up when it shows another video.
    final class Container: PlatformView {
        var slot: EmbedSlot
        var playback: EmbeddedPlayback? {
            didSet {
                guard oldValue !== playback else { return }
                if let oldValue {
                    if oldValue.webView.superview === self { oldValue.webView.removeFromSuperview() }
                    oldValue.left(slot)
                }
                if window != nil { playback?.entered(slot, view: self) }
            }
        }

        init(rank: PictureSlot.Rank) {
            slot = EmbedSlot(rank)
            super.init(frame: .zero)
            #if os(iOS)
            backgroundColor = .clear
            #endif
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        #if os(iOS)
        override func didMoveToWindow() {
            super.didMoveToWindow()
            moved()
        }
        #else
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            moved()
        }
        #endif

        private func moved() {
            guard let playback else { return }
            if window != nil { playback.entered(slot, view: self) } else { playback.leftWindow(slot) }
        }
    }

    fileprivate func make() -> Container {
        let view = Container(rank: rank)
        view.playback = playback
        return view
    }

    fileprivate static func dismantle(_ view: Container) {
        view.playback = nil
    }
}

#if os(iOS)
extension EmbeddedPlayerView: UIViewRepresentable {
    func makeUIView(context: Context) -> Container { make() }
    func updateUIView(_ view: Container, context: Context) { view.playback = playback }
    static func dismantleUIView(_ view: Container, coordinator: ()) { dismantle(view) }
}
#else
extension EmbeddedPlayerView: NSViewRepresentable {
    func makeNSView(context: Context) -> Container { make() }
    func updateNSView(_ view: Container, context: Context) { view.playback = playback }
    static func dismantleNSView(_ view: Container, coordinator: ()) { dismantle(view) }
}
#endif
#endif
