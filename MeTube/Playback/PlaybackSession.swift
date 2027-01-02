import AVKit
import SwiftData
import SwiftUI

/// Owns the player for one watch page: resume position, quality cap, per-channel speed, chapters
/// and SponsorBlock skipping. Observable so the watch page and menus can follow along.
@MainActor @Observable
final class PlaybackSession {
    /// The session on screen, for menu-bar commands and keyboard shortcuts. Weak, so a page that's
    /// gone releases its player.
    private(set) static weak var current: PlaybackSession?

    let player: AVPlayer
    let videoId: String
    let channelId: String?

    private(set) var time: Double = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    /// Seconds buffered ahead of the start (for the scrubber).
    private(set) var loadedUntil: Double = 0
    private(set) var chapters: [Chapter] = []
    /// Highest resolution allowed (0 = Auto).
    private(set) var qualityCap: Int
    /// The resolutions this video offers, highest first (filled once the stream loads).
    private(set) var qualityOptions: [HLSSource.QualityOption] = []
    /// The quality the menus show as picked (0 = Auto): the kept one, or what this video has nearest
    /// below it, which is what plays (see `HLSSource.onlyVariants`).
    var pickedHeight: Int {
        guard qualityCap != 0 else { return 0 }
        return qualityOptions.first { $0.height <= qualityCap }?.height ?? qualityOptions.last?.height ?? qualityCap
    }
    /// The height actually playing right now.
    private(set) var playingHeight: Int = 0
    /// Width ÷ height of the picture: from the stream's formats at first, then from the playing video.
    /// (A 4:3 video shouldn't sit in a 16:9 box with black bars.)
    private(set) var aspectRatio: Double = 16.0 / 9.0
    private(set) var speed: Double
    private(set) var isMuted = false
    /// 0...1, remembered across videos.
    private(set) var volume: Float = PlaybackPreferences.volume
    /// Bumped when the video reaches its end (and isn't looping), so the page can move on.
    private(set) var finishedCount = 0
    /// The video played to its end and nothing followed it: play/pause is a Replay button until it's
    /// played again or moved back.
    private(set) var hasEnded = false
    /// Where it began.
    @ObservationIgnored private(set) var startedFrom: Double = 0
    /// Play this video again from the start when it ends.
    var loops = false
    /// `stop()` detached the player for good (SharePlay hand-off): a page coming back needs a new session.
    private(set) var isStopped = false
    /// Playing in a Picture in Picture window, which outlives the page.
    private(set) var isInPictureInPicture = false
    /// A video opening now carries on from here, wherever it was last left (a stream that's refused and
    /// tried again on another route included).
    @ObservationIgnored static var nextStart: (videoId: String, seconds: Double, at: Date)?
    static func start(for videoId: String) -> Double? {
        guard let nextStart, nextStart.videoId == videoId, Date.now.timeIntervalSince(nextStart.at) < 25 else { return nil }
        return nextStart.seconds
    }
    /// The video come to as the next of several (a mix or playlist, the queue, Up Next, Autoplay), and when.
    @ObservationIgnored private static var nextInTurn: (videoId: String, at: Date)?
    static func comesInTurn(_ videoId: String) { nextInTurn = (videoId, .now) }
    /// Come to just now as the next of several (not opened by hand).
    static func comesInTurnNow(_ videoId: String) -> Bool {
        guard let nextInTurn else { return false }
        return nextInTurn.videoId == videoId && Date.now.timeIntervalSince(nextInTurn.at) < 60
    }
    /// A song starts at its beginning however it's come to, as in any music player, not where it was once
    /// left. A long recording (a concert, an hour's mix) opened by itself is taken up where it stopped.
    static func startsOver(id: String, title: String, channelId: String?, author: String?, length: Int?) -> Bool {
        guard isSong(id: id, title: title, channelId: channelId, author: author, length: length) else { return false }
        if let nextInTurn, nextInTurn.videoId == id, Date.now.timeIntervalSince(nextInTurn.at) < 300 { return true }
        return (length ?? 0) <= WatchKind.longestSong
    }
    /// Where a video opening now starts, in either player: the moment asked for (a link, another device, a
    /// stream fetched again), else where it was left. Nearly finished, or a song: the beginning.
    static func startingPlace(id: String, title: String, channelId: String?, author: String?, length: Int?, left: Double, in context: ModelContext) -> Double {
        if let chosen = start(for: id) { return chosen }
        guard let length, left > 5, !Watched.isFinished(position: left, length: Double(length)),
              !startsOver(id: id, title: title, channelId: channelId, author: author, length: length) else { return 0 }
        // (Known as music from before this launch, with nothing in its title to say so.)
        return length <= WatchKind.longestSong && context.isLoggedAsMusic(id) ? 0 : left
    }
    static func isSong(id: String, title: String, channelId: String?, author: String?, length: Int?) -> Bool {
        VideoKinds.tag(for: id) == WatchKind.music || FeedView.isKnownMusic(id)
            || WatchKind.looksLikeSong(WatchKind.Viewing(videoId: id, title: title, channelId: channelId, channelName: author, length: length, tagged: nil))
    }
    /// Holds the session (and its PiP layer) while PiP runs after its page has closed.
    @ObservationIgnored private(set) static var pictureInPicture: (PlaybackSession, AnyObject)?
    private(set) var audioOptions: [AVMediaSelectionOption] = []
    /// YouTube's caption tracks for this video and, on iPhone, iPad and Mac, captions made on this
    /// device (`DeviceCaptions`).
    let captionTracks: [CaptionTrack]
    private(set) var selectedAudio: AVMediaSelectionOption?
    private(set) var selectedCaption: CaptionTrack?
    /// The caption on screen right now. Mac and iPhone draw captions themselves; Apple TV's player
    /// shows the same tracks from the stream's subtitle group.
    private(set) var captionText: String?
    @ObservationIgnored private var captionCues: [HLSSource.Cue] = []
    /// Where captions made on this device stand, in the caption's place while there's no line to
    /// show: "Getting captions ready…", or why they can't be made.
    private(set) var captionStatus: String?
    #if !os(tvOS)
    @ObservationIgnored private var deviceCaptions: Task<Void, Never>?
    @ObservationIgnored private var deviceCaptionsDone = false
    /// Where the captions being made now started (they work on from there to the end first).
    @ObservationIgnored private var deviceCaptionsFrom = 0.0
    #endif
    private(set) var skipSegments: [SponsorBlock.Segment] = []
    /// The segment just skipped; shown as "Skipped Sponsor · Undo" for a few seconds.
    private(set) var lastSkip: SponsorBlock.Segment?

    @ObservationIgnored private var source: HLSSource  // keeps the resource-loader delegate alive
    @ObservationIgnored private var record: WatchRecord
    /// Real viewing time for the watch log (the yearly recap).
    @ObservationIgnored private let watchTime: WatchTimeTracker
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored let details: VideoDetails
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    /// A download that stops part-way: its file is damaged.
    @ObservationIgnored private var fileObserver: NSObjectProtocol?
    @ObservationIgnored private var externalObservation: NSKeyValueObservation?
    /// Told when the video ends (not when looping), and when play state, rate or position jump changes.
    @ObservationIgnored var onFinished: (() -> Void)?
    /// The stream itself failed (YouTube refused it): the page reloads the video on another route.
    @ObservationIgnored var onStreamFailed: ((StreamWatch.Trouble) -> Void)?
    /// Play was asked of it once it had been stopped for another video.
    @ObservationIgnored var onNeedsReload: (() -> Void)?
    @ObservationIgnored private var streamWatch: StreamWatch?
    @ObservationIgnored private var itemStatusObservation: NSKeyValueObservation?
    @ObservationIgnored var onStateChange: (() -> Void)?
    /// Told once, half a minute before the end.
    @ObservationIgnored var onNearEnd: (() -> Void)?
    @ObservationIgnored private var nearEndTold = false
    /// In the last ten seconds: more or less like this can be said, in passing.
    private(set) var asksTaste = false
    @ObservationIgnored private var tasteAnswered = false
    /// It has been waiting for data for a few seconds: said over the picture.
    private(set) var isConnectionWeak = false
    /// Bytes of this item's traffic already counted (see `DataUsage`).
    @ObservationIgnored private var countedBytes: Int64 = 0
    @ObservationIgnored private var lastCounted = Date.distantPast
    /// The length last reported, so the lock screen learns it once the stream has loaded.
    @ObservationIgnored private var reportedDuration: Double?
    @ObservationIgnored private var backgroundObserver: NSObjectProtocol?
    #if !os(macOS)
    @ObservationIgnored private var foregroundObserver: NSObjectProtocol?
    #endif
    @ObservationIgnored private var lastSaved: Double = 0
    /// When this player last wrote the video's History entry: a later time there was written by
    /// another device (watching it there since), and a player left paused here doesn't undo that.
    @ObservationIgnored private var wroteAt = Date.distantPast
    /// Played (or moved by hand) here since its place was last saved.
    @ObservationIgnored private var movedSinceSave = false
    @ObservationIgnored private var importObserver: NSObjectProtocol?
    @ObservationIgnored private var dealtWith = SponsorBlock.Dealt()
    @ObservationIgnored private var clearSkipTask: Task<Void, Never>?
    #if !os(tvOS)
    /// Set by the on-screen player so keyboard shortcuts and menu commands reach it.
    @ObservationIgnored private(set) var commands = PlayerCommands()
    /// The player on screen that gave them.
    @ObservationIgnored private var commandsFrom: UUID?

    /// They hold the player's view, which holds this: taken back as it goes (`dropCommands`), or a video
    /// would never be let go.
    func take(_ commands: PlayerCommands, from player: UUID) {
        guard !isStopped else { return }
        self.commands = commands
        commandsFrom = player
    }

    /// `player` has gone. (Another, full screen or the page under it, may have given its own since.)
    func dropCommands(from player: UUID? = nil) {
        guard player == nil || player == commandsFrom else { return }
        commands = PlayerCommands()
        commandsFrom = nil
    }
    #endif
    #if os(tvOS)
    @ObservationIgnored private weak var controller: AVPlayerViewController?
    @ObservationIgnored private var shownChapterStart: Double?
    #endif

    #if os(macOS)
    private static let backgroundNotification = NSApplication.willTerminateNotification
    #else
    private static let backgroundNotification = UIApplication.didEnterBackgroundNotification
    #endif

    static let speeds = PlaybackPreferences.speeds.map { AVPlaybackSpeed(rate: Float($0), localizedName: formatSpeed($0)) }

    init(source: HLSSource, details: VideoDetails, context: ModelContext, autoplay: Bool, audioOnly: Bool = false) {
        self.source = source
        self.context = context
        self.details = details
        videoId = details.id
        channelId = details.channelId
        watchTime = WatchTimeTracker(details: details)
        var upright = false
        if let format = details.formats.first(where: { $0.hasVideo && ($0.width ?? 0) > 0 && ($0.height ?? 0) > 0 }),
           let width = format.width, let height = format.height {
            aspectRatio = Double(width) / Double(height)
            upright = width < height
            // A Short (upright, three minutes or less): kept out of Continue Watching, Recap and taste.
            if !details.isLive, ShortVideos.fits(width: width, height: height, length: details.lengthSeconds) { ShortVideos.note([details.id]) }
        }
        WatchLog.opened(details.id)
        #if os(tvOS)
        captionTracks = details.captions
        #else
        captionTracks = details.captions + (details.isLive ? [] : DeviceCaptions.track.map { [$0] } ?? [])
        #endif
        let cap = PlaybackPreferences.qualityHeight
        // In a SharePlay session for this video the group decides position, play state and speed.
        let followsGroup = SharePlayModel.shared.isWatching(details.id)
        // Everyone starts at normal speed: a remembered per-channel speed on one device would otherwise
        // become the whole group's speed (and be saved on everyone else's).
        let speed = followsGroup ? 1.0 : (details.channelId.flatMap { context.channelSettings(for: $0)?.speed } ?? PlaybackPreferences.defaultSpeed)
        qualityCap = cap
        self.speed = speed

        let startsAsSound = audioOnly && source.localPackage == nil && !followsGroup
        isAudioOnly = startsAsSound
        isCarriedSound = startsAsSound
        // The quality last picked plays as if picked here: only that resolution is offered, from the
        // first segment (Auto's limit is set below, once the session exists to ask). A download, or a
        // SharePlay group, takes it as a ceiling instead.
        if cap != 0, source.localPackage == nil, !followsGroup { source.lockedHeight = cap }
        let item = source.makePlayerItem(audioOnly: startsAsSound)
        if cap != 0 { item.preferredMaximumResolution = Self.size(height: cap, portrait: upright) }
        let player = AVPlayer(playerItem: item)
        player.defaultRate = Float(speed)
        player.volume = PlaybackPreferences.volume
        #if DEBUG
        // `--demo-silent`: checks that open a video make no sound.
        if CommandLine.arguments.contains("--demo-silent") { player.isMuted = true }
        #endif
        // While a video is playing on screen the display stays awake and the device doesn't lock (iPhone,
        // iPad, Mac and Apple TV alike); paused, or playing only as sound, it sleeps as usual.
        player.preventsDisplaySleepDuringVideoPlayback = true
        self.player = player

        let record = context.watchRecord(for: details.id) ?? {
            let new = WatchRecord(videoId: details.id, title: details.title, author: details.author,
                                  channelId: details.channelId, lengthSeconds: details.lengthSeconds)
            context.insert(new)
            return new
        }()
        // Seen before (left part-way through, or finished): moving through it now is looking for a part.
        knownVideo = record.position > 30
        record.lastWatched = .now
        record.title = details.title
        record.lengthSeconds = details.lengthSeconds ?? record.lengthSeconds
        // (A record can have come without them: an import, a link, another device.)
        record.author = details.author ?? record.author
        record.channelId = details.channelId ?? record.channelId
        self.record = record
        wroteAt = record.lastWatched
        // Written down once the picture is on its way: a save goes to disk, to iCloud and through every page
        // that shows the library, and the video waited for it. (Left or paused before then, it's saved there.)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            Self.keepOpening(details, in: context)
        }

        // Resume automatically, without asking (HIG: Playing video), unless it was nearly finished or it's a song.
        // (Watched together, it joins the others where they are, unless it was opened here for them.)
        let joinsGroup = SharePlayModel.shared.joins(details.id)
        let start = joinsGroup ? 0 : Self.startingPlace(id: details.id, title: details.title, channelId: details.channelId, author: details.author,
                                                        length: details.lengthSeconds ?? record.lengthSeconds, left: record.position, in: context)
        if start > 0 {
            player.seek(to: CMTime(seconds: start, preferredTimescale: 600))
            time = start
            takingUp = TakingUp(place: start, slack: 12)
        }
        lastTime = time
        startedFrom = time
        wasPlayingAtTrouble = autoplay
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        // The system speed menus (and SharePlay) change the rate directly; remember the choice per channel.
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
            let rate = Double(player.rate)
            Task { @MainActor in self?.rateChanged(rate) }
        }
        #if os(iOS)
        // On to a TV over AirPlay, or back: Auto asks for what suits the screen it's on.
        externalObservation = player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, !self.isStopped else { return }
                self.setBehindScreen(self.isAppInBackground)
                self.applyAutoCap()
            }
        }
        #endif
        setInfo(description: details.description)
        if autoplay {
            // Whatever was playing (the page this one was opened from, say) stops first: one video at a time.
            PlaybackSession.current?.pause()
            PlaybackSession.current = self
            // (Not if the sleep timer has just stopped what was playing and this one came next by itself:
            // it was on its way in. One opened by hand plays.)
            let inTurn = Self.comesInTurnNow(details.id)
            if !joinsGroup, !(SleepTimer.shared.holdsPlayback && inTurn) { player.play() }
            // Come to by itself in a sleep timer's last quarter hour: heard half asleep, if at all.
            if inTurn, let left = SleepTimer.shared.left(), left.seconds < 15 * 60 { noteAsleep() }
        }
        #if DEBUG
        if let way = DemoLaunch.timelineTest { Task { [weak self] in await self?.testTimeline(way) } }
        #endif
        // Watched further on another device while this one sat paused: it moves to there, so playing on
        // here carries on from the furthest point rather than going back.
        CloudSync.shared.start()
        importObserver = NotificationCenter.default.addObserver(forName: CloudSync.didImport, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.catchUp() }
        }
        // Positions save every 30 s while playing; also save the moment the app is backgrounded or quit,
        // so a swipe-away or ⌘Q never loses where you were.
        backgroundObserver = NotificationCenter.default.addObserver(forName: Self.backgroundNotification, object: nil,
                                                                    queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.savePosition(self.place, force: true)
                self.isAppInBackground = true
                self.setBehindScreen(true)
            }
        }
        #if !os(macOS)
        // Back from the background: the system paused the video and may have let go of its picture,
        // which then shows as black until the next frame. Asking for the frame at the same time draws it.
        foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isStopped else { return }
                self.isAppInBackground = false
                // (Straight away, rather than at the next quarter-second tick: the page is drawn with the right time.)
                self.time = self.place
                self.setBehindScreen(false)
                // Paused, the picture can be blank until a frame is asked for. Playing, the next frame comes by
                // itself: asking for one then would stop the sound for a moment.
                guard self.player.currentItem?.status == .readyToPlay, self.player.rate == 0 else { return }
                self.player.seek(to: self.player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
        #endif
        item.preferredMaximumResolution = resolution(forCap: cap)
        applyBuffer()
        observe(item)
        watchDeviceHeat()
        updateAutoLimit()
        SharePlayModel.shared.register(player: player, videoId: details.id)
        // Opened here for everyone: should the group have held it back as it joined, or taken it to the beginning (where one
        // of the others was ready first), it's started for them all from its place.
        if player.rate != 0, followsGroup, !joinsGroup {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, !self.isStopped, SharePlayModel.shared.begins(self.videoId) else { return }
                if self.startedFrom > 5, self.place < 4 { self.seek(to: self.startedFrom, byHand: false) }
                if self.player.rate == 0, self.place <= self.startedFrom + 0.3 { self.player.play() }
            }
        }
        source.onQualitiesLoaded = { [weak self] options in
            self?.qualityOptions = options
            self?.refreshTVControls()
        }
        #if os(iOS)
        // Made with the app already in the background (the next one in a playlist, the phone locked).
        if UIApplication.shared.applicationState == .background {
            isAppInBackground = true
            setBehindScreen(true)
        }
        #endif
        Task { await loadSkipSegments() }
        Task { await loadMediaOptions() }
        #if DEBUG
        DemoLaunch.exerciseSeeking(player)
        #endif
    }

    /// Failure and end-of-video for the stream playing (again after switching to or from audio only).
    private func observe(_ item: AVPlayerItem) {
        if streamWatch == nil {
            let watch = StreamWatch(player: player)
            watch.onTrouble = { [weak self] trouble in
                guard let self, !self.isStopped, !self.hasEnded else { return }
                // (One that never ran says nothing: what was wanted of it still is. And the player can have
                // stopped without word of it having come here yet.)
                if self.hasRun { self.wasPlayingAtTrouble = self.isPlaying || self.wasJustPlaying || self.playsOnArrival || (self.isScrubbing && self.resumeAfterScrub) }
                self.onStreamFailed?(trouble)
            }
            watch.onWaiting = { [weak self] waiting in
                guard let self, self.isConnectionWeak != waiting else { return }
                withAnimation(.smooth(duration: 0.25)) { self.isConnectionWeak = waiting }
            }
            watch.length = details.isLive ? nil : details.lengthSeconds.map(Double.init)
            streamWatch = watch
        }
        // (A download plays from its file: nothing to fetch again.)
        streamWatch?.isFile = source.localPackage != nil
        if source.localPackage == nil { streamWatch?.follow(item) }
        if let fileObserver { NotificationCenter.default.removeObserver(fileObserver) }
        fileObserver = source.localPackage == nil ? nil : NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.streamWatch?.report(.failed) }
        }
        itemStatusObservation?.invalidate()
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            #if os(tvOS)
            // Its length is known now: the next video can be offered near the end of it.
            if item.status == .readyToPlay { Task { @MainActor in self?.refreshProposal() } }
            #endif
            guard item.status == .failed else { return }
            Log.playback.error("stream failed: \(item.error?.logged ?? "?", privacy: .public) \((item.error as NSError?)?.userInfo.description ?? "")")
            Task { @MainActor in self?.streamWatch?.report(.of(item.error)) }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // (Cut off part-way isn't its end: see `StreamWatch`.)
                if self.source.localPackage == nil, let item = self.player.currentItem, self.streamWatch?.endedEarly(item) == true { return }
                self.reachedEnd()
            }
        }
    }

    // MARK: Playback

    var currentPosition: Double {
        // On its way somewhere: that's where it is. Asked for its time meanwhile, the player answers only once
        // it's there, and the whole app waits (with Bluetooth headphones, a third of a second for each seek).
        if isMoving || isArriving, let arriving { return arriving }
        // (The same as it starts playing again there.)
        if let arriving, arrived != .distantFuture, Date.now.timeIntervalSince(arrived) < 0.4 { return arriving }
        let t = player.currentTime().seconds
        return t.isFinite ? t : recordedPosition
    }

    /// Where a seek under way is going. (One that never reports back stops counting after a moment.)
    @ObservationIgnored private var arriving: Double?
    @ObservationIgnored private var leftFor = Date.distantPast
    @ObservationIgnored private var arrived = Date.distantFuture
    private var isArriving: Bool { arriving != nil && arrived == .distantFuture && Date.now.timeIntervalSince(leftFor) < 3 }
    @ObservationIgnored private var moves = 0
    /// The player has a seek under way and hasn't said it's there, however long that takes (`isArriving` stops
    /// counting after a moment, so the bar isn't held for good): it isn't asked for its time, or to play.
    @ObservationIgnored private var isMoving = false

    /// Pauses, noting where: asked for its time straight afterwards, the player answers only once the sound
    /// output has stopped, and the app waits.
    private func pausePlayer() {
        // (On its way somewhere, that's already noted.)
        if !isMoving, !isArriving, player.rate != 0, player.currentItem?.status == .readyToPlay {
            let now = player.currentTime().seconds
            if now.isFinite { arriving = now; arrived = .now }
        }
        player.pause()
    }

    /// Seeks, noting where to until it's there. `then` is told whether this was still the latest seek.
    private func move(to seconds: Double, tolerance: CMTime, then: (@MainActor (_ latest: Bool) -> Void)? = nil) {
        moves += 1
        let move = moves
        arriving = seconds
        leftFor = .now
        arrived = .distantFuture
        // (Not ready, it may never say.)
        isMoving = player.currentItem?.status == .readyToPlay
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] done in
            Task { @MainActor in
                guard let self else { return }
                let latest = self.moves == move
                #if DEBUG
                if DemoLaunch.timelineTest != nil { print("seek \(move) to \(Int(seconds)): \(done) after \(Int(Date.now.timeIntervalSince(self.leftFor) * 1000)) ms, latest \(latest), plays \(self.playsOnArrival), scrubbing \(self.isScrubbing), rate \(self.player.rate), waits \(self.player.reasonForWaitingToPlay?.rawValue ?? "-")") }
                #endif
                if latest { self.arrived = .now; self.isMoving = false }
                then?(latest)
                // (Held by the bar still, or on to somewhere else by now: not yet.)
                if self.moves == move, !self.isScrubbing { self.playOnArrival() }
            }
        }
    }

    /// Where History has this video. Its record can be deleted while the video plays (two devices' copies
    /// folded into one after iCloud brings one in, or History cleared), and a deleted record can't be
    /// read: then where it was last saved from here.
    private var recordedPosition: Double {
        record.isDeleted || record.modelContext == nil ? max(lastSaved, time) : record.position
    }

    /// How far it's buffered, read from the player (not observed): for views that are out of sight
    /// and mustn't redraw each time more arrives.
    var currentLoadedUntil: Double {
        guard let range = player.currentItem?.loadedTimeRanges.last?.timeRangeValue else { return loadedUntilUnobserved }
        let until = (range.start + range.duration).seconds
        return until.isFinite ? until.rounded() : loadedUntilUnobserved
    }

    private var loadedUntilUnobserved: Double { _loadedUntil }

    /// A live stream: the scrubber covers the rewindable window and the time shows LIVE.
    var isLive: Bool { details.isLive }

    /// Within a few seconds of the live edge.
    var isAtLiveEdge: Bool {
        guard isLive, let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue else { return true }
        return (range.start + range.duration).seconds - time < 12
    }

    /// Back to the live edge.
    func goLive() {
        guard let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue else { return }
        player.seek(to: range.start + range.duration)
        resume()
    }

    #if DEBUG
    private static let demoLength = DemoLaunch.value("--demo-length").flatMap(Double.init)
    #endif
    var duration: Double? {
        // Live: the end of what can be played so far (the bar fills up to the live edge).
        if isLive, let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue {
            let end = (range.start + range.duration).seconds
            return end.isFinite && end > 0 ? end : nil
        }
        #if DEBUG
        // `--demo-length <seconds>`: as if the video were that long (whether the player's times fit).
        if let length = Self.demoLength { return length }
        #endif
        let d = player.currentItem?.duration.seconds ?? .nan
        return d.isFinite && d > 0 ? d : details.lengthSeconds.map(Double.init)
    }

    /// Makes this the playing session: whatever was playing before (another watch page still in the
    /// navigation stack, say) is paused so two videos never play at once.
    func activate() {
        #if !os(tvOS)
        if deviceCaptions == nil { followDeviceCaptions(to: currentPosition) }
        #endif
        guard PlaybackSession.current !== self else { return }
        PlaybackSession.current?.pause()
        PlaybackSession.current = self
    }

    func resume() {
        #if os(tvOS)
        if handingOver { return }
        #endif
        // Another video took over (one opened in another window): this one's stream has gone, and its page fetches it again.
        if isStopped { onNeedsReload?(); return }
        // At its end, "play" (the lock screen, headphones, a keyboard) means play it again.
        if hasEnded { replay(); return }
        isPausedByHand = false
        wasPlayingAtTrouble = true
        activate()
        // (On its way somewhere: asked to play now, the player holds the app up until it's there.)
        if isMoving { playsOnArrival = true; watchForSlowArrival(); return }
        player.play()
    }

    func restart() {
        // (A seek that reports back needs a video ready to play. One that failed or is being swapped
        // goes to the start without a report.)
        takingUp = nil
        lastTime = 0
        dealtWith.startAgain()
        isPausedByHand = false
        guard player.currentItem?.status == .readyToPlay else {
            player.seek(to: .zero)
            hasEnded = false
            activate()
            player.play()
            return
        }
        // The thumbnail stays over the picture until the player is back at the start: a player at
        // its end has no frame to show, and uncovering it sooner would flash black.
        player.seek(to: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isStopped else { return }
                self.hasEnded = false
                // (Paused, or left, before it got there.)
                guard !self.isPausedByHand else { return }
                self.activate()
                self.player.play()
            }
        }
    }

    /// From the Replay button, once the video has ended: the start again, as a viewing of its own
    /// (another play, and a rewatch, wherever those are counted).
    func replay() {
        TasteSignals.note(.restarted, videoId: videoId, text: details.title)
        restartedHere = true
        watchTime.write(into: context, now: true)
        watchTime.startNewSitting()
        restart()
    }

    func togglePlayPause() {
        if hasEnded { replay() } else if player.rate == 0, !playsOnArrival { resume() } else { pause() }
    }

    /// Playing, or about to once it's where it's going.
    var isPlayingOn: Bool { isPlaying || playsOnArrival }
    /// Asked to play, and playing once it's there.
    var isAboutToPlay: Bool { playsOnArrival }

    /// What the play/pause button shows and says.
    var playSymbol: String { hasEnded ? "arrow.counterclockwise" : isPlayingOn ? "pause.fill" : "play.fill" }
    var playLabel: String { hasEnded ? "Replay" : isPlayingOn ? "Pause" : "Play" }

    func pause() {
        endSoundBridge(playing: false)
        let wasOnItsWay = playsOnArrival
        playsOnArrival = false
        savePosition(place, force: true)
        pausePlayer()
        isPausedByHand = true
        updateStayAwake()
        // (Its player was stopped already, and says nothing.)
        if wasOnItsWay { isBuffering = false; onStateChange?() }
    }

    /// Paused, rather than stopped by a stream that failed: one fetched again meanwhile stays paused.
    @ObservationIgnored private var isPausedByHand = false
    @ObservationIgnored private var stoppedAt = Date.distantPast

    /// Stopped by something else, and nothing since has said it should stay so.
    var waitsToCarryOn: Bool { player.rate == 0 && !isPausedByHand && !hasEnded && !isStopped }
    /// Playing, or it was until a moment ago: the system stops the player as it takes the sound.
    var wasJustPlaying: Bool { player.rate != 0 || (waitsToCarryOn && Date.now.timeIntervalSince(stoppedAt) < 2) }

    /// Watching together: the group's position, play state and speed come from SharePlay.
    private var followsGroup: Bool { SharePlayModel.shared.isWatching(videoId) }

    /// `byHand`: moved by the person (the scrubber, a chapter, a time in the description), which says
    /// something about how it's watched; not when carrying on from another device.
    ///
    /// `thenPlay`: playing on from there, once it's there. (Asked to play while the seek is still under way,
    /// the player holds the app up until it's done: a third of a second or more with Bluetooth headphones,
    /// whose sound is stopped and started again by every seek.)
    func seek(to seconds: Double, byHand: Bool = true, thenPlay: Bool = false) {
        endSoundBridge()
        if byHand { noteSeek(from: place, to: seconds) }
        hasEnded = false
        movedSinceSave = true
        let clamped = max(0, min(seconds, (duration ?? seconds) - 1))
        // (While its stream is still coming, or is being fetched again, that's where the next one starts.)
        takingUp = player.currentItem?.status == .readyToPlay ? nil : TakingUp(place: clamped)
        time = clamped
        lastTime = clamped
        updateCurrentChapter()
        // The caption for where it lands, at once (paused, nothing else would change it).
        updateCaption(at: clamped)
        #if !os(tvOS)
        followDeviceCaptions(to: clamped)
        #endif
        defer { onStateChange?() }
        // A little tolerance lets AVPlayer start from a nearby keyframe instead of decoding up to the
        // exact frame: seeks land almost instantly and are still within a fraction of a second. Not in
        // SharePlay, where everyone must land on exactly the same moment.
        let tolerance = followsGroup ? CMTime.zero : CMTime(seconds: 0.4, preferredTimescale: 600)
        // (Moved again before it got there, by a skip say: still to play on.)
        let plays = thenPlay || playsOnArrival
        guard plays, player.currentItem?.status == .readyToPlay else {
            move(to: clamped, tolerance: tolerance)
            if plays { player.play() }
            playsOnArrival = false
            return
        }
        playsOnArrival = true
        move(to: clamped, tolerance: tolerance)
        watchForSlowArrival()
    }
    /// Moving, and to play on once there: not if it's paused, or left, on the way.
    private var playsOnArrival = false

    private func playOnArrival() {
        guard playsOnArrival, !isStopped else { return }
        playsOnArrival = false
        if isBuffering { isBuffering = false }
        player.play()
    }

    /// A place that takes a while to come (it isn't loaded yet): the spinner shows, and then it's asked to play
    /// all the same. Left paused, the player can wait for a far part of a stream for a long time, and one
    /// asked to play fetches it at once. (By then the sound has long been stopped, so asking holds nothing up.)
    private func watchForSlowArrival() {
        let move = moves
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.4))
            guard let self, self.moves == move, self.playsOnArrival, !self.isStopped else { return }
            if !self.isBuffering { self.isBuffering = true }
            try? await Task.sleep(for: .seconds(0.6))
            guard self.moves == move, self.playsOnArrival, !self.isStopped, !self.isScrubbing else { return }
            self.playsOnArrival = false
            #if DEBUG
            let asked = Date.now
            #endif
            self.player.play()
            // (Asked to play, it drops the seek and goes there by itself: nothing waits on that any longer.)
            self.isMoving = false
            self.arrived = .now
            #if DEBUG
            if DemoLaunch.timelineTest != nil { print("slow to come: asked to play, which took \(Int(Date.now.timeIntervalSince(asked) * 1000)) ms") }
            #endif
        }
    }

    /// Chosen by hand: a part someone wanted.
    func jump(to chapter: Chapter) {
        TasteSignals.note(.chapter, videoId: videoId, text: details.title)
        seek(to: chapter.start)
    }

    /// Skips back and forward so far, however they were asked for (buttons, double taps, keys, the
    /// lock screen): the player's skip arrows turn on each.
    private(set) var skipsBack = 0
    private(set) var skipsAhead = 0

    func skip(by delta: Double) {
        if delta < 0 { skipsBack += 1 } else { skipsAhead += 1 }
        if delta < 0 {
            rewinds += 1
            // Gone back over, again and again: something worth hearing twice.
            if rewinds == 3 { TasteSignals.note(.rewound, videoId: videoId, text: details.title) }
            // Twice over the same half minute: that part.
            if let last = lastRewind, abs(last - currentPosition) < 30 { TasteSignals.note(.replayedPart, videoId: videoId, text: details.title, seconds: currentPosition, length: duration) }
            lastRewind = currentPosition
        } else {
            skipsForward += 1
            // Hurried through: not so interesting after all (a long one, a lot of it).
            if skipsForward == 12, !knownVideo, !restartedHere, !throughNoted, !SleepTimer.shared.isActive, let length = duration, length > 300, length < 3600 {
                throughNoted = true
                TasteSignals.note(.skippedThrough, videoId: videoId, text: details.title)
            }
        }
        let target = place + delta
        seek(to: target)
        if delta < 0 { showCaptionsBriefly(from: max(0, target)) }
    }

    /// Where captions put on by going back go away again (nil: none showing that way).
    @ObservationIgnored private var briefCaptionsUntil: Double?

    /// Going back, usually to catch what was said: captions for the next 20 seconds of the video, then
    /// off again by themselves. Only when none were chosen, and not when nothing is on screen to read.
    private func showCaptionsBriefly(from position: Double) {
        guard !isAudioOnly, !isBehindScreen, !isAppInBackground else { return }
        if briefCaptionsUntil == nil {
            guard selectedCaption == nil else { return }  // chosen: left as they are
            // A ready-made track (captions made on this device take a while and work the processor).
            #if os(tvOS)
            let ready = captionTracks
            #else
            let ready = captionTracks.filter { !DeviceCaptions.isDeviceTrack($0) }
            #endif
            #if DEBUG
            // `--demo-no-english-captions`: as if a video had none in English (checks the translated ones).
            let pool = CommandLine.arguments.contains("--demo-no-english-captions") ? ready.filter { !$0.language.hasPrefix("en") } : ready
            #else
            let pool = ready
            #endif
            guard let track = Self.englishCaptions(among: pool) else { return }
            selectCaption(track)
        }
        briefCaptionsUntil = position + 20
    }

    /// English to read: English captions, else English made automatically, else another track that
    /// YouTube translates into English.
    static func englishCaptions(among tracks: [CaptionTrack]) -> CaptionTrack? {
        let english = tracks.filter { $0.language.lowercased().hasPrefix("en") }
        if let track = english.first(where: { !$0.isAuto }) ?? english.first { return track }
        guard let source = tracks.first(where: { !$0.isAuto }) ?? tracks.first,
              var components = URLComponents(string: source.url) else { return nil }
        components.queryItems = (components.queryItems ?? []).filter { $0.name != "tlang" } + [URLQueryItem(name: "tlang", value: "en")]
        guard let url = components.url?.absoluteString else { return nil }
        return CaptionTrack(url: url, language: "en", name: "English (auto-translated)", isAuto: true)
    }

    /// Captions from going back that have had their time: off again.
    private func endBriefCaptions(at seconds: Double) {
        guard let until = briefCaptionsUntil, seconds > until else { return }
        selectCaption(nil)
    }
    // MARK: How it's watched (see `TasteSignals.Act`)

    /// Seen before this sitting.
    @ObservationIgnored private var knownVideo = false
    /// Started again from the beginning in this sitting.
    @ObservationIgnored private var restartedHere = false
    @ObservationIgnored private var skimNoted = false
    @ObservationIgnored private var throughNoted = false
    @ObservationIgnored private var skippedForward = 0.0

    /// A move by hand through the video: to its start again after a while (wanted again), to its end
    /// after little of it (not for them, unless it was seen before: then it's looking for a part), or
    /// through most of it.
    private func noteSeek(from: Double, to: Double) {
        guard let length = duration, length > 120, !isLive, !followsGroup, from.isFinite, to.isFinite else { return }
        if to < 5, from > 60 {
            if !restartedHere {
                restartedHere = true
                TasteSignals.note(.restarted, videoId: videoId, text: details.title)
            }
            return
        }
        guard to > from + 5 else { return }
        skippedForward += to - from
        let watchedShare = watchTime.watchedSeconds / length
        guard watchedShare < 0.3, !SleepTimer.shared.isActive else { return }
        if length - to <= max(30, length * 0.08), !skimNoted {
            skimNoted = true
            TasteSignals.note(knownVideo ? .searchedWithin : .skimmedToEnd, videoId: videoId, text: details.title, seconds: knownVideo ? nil : to, length: knownVideo ? nil : length)
        } else if skippedForward > length * 0.5, !throughNoted, !knownVideo, !restartedHere {
            throughNoted = true
            TasteSignals.note(.skippedThrough, videoId: videoId, text: details.title)
        }
    }

    /// The sleep timer ran while this played (or it stopped it): see `TasteSignals.Act.asleep`.
    func noteAsleep() { TasteSignals.note(.asleep, videoId: videoId, text: details.title) }

    @ObservationIgnored private var rewinds = 0
    @ObservationIgnored private var lastRewind: Double?
    @ObservationIgnored private var skipsForward = 0
    @ObservationIgnored private var placeNoted = false

    /// The page is off screen (Apple TV): what it gave this to call is let go, so that the two don't hold
    /// each other for good once the page is closed. `WatchView` gives them again when it's back.
    func detachPage() {
        #if os(tvOS)
        stepBack = nil
        stepForward = nil
        upNext = nil
        autoplayChanged = nil
        #endif
    }

    isolated deinit {
        // (Never stopped: closed with its page.)
        heatTasks.forEach { $0.cancel() }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        for observer in [endObserver, fileObserver, backgroundObserver, importObserver].compactMap(\.self) { NotificationCenter.default.removeObserver(observer) }
        #if !os(macOS)
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        #endif
        rateObservation?.invalidate()
        externalObservation?.invalidate()
        itemStatusObservation?.invalidate()
        streamWatch?.stop()
    }

    /// The watch page went away (or was covered by another): pause and remember the position. The
    /// player stays ready in case you come back. In SharePlay, detach instead so the group keeps going.
    func leave() {
        if SharePlayModel.shared.isWatching(details.id) {
            if !isStopped { stop() }
            return SharePlayModel.shared.steppedAway(from: details.id)
        }
        pause()
        #if !os(tvOS)
        pauseDeviceCaptions()
        #endif
        // Menu commands and keys shouldn't reach a page that isn't on screen; `activate()` brings it back.
        if PlaybackSession.current === self { PlaybackSession.current = nil }
    }

    /// PiP started or ended. While it runs the session (and the layer it draws in) is kept alive.
    func setPictureInPicture(_ active: Bool, keeping host: AnyObject) {
        let changed = isInPictureInPicture != active
        isInPictureInPicture = active
        // Picture in Picture is small: Auto asks for the page's quality there, and full screen's again after.
        if changed { applyAutoCap() }
        if active {
            PlaybackSession.pictureInPicture = (self, host)
        } else if PlaybackSession.pictureInPicture?.0 === self {
            PlaybackSession.pictureInPicture = nil
        }
        if !active { unload() }
    }

    /// The video in the Picture in Picture window has been stopped for another one, opened on a page: that one goes on in
    /// the window (`new`), or the window closes, as it would show the old one's last picture for good. (Nil: it plays in
    /// YouTube's player, or can't play.)
    static func followInPictureInPicture(_ new: PlaybackSession?) {
        guard let window = pictureInPicture, window.0.isStopped, window.0 !== new else { return }
        if let new { return new.takeOverPictureInPicture(from: window) }
        #if !os(tvOS)
        (window.1 as? PlayerLayerHost)?.endPictureInPicture()
        #endif
    }

    /// The video playing in a Picture in Picture window has been followed by this one, which carries
    /// on in the same window. Nothing if that window has been closed since.
    func takeOverPictureInPicture(from window: (PlaybackSession, AnyObject)) {
        let (old, host) = window
        guard old !== self, old.isInPictureInPicture else { return }
        #if os(tvOS)
        guard let controller = host as? PlayerView.Coordinator else { return }
        controller.carryOn(with: self)
        #else
        guard let layerHost = host as? PlayerLayerHost else { return }
        layerHost.attach(player)
        layerHost.onPictureInPictureChange = { [weak self, weak layerHost] active in
            if let self, let layerHost { self.setPictureInPicture(active, keeping: layerHost) }
        }
        // The window's layer is this video's picture from now on, wherever it's shown.
        if pictureHostIfMade !== layerHost {
            pictureHostIfMade = layerHost
            pictureHostChanges += 1
        }
        #endif
        old.setPictureInPicture(false, keeping: host)
        setPictureInPicture(true, keeping: host)
    }

    /// `leaving`: rather than about to start again from the same moment.
    func stop(leaving: Bool = true) {
        // Left for good part-way: unless it was seen before, started again here, or the sleep timer was on
        // (none of which says it wasn't wanted).
        let leftAwake = !SleepTimer.shared.isActive && !SleepTimer.shared.holdsPlayback
        if leaving, !isStopped, !hasEnded, placeNoted, !knownVideo, !restartedHere, leftAwake, let length = duration, length > 180, (0.1...0.75).contains(currentPosition / length) {
            TasteSignals.note(.leftAt, videoId: videoId, text: details.title, seconds: currentPosition, length: length)
        }
        // Played, for a while, at a speed of its own.
        if leaving, !isStopped, placeNoted, abs(speed - 1) >= 0.2, currentPosition > 120 { TasteSignals.note(.sped, videoId: videoId, text: details.title, rate: speed) }
        isStopped = true
        soundBridge?.cancel()
        soundBridge = nil
        #if !os(tvOS)
        // Its picture lets go of the player, unless it's floating in Picture in Picture.
        if !isInPictureInPicture { pictureHostIfMade?.layer.player = nil }
        #endif
        savePosition(place, force: true)
        let wasShared = SharePlayModel.shared.unregister(player: player, hasPlayed: place > startedFrom + 1)
        // Leaving the page shouldn't pause everyone in SharePlay: detach the item before stopping.
        if wasShared || SharePlayModel.shared.isWatching(details.id) { player.replaceCurrentItem(with: nil) }
        pausePlayer()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        heatTasks.forEach { $0.cancel() }
        heatTasks = []
        #if !os(tvOS)
        pauseDeviceCaptions()
        #endif
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        if let fileObserver { NotificationCenter.default.removeObserver(fileObserver) }
        fileObserver = nil
        externalObservation?.invalidate()
        externalObservation = nil
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        backgroundObserver = nil
        if let importObserver { NotificationCenter.default.removeObserver(importObserver) }
        importObserver = nil
        #if !os(macOS)
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        foregroundObserver = nil
        #endif
        rateObservation?.invalidate()
        rateObservation = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        streamWatch?.stop()
        streamWatch = nil
        #if os(tvOS)
        TVHandover.shared.stopped(self)
        #endif
        StayAwake.shared.set(false, for: self)
        if PlaybackSession.current === self { PlaybackSession.current = nil }
        #if !os(tvOS)
        dropCommands()
        #endif
        unload()
    }

    /// Stopped for good: its stream goes at once, with what was loaded of it. Paused alone, it stayed
    /// (and counted towards sharing the connection) for as long as anything still held the player.
    /// One in Picture in Picture keeps its last frame there until the window is closed or taken over.
    private func unload() {
        guard isStopped, !isInPictureInPicture, player.currentItem != nil else { return }
        // (Where it was is still asked for: without a stream, the player says the start.)
        lastTime = place
        player.replaceCurrentItem(with: nil)
    }

    @ObservationIgnored private var lastQuietTick = 0.0
    /// When the picture's size and the buffered stretch were last read (they change every few seconds
    /// at most, so once a second is plenty).
    @ObservationIgnored private var lastItemCheck = -Double.infinity

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        // (On its way somewhere: a time from before it left would move the bar back for a moment.)
        if isArriving { return }
        var seconds = seconds
        if var place = takingUp {
            if place.isThere(at: seconds, playing: player.timeControlStatus == .playing, rate: Double(player.rate)) {
                takingUp = nil
            } else {
                // (Until then it's as good as there: what's shown and saved doesn't go back meanwhile.)
                takingUp = place
                seconds = max(seconds, place.place)
            }
        }
        if takingUp == nil, seconds > lastTime, player.timeControlStatus == .playing { hasRun = true }
        lastTime = seconds
        if player.rate != 0 { movedSinceSave = true }
        // Nothing of it on screen (sound alone, behind a locked screen or another app): only what keeps
        // its place, counts the watching and skips sponsors, once a second. Nothing is redrawn four times
        // a second for nobody.
        if isBehindScreen || isAppInBackground {
            guard seconds - lastQuietTick >= 1 || seconds < lastQuietTick else { return }
            lastQuietTick = seconds
            let playing = player.rate != 0
            if isPlaying != playing { isPlaying = playing; updateStayAwake() }
            if !nearEndTold, playing, !isLive, let length = duration, length > 60, length - seconds < 30 {
                nearEndTold = true
                onNearEnd?()
            }
            watchTime.tick(playing: playing && player.timeControlStatus != .waitingToPlayAtSpecifiedRate)
            countData()
            savePosition(seconds, force: false)
            skipSponsorSegmentIfNeeded(at: seconds)
            return
        }
        time = seconds
        updateCurrentChapter()
        updateCaption(at: seconds)
        endBriefCaptions(at: seconds)
        // Only touch what changed: every assignment redraws whatever reads it.
        let playing = player.rate != 0
        // Playing again by some other route (SharePlay, the system's own controls): no longer at its end.
        if hasEnded, playing, seconds < (duration ?? .infinity) - 1 { hasEnded = false }
        if isPlaying != playing { isPlaying = playing; updateStayAwake() }
        let buffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if isBuffering != buffering { isBuffering = buffering }
        if !placeNoted, playing, seconds > 45 {
            placeNoted = true
            // (Not for a Short: a glance says little of what you like.)
            if !ShortVideos.contains(videoId) {
                TasteMoment.watched(videoId, music: VideoKinds.tag(for: videoId) == WatchKind.music || VideoKinds.tag(for: videoId) == WatchKind.categoryPrefix + "Music")
                #if !os(tvOS)
                VideoInside.hear(details)
                #endif
                if let place = ListeningPlace.current { TasteSignals.played(videoId, at: place) }
            }
        }
        countData()
        if !nearEndTold, playing, !isLive, let length = duration, length > 60, length - seconds < 30 {
            nearEndTold = true
            onNearEnd?()
        }
        offerTaste(at: seconds)
        watchTime.tick(playing: playing && !buffering)
        if isMuted != player.isMuted { isMuted = player.isMuted }
        // Every tick until the picture's size is known (the first frame shows its shape at once), then
        // once a second.
        if let item = player.currentItem, playingHeight == 0 || abs(seconds - lastItemCheck) >= 1 {
            lastItemCheck = seconds
            let size = item.presentationSize
            // Named as the quality menu names it (an upright 1080×1920 is "1080p").
            let height = HLSSource.tier(width: Int(size.width.rounded()), height: Int(size.height.rounded()))
            #if DEBUG
            if playingHeight != height, CommandLine.arguments.contains("--demo-sample-list") { print("[quality] \(height)p at \(String(format: "%.1f", seconds)) s") }
            #endif
            if playingHeight != height { playingHeight = height }
            if size.width > 0, size.height > 0 {
                let ratio = (Double(size.width) / Double(size.height) * 100).rounded() / 100
                if abs(ratio - aspectRatio) > 0.01 {
                    let turned = (ratio < 1) != (aspectRatio < 1)
                    aspectRatio = ratio
                    // Known as upright only once it plays (no sizes given up front): a Short is told here.
                    if ratio < 1, !isLive, ShortVideos.fits(width: Int(size.width), height: Int(size.height), length: duration.map { Int($0.rounded()) }) {
                        ShortVideos.note([videoId])
                    }
                    // An upright video's limit is the other way round (see `size(height:portrait:)`).
                    if turned { player.currentItem?.preferredMaximumResolution = resolution(forCap: qualityCap) }
                }
            }
            if let range = item.loadedTimeRanges.last?.timeRangeValue {
                let until = (range.start + range.duration).seconds.rounded()
                if loadedUntil != until { loadedUntil = until }
            }
        }
        savePosition(seconds, force: false)
        skipSponsorSegmentIfNeeded(at: seconds)
        if let length = duration, reportedDuration.map({ abs($0 - length) > 1 }) ?? true {
            reportedDuration = length
            onStateChange?()
        }
        #if os(tvOS)
        TVHandover.shared.tick(self)
        // Keep the checkmark in the Chapters menu on the chapter that's playing.
        if currentChapter?.start != shownChapterStart {
            shownChapterStart = currentChapter?.start
            refreshTVControls()
        }
        #endif
    }

    private func offerTaste(at seconds: Double) {
        #if !os(tvOS)
        let left = (duration ?? 0) - seconds
        let wanted = !tasteAnswered && !isLive && !loops && !hasEnded && left > 0.5 && left <= 10 && (duration ?? 0) > 90 && TasteProfile.isEnabled && !ShortVideos.contains(videoId)
        guard wanted != asksTaste else { return }
        // Said already, here or in a menu.
        if wanted, TasteFeedback.said(videoId) != nil { tasteAnswered = true; return }
        withAnimation(.smooth(duration: 0.35)) { asksTaste = wanted }
        #endif
        // (Apple TV: on the Up Next screen. Anything over the picture there takes the remote's focus, so a
        // press meant for the video would answer it.)
    }

    /// Whether it can still be asked (not said already).
    var mayAskTaste: Bool { TasteProfile.isEnabled && !tasteAnswered && TasteFeedback.said(videoId) == nil }

    /// Answered, or waved away.
    func answerTaste(more: Bool?) {
        tasteAnswered = true
        withAnimation(.smooth(duration: 0.25)) { asksTaste = false }
        refreshTVControls()
        guard let more else { return }
        TasteFeedback.say(more: more, VideoSummary(id: videoId, title: details.title, author: details.author, channelId: channelId,
                                                   duration: details.lengthSeconds.map(formatDuration), thumbnail: nil, views: nil, published: nil), appState: nil)
    }

    /// Every half minute, what's been fetched since (from the player's own log) joins the month's total.
    private func countData() {
        guard Date.now.timeIntervalSince(lastCounted) > 30 else { return }
        lastCounted = .now
        guard let item = player.currentItem else { return }
        item.fetchAccessLog { [weak self] log in
            let total = log?.events.reduce(Int64(0)) { $0 + max(0, $1.numberOfBytesTransferred) } ?? 0
            if let observed = log?.events.last?.observedBitrate { SpeedMeter.shared.noteStream(bits: observed) }
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                DataUsage.add(total - self.countedBytes)
                self.countedBytes = total
            }
        }
    }

    private static func keepOpening(_ details: VideoDetails, in context: ModelContext) {
        // Saved under a name that isn't its channel's (read wrongly from a list): put right.
        if let author = details.author {
            let id = details.id
            for item in (try? context.fetch(FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.videoId == id }))) ?? []
            where item.author != author && item.playlistId != Playlist.musicLibraryId {
                item.author = author
                if item.channelId == nil { item.channelId = details.channelId }
            }
        }
        context.saveOrLog()
    }

    /// Its place wasn't saved: the video had been taken out of History.
    @ObservationIgnored private var heldBack = false

    private func savePosition(_ seconds: Double, force: Bool) {
        // Every 30 s while playing, and always on pause, leaving, or the app going to the background.
        // Each save is a write to disk, an upload to iCloud and a refresh of every view showing history;
        // every 15 s, as it was, kept the phone busy the whole time a video played.
        // (Also the moment it first counts as started, so Continue Watching has it then.)
        guard seconds.isFinite, seconds > 0,
              force || abs(seconds - lastSaved) >= 30 || (lastSaved < Watched.startedSeconds && seconds >= Watched.startedSeconds) else { return }
        // Nothing new here, and another device has watched it since (or taken it out of History):
        // what's there stays. Only watching here, or moving it here, writes over that.
        let stored = context.stillStored(record)
        guard movedSinceSave || (stored.map { $0.lastWatched <= wroteAt } ?? false) else { return }
        // Taken out of History with this still open: nothing is saved until more of it is watched,
        // and that's a viewing of its own.
        guard WatchLog.maySave(videoId, at: seconds) else { heldBack = true; return }
        if heldBack {
            heldBack = false
            watchTime.startNewSitting()
        }
        // A moment worth telling the other devices of at once (see `NowWatching`): starting to count
        // as watched, a pause, a close, the background, the end. Not every half minute of playing.
        let tellsOthers = force || (lastSaved < Watched.startedSeconds && seconds >= Watched.startedSeconds)
        lastSaved = seconds
        // History can be cleared (or CloudKit can merge this record away) while the video plays.
        record = stored ?? {
            let new = WatchRecord(videoId: details.id, title: details.title, author: details.author,
                                  channelId: details.channelId, lengthSeconds: details.lengthSeconds)
            context.insert(new)
            return new
        }()
        record.position = seconds
        record.lastWatched = .now
        wroteAt = record.lastWatched
        movedSinceSave = false
        watchTime.write(into: context, now: force)
        context.saveOrLog()
        if tellsOthers {
            NowWatching.shared.note(.init(videoId: record.videoId, profile: record.profileId, title: record.title, author: record.author,
                                          channelId: record.channelId, length: record.lengthSeconds, position: seconds, watchedAt: record.lastWatched),
                                    now: force)
        }
    }

    /// iCloud brought in another device's watching of this video while it sat paused here: the player
    /// moves to where that was left (unless it was finished there), and is shown there at once.
    private func catchUp() {
        guard !isStopped, !hasEnded, !followsGroup, player.rate == 0, !movedSinceSave,
              !record.isDeleted, record.modelContext != nil, record.lastWatched > wroteAt else { return }
        wroteAt = record.lastWatched
        let place = record.position
        guard abs(place - currentPosition) > 5, let length = duration ?? details.lengthSeconds.map(Double.init),
              !Watched.isFinished(position: place, length: length) else { return }
        lastSaved = place
        takingUp = nil
        lastTime = place
        player.seek(to: CMTime(seconds: place, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        time = place
        updateCurrentChapter()
        updateCaption(at: place)
        onStateChange?()
    }

    // MARK: Quality and speed

    /// A quality picked in the player: `height` plays as that (0 = Auto, the player choosing within
    /// what Auto allows), and the videos after it open at the same one until another is picked.
    /// Picking one while audio only brings the video back. In a SharePlay group, or for a download,
    /// it's a ceiling instead (reloading would pull this device out of step).
    func setQualityCap(_ height: Int) {
        PlaybackPreferences.qualityHeight = height
        let lock = height == 0 ? nil : height
        AudioOnlyCarry.shared.ended(videoId)
        isCarriedSound = false
        let canLock = source.localPackage == nil && !followsGroup
        // (A kept 1080p on a video that tops out at 720p is already playing 720p: picking that is no change.)
        let samePicture = height != 0 && source.lockedHeight != nil && pickedHeight == height
        let reload = isAudioOnly || (canLock && source.lockedHeight != lock && !samePicture)
        qualityCap = height
        if canLock { source.lockedHeight = lock }
        if reload {
            if isAudioOnly {
                withAnimation(.smooth(duration: 0.3)) { isAudioOnly = false }
            }
            reloadItem()
        } else {
            player.currentItem?.preferredMaximumResolution = resolution(forCap: height)
        }
        updateAutoLimit()
        refreshTVControls()
        onStateChange?()
    }

    private func resolution(forCap height: Int) -> CGSize {
        let height = height == 0 ? autoHeight : height
        return height == 0 ? .zero : Self.size(height: height, portrait: aspectRatio < 1)
    }

    /// The largest picture a quality allows. "1080p" is the short side: for an upright video that is
    /// the width, and the limit has to be turned to match or it would stop at 480 across.
    private static func size(height: Int, portrait: Bool) -> CGSize {
        // (Rounded up, with the same room `HLSSource.tier` leaves: YouTube's 480p is 854 across.)
        let short = Double(height), long = (short * 16 / 9).rounded(.up) + 2
        return portrait ? CGSize(width: short, height: long) : CGSize(width: long, height: short)
    }

    /// The player is filling the screen (set by the player's view). Auto asks for more then.
    @ObservationIgnored var isShownFullScreen = false {
        didSet { if isShownFullScreen != oldValue { applyAutoCap() } }
    }

    /// The most Auto asks for (0 = no limit: AVPlayer then fits the stream to the size the picture is
    /// drawn at, which for the player in the page is 720p on an iPhone; naming any limit switches
    /// that fitting off, so one is only named when needed).
    /// - iPhone and iPad: 720p in the page and in Picture in Picture, 1080p in full screen. More can't
    ///   be told apart at those sizes, while it's several times the download and the decoding, which
    ///   is heat and battery. Anything higher is still there to choose.
    /// - Data Saver: the highest chosen for full screen and for the rest (720p and 480p unless chosen).
    /// - A device that's already hot, or in Low Power Mode: 720p at most.
    private var autoHeight: Int {
        // (On a TV over AirPlay it fills that screen, whatever size it is here.)
        let fullScreen = (isShownFullScreen && !isInPictureInPicture) || player.isExternalPlaybackActive
        #if os(iOS)
        if isBehindScreen { return 240 }
        var height = DataSaver.isActive ? (fullScreen ? DataSaver.fullScreenHeight : DataSaver.pageHeight) : (fullScreen ? 1080 : 720)
        let process = ProcessInfo.processInfo
        if process.isLowPowerModeEnabled || process.thermalState == .serious || process.thermalState == .critical { height = min(height, 720) }
        return height
        #else
        guard DataSaver.isActive else { return 0 }
        return fullScreen ? DataSaver.fullScreenHeight : DataSaver.pageHeight
        #endif
    }

    /// Playing as sound alone, with the app in the background or the screen locked (not in Picture in
    /// Picture, or on a TV through AirPlay): the smallest picture is fetched with the same sound, and
    /// the picture is back at its own quality on return. The stream itself never stops.
    @ObservationIgnored private var isBehindScreen = false
    /// The app is in the background, with or without Picture in Picture: nothing of the page is on screen.
    @ObservationIgnored private var isAppInBackground = false

    private func setBehindScreen(_ behind: Bool) {
        #if os(iOS)
        let alone = behind && !isInPictureInPicture && !player.isExternalPlaybackActive && qualityCap == 0
        guard alone != isBehindScreen else { return }
        // Picture in Picture starts as the app leaves: looked at again once it has had the chance.
        if alone {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, !self.isInPictureInPicture, UIApplication.shared.applicationState == .background else { return }
                self.isBehindScreen = true
                self.applyAutoCap()
                self.applyBuffer()
            }
        } else {
            isBehindScreen = false
            applyAutoCap()
            applyBuffer()
        }
        #endif
    }

    private func applyAutoCap() {
        updateAutoLimit()
        guard qualityCap == 0, !isAudioOnly, !isStopped else { return }
        player.currentItem?.preferredMaximumResolution = resolution(forCap: 0)
    }

    /// Why Auto is holding the quality down right now ("iPhone is warm", "Low Power Mode"), for the
    /// quality menu; nil when it isn't, or a quality was picked.
    private(set) var autoLimit: String?

    private func updateAutoLimit() {
        var reason: String?
        #if os(iOS)
        let process = ProcessInfo.processInfo
        if qualityCap == 0 {
            if DataSaver.isActive {
                reason = "Data Saver"
            } else if process.isLowPowerModeEnabled {
                reason = "Low Power Mode"
            } else if process.thermalState == .serious || process.thermalState == .critical {
                reason = UIDevice.current.userInterfaceIdiom == .pad ? "iPad is warm" : "iPhone is warm"
            }
        }
        #endif
        if reason != autoLimit { autoLimit = reason }
    }

    /// The note beside Auto in the quality menu: what's playing, and why no higher when Auto is holding back.
    var autoNote: String? {
        guard qualityCap == 0, !isAudioOnly else { return nil }
        let now = playingHeight > 0 ? "now \(qualityLabel)" : nil
        guard let autoLimit else { return now }
        return [now ?? "\(autoHeight)p at most", autoLimit].joined(separator: " · ")
    }

    /// Auto follows the device: when it heats up or Low Power Mode comes on, the picture steps down,
    /// and back up afterwards.
    private func watchDeviceHeat() {
        #if os(tvOS)
        let names = [DataSaver.changed]
        #elseif os(macOS)
        let names = [DataSaver.changed]
        #else
        let names = [DataSaver.changed, ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange]
        #endif
        heatTasks = names.map { name in
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: name).map({ _ in () }) {
                    guard let self, !self.isStopped else { return }
                    self.applyAutoCap()
                    self.applyBuffer()
                }
            }
        }
    }

    /// How far ahead is fetched: less while saving data (what's fetched is what's watched). Behind the screen, less:
    /// what's buffered there is the smallest picture, and on return it would play out before the picture is sharp again.
    private func applyBuffer() {
        player.currentItem?.preferredForwardBufferDuration = DataSaver.isActive ? 10 : isBehindScreen ? 12 : 30
    }
    @ObservationIgnored private var heatTasks: [Task<Void, Never>] = []

    /// Only the sound is streamed (Quality › Audio Only): no video data, the artwork on screen instead.
    private(set) var isAudioOnly = false

    /// Switches between the video and its sound alone, at the same moment, playing or paused as it was.
    /// (Not for downloads, which play from the file, or in SharePlay, where everyone shares one stream.)
    func setAudioOnly(_ on: Bool) {
        guard source.localPackage == nil, !followsGroup else { return }
        isCarriedSound = false
        if on { AudioOnlyCarry.shared.began(videoId) } else { AudioOnlyCarry.shared.ended(videoId) }
        switchAudioOnly(on)
    }

    /// Sound alone because the song before was, not chosen here.
    @ObservationIgnored private var isCarriedSound = false

    /// What the video is has been learned: music carries on as sound alone, anything else has its picture.
    func carryAudioOnly(isMusic: Bool) {
        guard source.localPackage == nil, !followsGroup else { return }
        if isMusic, !isAudioOnly {
            isCarriedSound = true
            switchAudioOnly(true)
        } else if !isMusic, isAudioOnly, isCarriedSound {
            isCarriedSound = false
            switchAudioOnly(false)
        }
    }

    private func switchAudioOnly(_ on: Bool) {
        guard on != isAudioOnly else { return }
        withAnimation(.smooth(duration: 0.3)) { isAudioOnly = on }
        updateStayAwake()
        reloadItem()
        if on { playingHeight = 0 }
        refreshTVControls()
        onStateChange?()
    }

    /// The same video's stream, fetched again: it carries on from the same moment, in the same player
    /// (full screen, Picture in Picture and the lock screen never notice).
    func refresh(with fresh: HLSSource) {
        guard !isStopped else { return }
        fresh.lockedHeight = source.lockedHeight
        fresh.onQualitiesLoaded = source.onQualitiesLoaded
        source = fresh
        // (A stream that has failed leaves the player not playing: it was, unless it was paused.)
        reloadItem(playing: carriesOnPlaying)
        updateAutoLimit()
    }

    #if !os(tvOS)
    /// The video's picture: one layer, shown in one place at a time (see `PictureSlot`). Made when
    /// first shown. A video carrying on in Picture in Picture takes over the window's instead.
    var pictureHost: PlayerLayerHost {
        // (Read, so views showing the picture follow a takeover.)
        _ = pictureHostChanges
        if let pictureHostIfMade { return pictureHostIfMade }
        let host = PlayerLayerHost()
        host.attach(player)
        // Picture in Picture keeps the session alive after its page closes.
        host.onPictureInPictureChange = { [weak self, weak host] active in
            if let self, let host { self.setPictureInPicture(active, keeping: host) }
        }
        pictureHostIfMade = host
        return host
    }
    @ObservationIgnored private var pictureHostIfMade: PlayerLayerHost?
    private var pictureHostChanges = 0
    #endif

    /// Carries the sound over while the player changes stream (see `SoundBridge`).
    @ObservationIgnored private var soundBridge: SoundBridge?

    private func reloadItem(playing: Bool? = nil) {
        endSoundBridge()
        let position = place
        let wasPlaying = playing ?? (player.rate != 0)
        // Playing a stream that works: its sound goes on, alone, while the new one loads. Not over
        // AirPlay (the bridge would play here), from a file (nothing to wait for), or live (a seek near
        // the live edge doesn't land exactly).
        if wasPlaying, player.timeControlStatus == .playing, player.currentItem?.status == .readyToPlay,
           source.localPackage == nil, !followsGroup, !isLive, !player.isExternalPlaybackActive {
            let bridge = SoundBridge(main: player)
            soundBridge = bridge
            bridge.run(sound: source.makePlayerItem(audioOnly: true)) { [weak self] at in
                guard let self, !self.isStopped else { return }
                if let at {
                    self.replaceItem(at: at, playing: true)
                } else {
                    self.replaceItem(at: self.place, playing: self.player.rate != 0)
                }
            }
            return
        }
        replaceItem(at: position, playing: wasPlaying)
    }

    /// Ends a sound bridge under way (paused, sought, the sound or speed changed, closed). If the
    /// player hadn't taken up its new stream yet, it does now, where it is.
    private func endSoundBridge(playing: Bool? = nil) {
        guard let bridge = soundBridge else { return }
        soundBridge = nil
        if !bridge.cancel(), !isStopped {
            replaceItem(at: place, playing: playing ?? (player.rate != 0))
        }
    }

    /// Where a new stream of it is to carry on from, until it does. Loading, the player says it's at the start
    /// of the piece that place is in: were it to fail there, the next try would go back a few seconds.
    @ObservationIgnored private var takingUp: TakingUp?
    /// The last the player's clock said, in the background too (where `time`, which is for the page, stands still).
    @ObservationIgnored private var lastTime = 0.0
    /// Where it is, or is to carry on from. (An item that failed is at nought, or at the start of a piece.)
    var place: Double {
        if let takingUp { return takingUp.place }
        return player.currentItem?.status == .readyToPlay ? currentPosition : max(currentPosition, lastTime)
    }

    /// Whether it was playing when its stream went wrong (a failed stream stops the player), and nobody has
    /// paused it since. Paused before then, by the remote, Picture in Picture or headphones taken off, it stays so.
    @ObservationIgnored private var wasPlayingAtTrouble = true
    /// The stream it has now has played, if only for a moment.
    @ObservationIgnored private var hasRun = false
    var carriesOnPlaying: Bool { wasPlayingAtTrouble && !isPausedByHand }

    private func replaceItem(at position: Double, playing wasPlaying: Bool) {
        let item = source.makePlayerItem(audioOnly: isAudioOnly)
        item.preferredMaximumResolution = resolution(forCap: qualityCap)
        observe(item)
        #if !os(macOS)
        // (Its title and description, in the system's own player.)
        item.externalMetadata = player.currentItem?.externalMetadata ?? []
        #endif
        player.replaceCurrentItem(with: item)
        arriving = nil
        isMoving = false
        hasRun = false
        countedBytes = 0
        applyBuffer()
        if position.isFinite, position > 0 {
            takingUp = TakingUp(place: position)
            Log.playback.info("new stream, from \(Int(position))")
            player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if wasPlaying || playsOnArrival { player.play() }
        playsOnArrival = false
        Task { await loadMediaOptions() }
    }

    /// "1080p60", from what's playing (or the cap before the first frame).
    var qualityLabel: String {
        if isAudioOnly { return "Audio" }
        let height = playingHeight > 0 ? playingHeight : qualityCap
        guard height > 0 else { return "Auto" }
        let option = qualityOptions.first { $0.height == height } ?? qualityOptions.first { $0.height <= height }
        return option?.label ?? "\(height)p"
    }

    var isHD: Bool { !isAudioOnly && playingHeight >= 720 }

    // MARK: Audio, captions, volume

    private func loadMediaOptions() async {
        guard let asset = player.currentItem?.asset else { return }
        if let group = try? await asset.loadMediaSelectionGroup(for: .audible) {
            audioOptions = group.options
            // (A new stream of the same video: in the language picked for the one before it.)
            if let chosenAudio, let item = player.currentItem, item.asset === asset, let same = group.options.first(where: { $0.displayName == chosenAudio }) {
                item.select(same, in: group)
                selectedAudio = same
            } else {
                selectedAudio = player.currentItem?.currentMediaSelection.selectedMediaOption(in: group)
            }
        }
    }

    /// The soundtrack picked by hand, by its name.
    @ObservationIgnored private var chosenAudio: String?

    func selectAudio(_ option: AVMediaSelectionOption) {
        chosenAudio = option.displayName
        Task {
            guard let item = player.currentItem, let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return }
            item.select(option, in: group)
            selectedAudio = option
        }
    }

    /// `nil` turns captions off.
    func selectCaption(_ track: CaptionTrack?) {
        // Any choice, or these going off, ends captions put on by going back.
        briefCaptionsUntil = nil
        selectedCaption = track
        captionCues = []
        captionText = nil
        captionStatus = nil
        #if !os(tvOS)
        deviceCaptions?.cancel()
        deviceCaptions = nil
        deviceCaptionsDone = false
        if let track, DeviceCaptions.isDeviceTrack(track) {
            captionStatus = "Getting captions ready…"
            return makeDeviceCaptions(from: currentPosition)
        }
        #endif
        guard let track else { return }
        Task {
            let waiting = Task {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled, selectedCaption == track { captionStatus = "Getting captions ready…" }
            }
            let cues = (try? await HLSSource.captionCues(for: track, videoId: videoId)) ?? []
            waiting.cancel()
            guard selectedCaption == track else { return }
            captionStatus = nil
            captionCues = cues
            #if !os(tvOS)
            // Already fetched, to show: what's said in it is known for nothing more.
            VideoInside.heard(cues, in: details)
            #endif
            updateCaption(at: currentPosition)
            if cues.isEmpty { captionsUnavailable(track) }
        }
    }

    /// YouTube gave none (it refuses at times): made on this device instead, when they'd say the same
    /// thing (what's spoken, not a translation); otherwise said so.
    private func captionsUnavailable(_ track: CaptionTrack) {
        Log.playback.notice("captions: none from YouTube for \(track.language, privacy: .public)")
        // Only there for a moment after going back: quietly off, nothing made or said instead.
        if briefCaptionsUntil != nil { return selectCaption(nil) }
        #if !os(tvOS)
        let spoken = captionTracks.first { $0.isAuto && !DeviceCaptions.isDeviceTrack($0) }?.language
        if let device = captionTracks.first(where: DeviceCaptions.isDeviceTrack), track.isAuto || spoken == nil || spoken == track.language {
            selectCaption(device)
            captionStatus = "Making captions on this device…"
            return
        }
        #endif
        let message = "YouTube’s captions aren’t available right now."
        captionStatus = message
        Task {
            try? await Task.sleep(for: .seconds(4))
            if captionStatus == message { selectCaption(nil) }
        }
    }

    func noteCaptions() { TasteSignals.note(.captioned, videoId: videoId, text: details.title) }

    /// C key: captions on (preferring a human-made track) or off.
    func toggleCaptions() {
        if selectedCaption != nil {
            selectCaption(nil)
        } else {
            noteCaptions()
            selectCaption(captionTracks.first { !$0.isAuto } ?? captionTracks.first)
        }
    }

    #if !os(tvOS)
    /// Captions made on this device, from `position` on, joining any made already; lines are shown as
    /// they come. Stopped when captions change, the page goes away or the session ends.
    private func makeDeviceCaptions(from position: Double) {
        deviceCaptions?.cancel()
        deviceCaptionsFrom = position
        let known = captionCues
        let stream = DeviceCaptions.make(videoId: videoId, manifest: details.hlsManifestUrl.flatMap(URL.init(string:)), from: position, keeping: known)
        deviceCaptions = Task { [weak self] in
            do {
                for try await event in stream {
                    guard let self, let selected = self.selectedCaption, DeviceCaptions.isDeviceTrack(selected) else { return }
                    switch event {
                    case .preparing:
                        self.captionStatus = "Getting captions ready…"
                    case .cues(let cues):
                        let first = self.captionCues.isEmpty && !cues.isEmpty
                        if !cues.isEmpty { self.captionStatus = nil }
                        self.captionCues = cues
                        self.updateCaption(at: self.currentPosition)
                        // A jump made while they were starting is acted on now.
                        if first { self.followDeviceCaptions(to: self.currentPosition) }
                    case .finished:
                        self.deviceCaptionsDone = true
                        if self.captionCues.isEmpty { self.captionStatus = nil }
                    }
                }
            } catch is CancellationError {
            } catch {
                guard let self, let selected = self.selectedCaption, DeviceCaptions.isDeviceTrack(selected) else { return }
                Log.playback.error("device captions: \(error.logged, privacy: .public)")
                let message = (error as? DeviceCaptions.Failure)?.errorDescription ?? DeviceCaptions.Failure.noAudio.errorDescription
                self.captionStatus = message
                try? await Task.sleep(for: .seconds(4))
                if self.captionStatus == message { self.selectCaption(nil) }
            }
        }
    }

    /// A jump to somewhere nothing's been made for, and that the captions being made won't reach in
    /// a moment (just ahead of them), starts making them from there, keeping what's made. Not while
    /// they're still starting (no lines yet: two at once would both fetch the speech model); the first
    /// lines check again.
    private func followDeviceCaptions(to seconds: Double) {
        guard let selected = selectedCaption, DeviceCaptions.isDeviceTrack(selected), !deviceCaptionsDone else { return }
        if deviceCaptions != nil, captionCues.isEmpty { return }
        // Stopped when the page was left: taken up again from here.
        if deviceCaptions == nil { makeDeviceCaptions(from: seconds); return }
        let ms = Int(seconds * 1000)
        if captionCues.contains(where: { $0.start >= ms - 5_000 && $0.start <= ms + 30_000 }) { return }
        let madeThrough = captionCues.filter { $0.start >= Int(deviceCaptionsFrom * 1000) }.last?.end ?? Int(deviceCaptionsFrom * 1000)
        let comingUp = deviceCaptions != nil && seconds >= deviceCaptionsFrom && ms <= madeThrough + 30_000
        if !comingUp { makeDeviceCaptions(from: seconds) }
    }

    /// The page went away: making captions stops until it's back.
    private func pauseDeviceCaptions() {
        deviceCaptions?.cancel()
        deviceCaptions = nil
    }
    #endif

    private func updateCaption(at seconds: Double) {
        guard !captionCues.isEmpty else { return }
        let ms = Int(seconds * 1000)
        let text = captionCues.last { $0.start <= ms && ms < $0.end }?.text
        if text != captionText { captionText = text }
    }

    func toggleMute() {
        endSoundBridge()
        // (Turned all the way down is as silent as muted: either way there's sound after this.)
        if isSilent, volume < 0.02 { return setVolume(0.5) }
        player.isMuted.toggle()
        isMuted = player.isMuted
    }

    /// No sound to be heard, muted or turned all the way down.
    var isSilent: Bool { isMuted || volume < 0.02 }

    /// Dragging the volume slider also unmutes (and dragging to zero mutes).
    func setVolume(_ value: Float) {
        endSoundBridge()
        let clamped = min(max(value, 0), 1)
        volume = clamped
        player.volume = clamped
        if player.isMuted != (clamped == 0) { player.isMuted = clamped == 0; isMuted = player.isMuted }
        PlaybackPreferences.volume = clamped
    }

    func changeVolume(by delta: Float) { setVolume((isMuted ? 0 : volume) + delta) }

    /// Over, though it said it would be longer.
    func finishHere() { reachedEnd() }

    private func reachedEnd() {
        // The end, by whichever measure is longest: the stream can be a second or two shorter than
        // the length YouTube gives, and a clip played to its end is watched.
        savePosition(max(duration ?? 0, Double(details.lengthSeconds ?? 0), currentPosition), force: true)
        if asksTaste { asksTaste = false }
        // Sleep timer set to the end of this video: stop here (no loop, no next video).
        if SleepTimer.shared.stopsAtEndOfVideo() {
            hasEnded = true
            player.pause()
            refreshTVControls()
            return
        }
        if loops {
            dealtWith.startAgain()
            player.seek(to: .zero)
            player.play()
        } else {
            #if !os(tvOS)
            DownloadManager.shared.finishedWatching(videoId)  // auto-tidy
            #endif
            // Together, nobody moves on alone (each device would pick a different next video).
            guard !followsGroup else { return }
            #if os(tvOS)
            if acceptShowingProposal() { hasEnded = true; return }
            #endif
            hasEnded = true
            finishedCount += 1
            onFinished?()
        }
    }

    func setSpeed(_ speed: Double) {
        endSoundBridge()
        self.speed = speed
        player.defaultRate = Float(speed)
        if player.rate != 0 { player.rate = Float(speed) }
        if let channelId, !followsGroup { context.setSpeed(speed, forChannel: channelId) }
        refreshTVControls()
    }

    func changeSpeed(by steps: Int) {
        let list = PlaybackPreferences.speeds
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0 >= speed - 0.01 } ?? list.firstIndex(of: 1) ?? 0
        setSpeed(list[max(0, min(list.count - 1, index + steps))])
    }

    /// A moving picture keeps the device awake; sound alone, or anything paused, doesn't.
    private func updateStayAwake() {
        StayAwake.shared.set(player.rate != 0 && !isAudioOnly && !isStopped, for: self)
    }

    private func rateChanged(_ rate: Double) {
        #if os(tvOS)
        // Handing over to the next video: nothing plays this one again from the start meanwhile.
        if handingOver, rate != 0 { player.pause(); return }
        #endif
        isPlaying = rate != 0
        if rate != 0 { isPausedByHand = false; wasPlayingAtTrouble = true } else { stoppedAt = .now }
        updateStayAwake()
        #if os(tvOS)
        if !isStopped { TVHandover.shared.changed(self) }
        #endif
        onStateChange?()
        // (A speed from the list: Apple TV's remote scanning forward at 8× isn't one someone chose.)
        guard rate > 0, abs(rate - speed) > 0.01, PlaybackPreferences.speeds.contains(where: { abs($0 - rate) < 0.01 }) else { return }
        speed = rate
        player.defaultRate = Float(rate)
        // A speed someone else chose for the group isn't this device's preference for the channel.
        if let channelId, !followsGroup { context.setSpeed(rate, forChannel: channelId) }
        refreshTVControls()
    }

    // MARK: Scrubbing

    /// Preview frames for the scrubber (nil when the video has none).
    private(set) var previewFrames: StoryboardFrames?
    private(set) var isScrubbing = false
    @ObservationIgnored private var resumeAfterScrub = false
    @ObservationIgnored private var lastScrubSeek = Date.distantPast

    func setStoryboard(_ storyboard: Storyboard?) {
        previewFrames = storyboard.map(StoryboardFrames.init)
    }

    /// Where it was before a scrub took it far away: for a few seconds it can be put back ("Back to 3:21"),
    /// so a slip of the finger costs nothing.
    private(set) var jumpedFrom: Double?
    @ObservationIgnored private var scrubStart = 0.0
    @ObservationIgnored private var clearJumpTask: Task<Void, Never>?
    /// How far a scrub must go before it can be taken back.
    static let jumpWorthUndoing = 15.0

    /// Dragging the bar: the picture follows your finger (while paused, so it doesn't run on under it),
    /// and playback resumes where you let go. In SharePlay nothing is paused or moved until you let go,
    /// so the group isn't pushed around by every step of the drag.
    func beginScrub() {
        guard !isScrubbing else { return }
        endSoundBridge()
        isScrubbing = true
        scrubStart = place
        // (Taken hold of again before it had got going from the last time: it's still to play on.)
        resumeAfterScrub = player.rate != 0 || playsOnArrival
        playsOnArrival = false
        scrubTarget = nil
        isScrubSeeking = false
        if resumeAfterScrub && !followsGroup { pausePlayer() }
    }

    func scrub(to seconds: Double) {
        guard isScrubbing, !followsGroup else { return }
        scrubTarget = seconds
        moveScrub()
    }

    /// One seek at a time, each to where the drag has got to by then: asked for another while one is under
    /// way, the player holds the app up until the first is done.
    private func moveScrub() {
        // (One that never reports back doesn't end the picture's following.)
        guard isScrubbing, let seconds = scrubTarget, !isScrubSeeking || Date.now.timeIntervalSince(lastScrubSeek) > 1.5 else { return }
        scrubTarget = nil
        isScrubSeeking = true
        lastScrubSeek = .now
        let target = max(0, min(seconds, (duration ?? seconds) - 1))
        // The nearest keyframe: fast enough to follow a finger.
        move(to: target, tolerance: CMTime(seconds: 1.5, preferredTimescale: 600)) { [weak self] latest in
            guard let self, latest else { return }
            self.isScrubSeeking = false
            self.moveScrub()
        }
    }
    @ObservationIgnored private var scrubTarget: Double?
    @ObservationIgnored private var isScrubSeeking = false

    /// The drag was taken over (an alert, a system gesture): back where it was, playing on if it was.
    func cancelScrub() {
        guard isScrubbing else { return }
        isScrubbing = false
        seek(to: scrubStart, byHand: false, thenPlay: resumeAfterScrub && !followsGroup)
        resumeAfterScrub = false
    }

    func endScrub(at seconds: Double) {
        guard isScrubbing else { return }
        isScrubbing = false
        seek(to: seconds, thenPlay: resumeAfterScrub && !followsGroup)
        if abs(seconds - scrubStart) >= Self.jumpWorthUndoing { offerJumpBack(to: scrubStart) }
        resumeAfterScrub = false
    }

    /// The bar clicked, without a drag: straight there, playing on as it was. (Taken as a drag it paused, moved
    /// twice and played again, for one click.)
    func jump(to seconds: Double) {
        let from = place
        seek(to: seconds)
        if abs(seconds - from) >= Self.jumpWorthUndoing { offerJumpBack(to: from) }
    }

    #if DEBUG
    /// `--demo-timeline mixed`: let go of the bar, then something else at once, before the video has got there.
    private func testMixedPresses() async {
        func drag(to seconds: Double) async {
            beginScrub()
            for step in 0..<10 { scrub(to: seconds + Double(step)); try? await Task.sleep(for: .milliseconds(16)) }
            endScrub(at: seconds)
        }
        func check(_ name: String, plays: Bool, near seconds: Double, _ press: () async -> Void) async {
            player.play()
            try? await Task.sleep(for: .seconds(1))
            await press()
            try? await Task.sleep(for: .seconds(2.5))
            let right = (player.rate != 0) == plays && abs(currentPosition - seconds) < 6
            print("timeline: \(right ? "✓" : "✗") \(name): at \(Int(currentPosition)), wanted about \(Int(seconds)), playing \(player.rate != 0)")
        }
        await check("drag, plays on", plays: true, near: 60) { await drag(to: 60) }
        await check("drag, then skip", plays: true, near: 110) { await drag(to: 100); skip(by: 10) }
        await check("drag, then pause", plays: false, near: 40) { await drag(to: 40); pause() }
        await check("drag, then the bar taken again", plays: true, near: 150) { await drag(to: 80); await drag(to: 150) }
        await check("drag, taken over", plays: true, near: 154) { beginScrub(); scrub(to: 20); cancelScrub() }
        await check("click, then pause", plays: false, near: 30) { jump(to: 30); pause() }
        // Space while it's still on its way: it was playing, so it's asked to pause.
        await check("drag, then Space at once", plays: false, near: 45) {
            await drag(to: 45)
            print("timeline: \(playLabel == "Pause" ? "✓" : "✗") on its way: the button says \(playLabel)")
            togglePlayPause()
        }
        await check("drag, then Space twice", plays: true, near: 90) { await drag(to: 90); togglePlayPause(); togglePlayPause() }
        #if !os(tvOS)
        player.play()
        let floated = await pictureHostIfMade?.togglePictureInPicture()
        try? await Task.sleep(for: .seconds(1.5))
        print("timeline: \(floated == true && isInPictureInPicture ? "✓" : "✗") picture in picture starts")
        _ = await pictureHostIfMade?.togglePictureInPicture()
        try? await Task.sleep(for: .seconds(2))
        print("timeline: \(!isInPictureInPicture && player.rate != 0 ? "✓" : "✗") and ends, playing on")
        #endif
        player.pause()
        try? await Task.sleep(for: .seconds(0.5))
        await drag(to: 70)
        try? await Task.sleep(for: .seconds(1.5))
        print("timeline: \(player.rate == 0 && abs(currentPosition - 70) < 3 ? "✓" : "✗") paused, then dragged: stays paused, at \(Int(currentPosition))")
    }

    /// `--demo-timeline <click|drag>`: six presses on the bar, three seconds apart, as the mouse makes them
    /// (with `--hang-log --hang-least 0.03`: how long each holds the app up).
    #if os(macOS)
    private static var testingPages = false
    #endif
    private func testTimeline(_ way: String) async {
        try? await Task.sleep(for: .seconds(8))
        if way == "mixed" { await testMixedPresses(); return }
        #if os(macOS)
        // Another video opened that can't play, then back.
        if way == "gone" {
            guard !Self.testingPages else { return }  // (the videos it opens don't start it again)
            Self.testingPages = true
            player.play()
            try? await Task.sleep(for: .seconds(1))
            DeepLinkRouter.shared.open(.video(id: "gone0000000", title: "Gone"))
            try? await Task.sleep(for: .seconds(5))
            print("timeline: \(player.rate == 0 && !isStopped ? "✓" : "✗") under a video that can't play, the one before is quiet")
            WindowHistory.current?.go(-1)
            try? await Task.sleep(for: .seconds(2))
            print("timeline: \(player.rate != 0 && !isStopped ? "✓" : "✗") gone back to, it carries on")
            // A page opened over the one that can't play, and closed: still quiet.
            DeepLinkRouter.shared.open(.video(id: "gone0000001", title: "Gone"))
            try? await Task.sleep(for: .seconds(3))
            DeepLinkRouter.shared.open(.channel(id: "UCsample", name: "Sample"))
            try? await Task.sleep(for: .seconds(2))
            print("timeline: \(player.rate != 0 ? "✓" : "✗") a page opened over that: it plays on, in the mini player")
            WindowHistory.current?.go(-1)
            try? await Task.sleep(for: .seconds(2))
            print("timeline: \(player.rate == 0 && !isStopped ? "✓" : "✗") and closed: quiet again")
            WindowHistory.current?.go(-1)
            try? await Task.sleep(for: .seconds(2))
            // Next, then Home, then another video: Back is Home, not the video before.
            NowPlaying.shared.playNext()
            try? await Task.sleep(for: .seconds(4))
            DeepLinkRouter.shared.open(.home)
            try? await Task.sleep(for: .seconds(1))
            print("timeline: \(WindowHistory.current?.front == nil ? "✓" : "✗") Home, asked for with a video open over it")
            DeepLinkRouter.shared.open(.video(id: "sample0000x", title: "Another"))
            try? await Task.sleep(for: .seconds(4))
            WindowHistory.current?.go(-1)
            try? await Task.sleep(for: .seconds(2))
            print("timeline: \(WindowHistory.current?.front == nil ? "✓" : "✗") Back from a video opened on Home is Home")
            DeepLinkRouter.shared.open(.video(id: videoId, title: "The first again"))
            try? await Task.sleep(for: .seconds(4))
            WindowHistory.current?.go(-1)
            try? await Task.sleep(for: .seconds(2))
            print("timeline: \(WindowHistory.current?.front == nil ? "✓" : "✗") and from the first one, opened again")
            DeepLinkRouter.shared.open(.search(""))
            try? await Task.sleep(for: .seconds(1.5))
            print("timeline: \(WindowSearch.current?.isEditing == true && WindowSearch.current?.isOpen == true ? "✓" : "✗") Search, asked for, is the field, open")
            print("timeline: \(WindowControl.isTyping ? "✓" : "✗") and it's ready to type in")
            DeepLinkRouter.shared.open(.video(id: "sample0000y", title: "From Search"))
            try? await Task.sleep(for: .seconds(4))
            print("timeline: \(!WindowControl.isTyping && WindowControl.keysTakenFor == "sample0000y" ? "✓" : "✗") a video opened from there has the keys (\(WindowControl.keysTakenFor ?? "nobody"), typing \(WindowControl.isTyping))")
            AppState.front?.showPalette = true
            try? await Task.sleep(for: .seconds(1.5))
            AppState.front?.showPalette = false
            DeepLinkRouter.shared.open(.video(id: "sample0000z", title: "From Go To"))
            try? await Task.sleep(for: .seconds(4))
            print("timeline: \(WindowControl.keysTakenFor == "sample0000z" ? "✓" : "✗") a video opened from Go To has the keys")
            return
        }
        #endif
        for round in 1...6 {
            guard let length = duration, !isStopped else { return }
            let to = length * (round.isMultiple(of: 2) ? 0.2 : 0.6) + Double(round)
            print("timeline: \(way) \(round), playing \(player.rate != 0)")
            if way == "drag" {
                beginScrub()
                for step in 0..<40 {
                    scrub(to: to + Double(step))
                    try? await Task.sleep(for: .milliseconds(16))
                }
                endScrub(at: to + 40)
            } else {
                try? await Task.sleep(for: .milliseconds(80))
                jump(to: to)
            }
            try? await Task.sleep(for: .seconds(3))
            print("timeline: \(way) \(round) done, at \(Int(currentPosition)) wanted about \(Int(to)), playing \(player.rate != 0)")
        }
    }
    #endif

    #if !os(tvOS)
    // MARK: Keys held down

    /// Where a held arrow key has got to; nil when none is held.
    private(set) var heldTime: Double?
    /// An arrow key is moving through the video.
    private(set) var isKeyScrubbing = false
    /// The volume is being changed by its keys (its slider shows).
    private(set) var isKeyingVolume = false
    @ObservationIgnored private var heldKey: PlayerShortcut?
    @ObservationIgnored private var heldTask: Task<Void, Never>?
    @ObservationIgnored private var lastHeldEvent = Date.distantPast
    @ObservationIgnored private var hideVolume: Task<Void, Never>?

    /// An arrow key went down: past a moment, it moves on until let go, faster the longer it's held.
    func keyDown(_ key: PlayerShortcut) {
        guard key.canBeHeld else { return }
        keyUp(heldKey)
        heldKey = key
        lastHeldEvent = .now
        if key.isVolume { showVolume() }
        let before = heldTask
        heldTask = Task { [weak self] in
            await before?.value
            try? await Task.sleep(for: .milliseconds(320))
            guard let self, self.isHeld(key) else { return }
            if key.isVolume { await self.holdVolume(key) } else { await self.holdScrub(key) }
        }
    }

    func keyUp(_ key: PlayerShortcut?) { if key == heldKey { heldKey = nil } }

    /// (Letting go can go unheard, with another window brought forward meanwhile.)
    private func isHeld(_ key: PlayerShortcut) -> Bool {
        guard heldKey == key, !isStopped, !Task.isCancelled else { return false }
        #if os(macOS)
        if let code = key.keyCode, CGEventSource.keyState(.combinedSessionState, key: code) { return true }
        return Date.now.timeIntervalSince(lastHeldEvent) < 1
        #else
        return UIApplication.shared.applicationState == .active
        #endif
    }

    private func holdScrub(_ key: PlayerShortcut) async {
        guard let length = duration, length > 1 else { return }
        let forward: Double = key == .forward5 ? 1 : -1
        // From ten seconds a second to the whole video in about fifteen.
        let fastest = min(max(length / 15, 15), 300)
        var at = time, last = Date.now
        let began = last
        beginScrub()
        isKeyScrubbing = true
        while isHeld(key) {
            let now = Date.now
            let pace = min(10 + (fastest - 10) * min(now.timeIntervalSince(began) / 3, 1), fastest)
            at = min(max(at + forward * pace * now.timeIntervalSince(last), 0), length - 1)
            last = now
            heldTime = at
            scrub(to: at)
            try? await Task.sleep(for: .milliseconds(33))
        }
        endScrub(at: at)
        heldTime = nil
        isKeyScrubbing = false
    }

    private func holdVolume(_ key: PlayerShortcut) async {
        var last = Date.now
        while isHeld(key) {
            let now = Date.now
            changeVolume(by: Float(now.timeIntervalSince(last)) * (key == .volumeUp ? 0.6 : -0.6))
            last = now
            showVolume()
            try? await Task.sleep(for: .milliseconds(33))
        }
    }

    private func showVolume() {
        if !isKeyingVolume { withAnimation(.smooth(duration: 0.2)) { isKeyingVolume = true } }
        hideVolume?.cancel()
        hideVolume = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { withAnimation(.smooth(duration: 0.25)) { self?.isKeyingVolume = false } }
        }
    }
    #endif

    func setChapters(_ chapters: [Chapter]) {
        // (Each known by where it starts: two at the same moment would be one row drawn twice.)
        var starts = Set<Double>()
        self.chapters = chapters.filter { starts.insert($0.start).inserted }
        updateCurrentChapter()
        refreshTVControls()
        #if os(tvOS)
        panelChanged?()
        #endif
    }

    /// Stored, not computed from `time`, so views showing it redraw only when the chapter changes.
    private(set) var currentChapter: Chapter?

    private func updateCurrentChapter() {
        let chapter = chapters.last { $0.start <= time + 0.5 }
        if chapter != currentChapter { currentChapter = chapter }
    }

    func nextChapter() {
        if let next = chapters.first(where: { $0.start > time + 1 }) { seek(to: next.start) }
    }

    /// Back to the start of this chapter, or the previous one if it only just began (like a CD player).
    func previousChapter() {
        guard let current = currentChapter, let index = chapters.firstIndex(of: current) else { return }
        if time - current.start > 3 || index == 0 { seek(to: current.start) } else { seek(to: chapters[index - 1].start) }
    }

    // MARK: SponsorBlock

    private func loadSkipSegments() async {
        let segments = await SponsorBlock.segments(for: details.id, categories: PlaybackPreferences.skippedCategories)
        skipSegments = segments
        // Starting inside a segment because of resume: treat it as already decided.
        let resumedAt = startedFrom
        for segment in segments where resumedAt > segment.start && resumedAt < segment.end { dealtWith.add(segment.id) }
    }

    private func skipSponsorSegmentIfNeeded(at seconds: Double) {
        // Not in SharePlay: every device would seek on its own and fight over the group's position.
        guard player.rate != 0, !followsGroup,
              let segment = skipSegments.first(where: { !dealtWith.contains($0.id) && seconds >= $0.start && seconds < $0.end - 0.5 }),
              // (Turned off since this video opened.)
              PlaybackPreferences.skippedCategories.contains(segment.category)
        else { return }
        dealtWith.add(segment.id)
        watchTime.skipped(segment.end - seconds)
        seek(to: segment.end, byHand: false)
        lastSkip = segment
        refreshTVControls()
        clearSkipTask?.cancel()
        clearSkipTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.lastSkip = nil
            self?.refreshTVControls()
        }
    }

    private func offerJumpBack(to seconds: Double) {
        jumpedFrom = seconds
        clearJumpTask?.cancel()
        clearJumpTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.jumpedFrom = nil
        }
    }

    /// Back to where it was before the last scrub.
    func undoJump() {
        guard let from = jumpedFrom else { return }
        jumpedFrom = nil
        clearJumpTask?.cancel()
        seek(to: from)
    }

    /// Go back to the start of the segment just skipped; it won't be skipped again.
    func undoSkip() {
        guard let segment = lastSkip else { return }
        lastSkip = nil
        dealtWith.keep(segment.id)
        watchTime.skipped(-(segment.end - segment.start))
        seek(to: segment.start)
        refreshTVControls()
    }

    // MARK: Now Playing info

    #if os(tvOS)
    @ObservationIgnored private var votes: ReturnYouTubeDislike.Votes?
    @ObservationIgnored private var infoDescription: String?

    /// How many like and dislike it, once that's known.
    func setVotes(_ votes: ReturnYouTubeDislike.Votes) {
        self.votes = votes
        setInfo(description: infoDescription)
    }
    #endif

    /// Title and description for the system player's info panel (tvOS/iOS).
    func setInfo(description: String?) {
        #if os(tvOS)
        infoDescription = description
        #endif
        #if os(tvOS) || os(iOS)
        func item(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = id
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            return item
        }
        var items = [item(.commonIdentifierTitle, details.title)]
        #if os(tvOS)
        // By the title while the player's controls show: whose it is, and what people thought of it.
        let counts = votes.map { [compactCount($0.likes, of: "like"), compactCount($0.dislikes, of: "dislike")] } ?? []
        let line = ([details.author].compactMap { $0 }.filter { !$0.isEmpty } + counts).joined(separator: " · ")
        if !line.isEmpty { items.append(item(.iTunesMetadataTrackSubTitle, line)) }
        // (The Info tab has that line for its heading: the title comes first in what's under it.)
        let description: String? = line.isEmpty ? description : [details.title, description ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        #endif
        if let description, !description.isEmpty { items.append(item(.commonIdentifierDescription, description)) }
        player.currentItem?.externalMetadata = items
        #endif
    }

    // MARK: Apple TV transport bar

    #if os(tvOS)
    /// Back and Forward through the videos played (set by the video's page): the first buttons in the
    /// transport bar, the one with nowhere to go dimmed. Neither while there's no history either way.
    @ObservationIgnored var stepBack: (() -> Void)? { didSet { refreshTVControls() } }
    @ObservationIgnored var stepForward: (() -> Void)? { didSet { refreshTVControls() } }

    /// What plays after this one (set by the video's page): near the end the player offers it, the
    /// video shrinking into a corner beside it, with a countdown and other choices (`TVUpNextProposal`),
    /// as the TV app does. With Autoplay off and nothing queued, it's only a suggestion: offered as the
    /// video ends, with no countdown.
    struct UpNext {
        let video: VideoSummary
        let others: [VideoSummary]
        /// Plays by itself when the countdown runs out (false: only if chosen).
        var autoplays = true
        let play: (VideoSummary) -> Void
        /// The screen closed without the countdown's video (Cancel, or another chosen).
        var closed: () -> Void = {}
    }
    @ObservationIgnored var upNext: UpNext? { didSet { refreshProposal() } }
    /// Everything that's up next, for the player's panel.
    var nextVideos: [VideoSummary] = [] { didSet { SharePlayModel.shared.nextChanged() } }
    /// The video as the library keeps it, for Like and Watch Later in the player's bar.
    @ObservationIgnored var saved: VideoSummary? { didSet { if saved?.id != oldValue?.id || saved?.title != oldValue?.title { refreshTVControls() } } }
    /// The panel's tabs may be others now (its chapters have come).
    @ObservationIgnored var panelChanged: (() -> Void)?

    /// Chosen in the panel, which closes.
    func playFromPanel(_ video: VideoSummary) {
        chose()
        (controller as? TVPlayerController)?.closePanel()
        upNext?.play(video)
    }

    func jumpFromPanel(to chapter: Chapter) {
        chose()
        (controller as? TVPlayerController)?.closePanel()
        jump(to: chapter)
    }

    /// Autoplay was switched in the player's bar (the page works out what's next again).
    @ObservationIgnored var autoplayChanged: (() -> Void)?
    /// Cancel was chosen on the proposal: this video plays to its end and stops there.
    @ObservationIgnored private(set) var declinedUpNext = false
    /// How long before the end the next video is offered, and counted down from.
    static let proposalLead = 10.0

    /// The offer of what's next, on the item playing: none for a short or live video, with nothing to
    /// offer, or once Cancel has been chosen.
    func refreshProposal() {
        guard let item = player.currentItem else { return }
        guard let next = upNext, !declinedUpNext, !isLive, !SleepTimer.shared.waitsForEndOfVideo, let length = duration, length > Self.proposalLead * 3 else {
            if item.nextContentProposal != nil { item.nextContentProposal = nil }
            return
        }
        if let offered = item.nextContentProposal, offered.title == next.video.displayTitle,
           offered.automaticAcceptanceInterval.isNaN != next.autoplays { return }
        // Only a suggestion: at the end, as YouTube's end screen is, rather than ahead of it.
        let lead = next.autoplays ? Self.proposalLead : 1
        let proposal = AVContentProposal(contentTimeForTransition: CMTime(seconds: length - lead, preferredTimescale: 600),
                                         title: next.video.displayTitle, previewImage: nil)
        // (Left as it is, NaN: never accepted by itself.)
        if next.autoplays { proposal.automaticAcceptanceInterval = Self.proposalLead }
        item.nextContentProposal = proposal
    }

    /// The Up Next screen is up (set by the player as it shows and closes it).
    @ObservationIgnored var proposalShowing = false

    /// The next video has been chosen and is loading in this player's place. This one stays stopped
    /// at its end: the system player starts a finished video again from the beginning when it's
    /// played, and closing the Up Next screen plays it.
    @ObservationIgnored private(set) var handingOver = false

    func handOverToNext() {
        handingOver = true
        hasEnded = true
        player.pause()
        // The next one should have taken over by now; if it couldn't, this one can be played again.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            self?.handingOver = false
        }
    }

    /// The video ended with the Up Next screen still counting down: the next one now, as Play Now
    /// would (one way on, and the screen closes with it). False when the screen isn't up.
    func acceptShowingProposal() -> Bool {
        guard proposalShowing, upNext?.autoplays == true, let proposal = controller?.contentProposalViewController else { return false }
        handOverToNext()
        proposal.dismissContentProposal(for: .accept, animated: true)
        return true
    }

    /// The proposal's Cancel: no next video this time.
    func declineUpNext() {
        declinedUpNext = true
        refreshProposal()
    }

    /// Like, Watch Later, quality and the rest are in the player's bar. "Undo Skip" is a contextual action.
    func attach(_ controller: AVPlayerViewController) {
        self.controller = controller
        controller.speeds = Self.speeds
        refreshTVControls()
        refreshProposal()
    }

    /// When something was last chosen in a menu of the player's bar: choosing closes the menu and the
    /// bar with it, and a Back pressed just after (to close the menu, as it seems) stays on the video.
    @ObservationIgnored private(set) var choseInBarAt = Date.distantPast
    private func chose() { choseInBarAt = .now }

    func refreshTVControls() {
        guard let controller else { return }
        var items: [UIMenuElement] = []
        // Only during a call: there's no starting one from here.
        let sharePlay = SharePlayModel.shared, offersSharePlay = sharePlay.isActive || sharePlay.isEligible
        if offersSharePlay, let saved {
            let symbol = UIImage(systemName: "shareplay")
            let start = { (title: String) in
                UIAction(title: title, subtitle: "Plays it for everyone", image: symbol) { [weak self] _ in
                    self?.chose()
                    Task { if let trouble = await sharePlay.start(saved) { AppState.front?.announce(trouble, symbol: "shareplay.slash") } }
                }
            }
            if sharePlay.isActive {
                let leave = UIAction(title: "Leave SharePlay", image: UIImage(systemName: "rectangle.portrait.and.arrow.right"), attributes: .destructive) { [weak self] _ in
                    self?.chose()
                    sharePlay.leave()
                }
                items.append(UIMenu(title: "SharePlay, \(sharePlay.company)", image: symbol,
                                    children: (sharePlay.isWatching(saved.id) ? [] : [start("Watch This Together")]) + [leave]))
            } else {
                items.append(start("SharePlay"))
            }
        }
        if stepBack != nil || stepForward != nil {
            items.append(UIAction(title: "Back", subtitle: "The video before this one", image: UIImage(systemName: "chevron.backward"),
                                  attributes: stepBack == nil ? .disabled : []) { [weak self] _ in self?.stepBack?() })
            items.append(UIAction(title: "Forward", subtitle: "The video you went back from", image: UIImage(systemName: "chevron.forward"),
                                  attributes: stepForward == nil ? .disabled : []) { [weak self] _ in self?.stepForward?() })
        }
        if let saved {
            let isLiked = context.isLiked(saved.id), isLater = context.contains(saved.id, in: Playlist.watchLaterId)
            items.append(UIAction(title: isLiked ? "Unlike" : "Like", image: UIImage(systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup"), state: isLiked ? .on : .off) { [weak self] _ in
                self?.context.toggleLike(saved)
                self?.refreshTVControls()
            })
            items.append(UIAction(title: isLater ? "Remove from Watch Later" : "Watch Later", image: UIImage(systemName: isLater ? "clock.badge.checkmark.fill" : "clock"),
                                  state: isLater ? .on : .off) { [weak self] _ in
                self?.context.toggleWatchLater(saved)
                self?.refreshTVControls()
            })
            if let channelId = saved.channelId {
                let follows = context.subscription(for: channelId) != nil
                items.append(UIAction(title: follows ? "Unsubscribe" : "Subscribe", subtitle: saved.author, image: UIImage(systemName: follows ? "checkmark" : "plus"),
                                      state: follows ? .on : .off) { [weak self] _ in
                    self?.context.toggleSubscription(channelId: channelId, name: saved.author ?? "", avatarURL: ChannelAvatars.shared.known[channelId])
                    self?.refreshTVControls()
                })
            }
        }
        let auto = UIAction(title: "Auto", subtitle: autoNote.map { $0.prefix(1).uppercased() + $0.dropFirst() },
                            state: !isAudioOnly && qualityCap == 0 ? .on : .off) { [weak self] _ in self?.chose(); self?.setQualityCap(0) }
        let audioOnly = UIAction(title: "Audio Only", image: UIImage(systemName: "headphones"),
                                 state: isAudioOnly ? .on : .off) { [weak self] _ in self?.chose(); self?.setAudioOnly(true) }
        let qualityActions = [auto] + qualityOptions.map { option in
            UIAction(title: option.label, state: !isAudioOnly && option.height == pickedHeight ? .on : .off) { [weak self] _ in
                self?.chose()
                self?.setQualityCap(option.height)
            }
        } + [audioOnly]
        items.append(UIMenu(title: "Quality", image: UIImage(systemName: "sparkles.tv"), options: .singleSelection, children: qualityActions))
        // (Chapters have a tab of their own in the panel: see `TVPlayerPanel`.)
        let timer = SleepTimer.shared
        // (The menu ticks its own choice: the bar isn't rebuilt under the open menu, which closed it and
        // left Back to leave the video. The time left is the ring in the corner.)
        let sleepActions = [UIAction(title: "Off", state: timer.mode == .off ? .on : .off) { [weak self] _ in self?.chose(); timer.set(.off); self?.refreshProposal() }]
            + SleepTimer.choices.map { minutes in
                UIAction(title: "\(minutes) Minutes", state: timer.mode == .minutes(minutes) ? .on : .off) { [weak self] _ in
                    self?.chose()
                    timer.set(.minutes(minutes))
                    self?.refreshProposal()
                }
            }
            + [UIAction(title: "End of Video", state: timer.mode == .endOfVideo ? .on : .off) { [weak self] _ in
                self?.chose()
                timer.set(.endOfVideo)
                // (What's next was already lined up on the player: it's taken off, or it would count down and play.)
                self?.refreshProposal()
            }]
        items.append(UIMenu(title: "Sleep Timer", image: UIImage(systemName: "moon.zzz"),
                            options: .singleSelection, children: sleepActions))
        // On: the next video is offered near the end and plays after a countdown. Off: it stops at the end.
        let queue = PlayQueue.shared, autoplay = queue.playsOn, symbol = UIImage(systemName: autoplay ? "play.square.stack.fill" : "play.square.stack")
        func toggle(_ on: String) -> UIAction {
            UIAction(title: "Autoplay", subtitle: autoplay ? on : "Stops at the end of this video", image: symbol, state: autoplay ? .on : .off) { [weak self] _ in
                self?.chose()
                PlayQueue.shared.toggleAutoplay()
                self?.refreshTVControls()
                self?.autoplayChanged?()
            }
        }
        if let list = queue.list {
            // (One button for both: the bar has room for ten, and the last of them are the system's own.)
            items.append(UIMenu(title: "Autoplay", image: symbol, children: [
                toggle("Carries on with the playlist"),
                UIAction(title: "Leave Playlist", subtitle: list.name, image: UIImage(systemName: "text.badge.xmark")) { [weak self] _ in
                    self?.chose()
                    PlayQueue.shared.leaveList(playing: self?.videoId)
                    self?.refreshTVControls()
                    self?.autoplayChanged?()
                },
            ]))
        } else {
            items.append(toggle("Plays the next video after this one"))
        }
        // (The bar is full: SharePlay has this one's place during a call.)
        if TasteProfile.isEnabled, !offersSharePlay {
            items.append(UIMenu(title: "More or Less Like This", image: UIImage(systemName: "plus.forwardslash.minus"), children: [
                UIAction(title: "More Like This", image: UIImage(systemName: "plus.circle")) { [weak self] _ in self?.answerTaste(more: true) },
                UIAction(title: "Less Like This", image: UIImage(systemName: "minus.circle")) { [weak self] _ in self?.answerTaste(more: false) },
            ]))
        }
        controller.transportBarCustomMenuItems = items
        if let skip = lastSkip {
            controller.contextualActions = [UIAction(title: "Undo Skip \(skip.category.label)", image: UIImage(systemName: "arrow.uturn.backward")) { [weak self] _ in
                self?.undoSkip()
            }]
        } else {
            controller.contextualActions = []
        }
    }
    #else
    private func refreshTVControls() {}
    #endif
}

// MARK: - Every video KoTube has going

extension PlaybackSession {
    /// The page on screen, the mini player and Picture in Picture: each may hold a video, and they may
    /// be the same one.
    private static var everyOpen: [PlaybackSession] {
        var found: [PlaybackSession] = []
        func add(_ session: PlaybackSession?) {
            if let session, !session.isStopped, !found.contains(where: { $0 === session }) { found.append(session) }
        }
        add(current)
        add(NowPlaying.shared.model?.playback)
        add(pictureInPicture?.0)
        return found
    }

    /// A KoTube video is playing somewhere, in either player.
    static var anythingPlaying: Bool {
        #if !os(tvOS)
        if embeddedPlaying != nil { return true }
        #endif
        return everyOpen.contains { $0.player.rate != 0 }
    }

    #if !os(tvOS)
    /// The video playing in YouTube's own player, if one is.
    private static var embeddedPlaying: EmbeddedPlayback? {
        [NowPlaying.shared.model?.embedded, EmbeddedPlayback.pictureInPicture, EmbeddedPlayback.current]
            .lazy.compactMap(\.self).first { !$0.isClosed && $0.isPlaying }
    }
    #endif

    /// Pauses every KoTube video that's playing, and says which, so they can carry on later (Recap's
    /// story is opening: it has the stage, and its own sound).
    static func pauseEverything() -> [any VideoTransport] {
        var playing: [any VideoTransport] = everyOpen.filter { $0.player.rate != 0 }
        #if !os(tvOS)
        if let embeddedPlaying { playing.append(embeddedPlaying) }
        #endif
        playing.forEach { $0.pause() }
        return playing
    }
}
