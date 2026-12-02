import AVFoundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import Observation
#if os(macOS)
import CoreAudio
#endif

/// The Recap story's soundtrack. Each card plays what it's about, quietly: the number-one channel's
/// most-watched video under the card for that channel, the top song under the music card, the longest
/// episode under the podcasts card, and so on; cards with nothing of their own carry on with what was
/// playing. Moving between them cross-fades, and what's playing is named on screen. A video's picture
/// plays too, small, in a corner clear of the card's words; for music and podcasts only the sound is
/// fetched.
///
/// A video belongs to its card: a card with nothing of its own carries on with a song, but not with
/// someone talking, and goes quiet (or to the year's top song) instead. The end plays the year's music
/// when there was any, and is quiet when there wasn't.
///
/// Each clip is fetched and its first seconds buffered, picture and sound together, before its card
/// comes up (the next card's while this one plays), so it starts at once and in step.
///
/// It keeps out of the way: KoTube's own video is paused while the story is open (see the story), it
/// never plays over another app's audio, and it can be turned off from the story or in Settings. If a stream can't be had, the story simply goes on with what it has.
@MainActor
@Observable
final class RecapSoundtrack {
    static let enabledKey = "recap.soundtrack"

    /// Settings › Recap Soundtrack (on unless turned off).
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Something to play: a video (or song), and how to play it.
    struct Pick: Hashable, Sendable {
        let videoId: String
        /// "Bohemian Rhapsody", "All Gmod Prop Hunt in 2017".
        let title: String
        /// The artist or channel.
        let byline: String?
        let isSong: Bool
        /// A video to be seen as well as heard: its picture plays, small, where its thumbnail is
        /// (see `RecapLivePicture`). Songs and podcast episodes are sound alone.
        let showsPicture: Bool

        /// Where to come in, as a fraction of its length: past the quiet opening of a song, past a
        /// video's introduction.
        var startFraction: Double { isSong ? 0.2 : 0.15 }
        /// Speech sits lower under the cards than music does.
        var level: Float { isSong ? 0.45 : 0.3 }

        /// Moving pictures nobody pressed play on are the person's call: off when they've turned off
        /// Auto-Play Video Previews, or asked for less motion. The sound plays either way.
        @MainActor static var mayShowPictures: Bool {
            #if os(macOS)
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            #else
            UIAccessibility.isVideoAutoplayEnabled && !UIAccessibility.isReduceMotionEnabled
            #endif
        }

        @MainActor init(video: RecapVideo, isSong: Bool = false, picture: Bool = true) {
            showsPicture = picture && !isSong && Self.mayShowPictures
            videoId = video.id
            if isSong {
                let artist = WatchKind.artistName(fromChannel: video.channelName ?? "")
                title = WatchKind.songTitle(video.title, artist: artist)
                byline = artist.isEmpty ? nil : artist
            } else {
                title = video.title
                byline = video.channelName
            }
            self.isSong = isSong
        }
    }

    /// What is playing, for the story to show.
    private(set) var playing: Pick?

    /// The player whose picture can stand in for a video's thumbnail: only for the video playing now.
    func picture(for videoId: String) -> AVPlayer? {
        guard let playing, playing.showsPicture, playing.videoId == videoId else { return nil }
        return tracks[videoId]?.player
    }

    /// Where a video on the soundtrack is, to carry on from in its own page, and back again.
    func place(of videoId: String) -> Double? {
        guard let seconds = tracks[videoId]?.player.currentTime().seconds, seconds.isFinite else { return nil }
        return seconds
    }

    func move(_ videoId: String, to seconds: Double) {
        guard let player = tracks[videoId]?.player else { return }
        // Near its end there'd be nothing left to show.
        if let length = player.currentItem?.duration.seconds, length.isFinite, seconds > length - 5 { return }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: CMTime(value: 1, timescale: 2))
    }

    private struct Track {
        let player: AVPlayer
        /// Kept alive while it plays: the stream's playlists are served through it.
        let source: HLSSource
        let endObserver: NSObjectProtocol
        /// Ready to play, at its starting point: it can come in. (One fetched ahead goes on to buffer
        /// its first seconds meanwhile, picture and sound together.)
        var ready = false
    }

    private var tracks: [String: Track] = [:]
    /// Most recently wanted last: the oldest is let go when there are too many.
    private var order: [String] = []
    private var loading: [String: Task<Void, Never>] = [:]
    private var loadIds: [String: Int] = [:]
    private var loadCount = 0
    private var fades: [String: Task<Void, Never>] = [:]
    /// The pick the story is on now (it may still be loading, with the last one playing meanwhile).
    private var wanted: Pick?
    private var paused = false
    private var active = false
    private var tookAudioSession = false
    private static let maxTracks = 3

    // MARK: What each card plays

    /// What plays under a card: its own pick, or nil when it has none (see `under(_:in:playing:)`).
    static func pick(for card: RecapCard, in recap: Recap) -> Pick? {
        // A podcast episode is heard, not watched, whichever card it comes up on.
        let shows = Set((recap.podcasts?.topShows ?? []).map(\.name))
        func isEpisode(_ video: RecapVideo) -> Bool {
            video.id == recap.podcasts?.longest?.id || video.channelName.map(shows.contains) == true
                || WatchKind.looksLikePodcast(WatchKind.Viewing(videoId: video.id, title: video.title, channelId: nil,
                                                                channelName: video.channelName, length: video.lengthSeconds, tagged: nil))
        }
        func video(_ video: RecapVideo?) -> Pick? { video.map { Pick(video: $0, picture: !isEpisode($0)) } }
        switch card {
        // The opening sets the tone: the top song when there's music, else the most-watched video.
        case .intro, .time: return topSong(in: recap) ?? video(recap.topVideos.first)
        case .topChannel, .channels: return video(recap.topChannels.first?.topVideo)
        case .videos: return video(recap.topVideos.first)
        case .music: return topSong(in: recap)
        case .podcasts:
            return (recap.podcasts?.longest ?? recap.podcasts?.topShows.first?.topVideo).map { Pick(video: $0, picture: false) }
        case .binge: return video(recap.binge?.channel.topVideo)
        case .finish: return video(recap.longestSitting)
        default: return nil
        }
    }

    /// What plays under a card: its own pick; else a song that's already playing carries on (music sits
    /// under anything), else the year's top song; else nothing. A video or an episode never runs on
    /// into cards that aren't about it. The end is the year's music, or quiet.
    static func under(_ card: RecapCard, in recap: Recap, playing: Pick?) -> Pick? {
        if card == .summary { return topSong(in: recap) }
        if let own = pick(for: card, in: recap) { return own }
        if let playing, playing.isSong { return playing }
        return topSong(in: recap)
    }

    /// The year's top song: from the music card, or failing that a song among the most-watched videos.
    private static func topSong(in recap: Recap) -> Pick? {
        let song = recap.music?.topSongs.first ?? recap.topVideos.first { video in
            WatchKind.looksLikeSong(WatchKind.Viewing(videoId: video.id, title: video.title, channelId: nil,
                                                      channelName: video.channelName, length: nil, tagged: nil))
        }
        return song.map { Pick(video: $0, isSong: true) }
    }

    // MARK: Following the story

    /// Whether the soundtrack may play at all right now: it's on, and nothing else is making sound.
    private func mayStart() -> Bool {
        if active { return true }
        guard Self.isEnabled, !PlaybackSession.anythingPlaying, !Self.otherAudioIsPlaying else { return false }
        active = true
        return true
    }

    /// The story has moved to a card. Its pick fades in over the last one once its stream is ready
    /// (until then the last keeps playing), and the next card's is fetched ahead so that change is smooth.
    func show(_ card: RecapCard, next: RecapCard?, in recap: Recap) {
        guard mayStart() else { return }
        let pick = Self.under(card, in: recap, playing: wanted)
        if pick != wanted {
            wanted = pick
            if let pick {
                prepare(pick) { [weak self] in self?.bring(in: pick) }
            } else {
                quiet()
            }
        }
        if let next, let ahead = Self.under(next, in: recap, playing: pick), ahead != wanted { prepare(ahead, then: nil) }
    }

    /// A card with nothing to play: what was playing fades out (its stream is kept, should the story go back).
    private func quiet() {
        guard let last = playing, let track = tracks[last.videoId] else { playing = nil; return }
        playing = nil
        fade(last.videoId, track.player, to: 0, over: 0.9) { track.player.pause() }
    }

    /// Makes a pick's player ready (fetching its stream if it isn't here yet), then calls back.
    private func prepare(_ pick: Pick, then ready: (@MainActor () -> Void)?) {
        order.removeAll { $0 == pick.videoId }
        order.append(pick.videoId)
        if let track = tracks[pick.videoId] {
            // Still buffering: it's brought in when it's ready, if it's still wanted then.
            if track.ready { ready?() }
            return
        }
        if loading[pick.videoId] != nil {
            // Already on its way (fetched ahead): when it lands it's brought in if it's still wanted.
            return
        }
        loadCount += 1
        let load = loadCount
        loadIds[pick.videoId] = load
        loading[pick.videoId] = Task { [weak self] in
            // (Its own entry only: one stopped and asked for again has a newer load's by now.)
            defer {
                if let self, self.loadIds[pick.videoId] == load {
                    self.loading[pick.videoId] = nil
                    self.loadIds[pick.videoId] = nil
                }
            }
            do {
                let details = try await YouTubeEngine.shared.video(pick.videoId)
                // A picture starts at the size it's shown at, not blurry and sharpening as it plays.
                let source = try HLSSource(details: details, maxHeight: 360, startHeight: pick.showsPicture ? 360 : 144)
                guard !Task.isCancelled, let self, self.active, self.tracks[pick.videoId] == nil else { return }
                let player = self.add(pick, source: source)
                let start = details.lengthSeconds.flatMap { $0 > 60 ? CMTime(seconds: Double($0) * pick.startFraction, preferredTimescale: 600) : nil }
                let cued = await Self.cue(player, at: start)
                guard !Task.isCancelled, self.active, self.tracks[pick.videoId] != nil else { return }
                self.tracks[pick.videoId]?.ready = true
                if self.wanted == pick {
                    // Its card is up already: it starts now, buffering as any stream does.
                    self.bring(in: pick)
                } else {
                    // Fetched ahead: its first seconds are filled while this card plays, so it starts
                    // at once and in step when its own comes up.
                    // (Only one that's ready: asked of any other, the player raises an exception.)
                    if cued, player.status == .readyToPlay, player.currentItem?.status == .readyToPlay { _ = await player.preroll(atRate: 1) }
                }
            } catch {
                Log.playback.info("recap soundtrack: a stream wasn't available: \(String(describing: error), privacy: .public)")
            }
        }
    }

    @discardableResult
    private func add(_ pick: Pick, source: HLSSource) -> AVPlayer {
        // A video comes with its picture, at a size fit for a thumbnail (360p at most, under a megabit):
        // a preview, not a showing. Songs and episodes fetch no picture at all.
        let item = source.makePlayerItem(audioOnly: !pick.showsPicture)
        // A card's worth ahead, not the whole video: what's fetched is what's heard.
        item.preferredForwardBufferDuration = 12
        if pick.showsPicture {
            item.preferredMaximumResolution = CGSize(width: 640, height: 360)
            item.preferredPeakBitRate = 900_000
        }
        let player = AVPlayer(playerItem: item)
        #if DEBUG
        // `--demo-silent`: checks that open the story make no sound.
        if CommandLine.arguments.contains("--demo-silent") { player.isMuted = true }
        #endif
        player.volume = 0
        player.preventsDisplaySleepDuringVideoPlayback = false
        #if !os(macOS)
        player.allowsExternalPlayback = false
        #endif
        // Around again when it ends: a long recap outlasts a short song.
        let observer = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                              object: player.currentItem, queue: .main) { [weak player] _ in
            MainActor.assumeIsolated {
                player?.seek(to: .zero)
                player?.play()
            }
        }
        tracks[pick.videoId] = Track(player: player, source: source, endObserver: observer)
        // Keep the one playing, the one wanted and the one fetched ahead; let older ones go.
        while order.count > Self.maxTracks, let oldest = order.first(where: { $0 != playing?.videoId && $0 != wanted?.videoId }) {
            order.removeAll { $0 == oldest }
            release(oldest)
        }
        return player
    }

    /// Waits for the stream to be ready and puts it at its starting point. Gives up waiting after a
    /// few seconds: then it starts as it is, and catches up as any stream does.
    @discardableResult
    private static func cue(_ player: AVPlayer, at start: CMTime?) async -> Bool {
        guard let item = player.currentItem, await becomesReady(item, within: .seconds(8)), !Task.isCancelled else { return false }
        if let start { _ = await player.seek(to: start) }
        return true
    }

    /// Whether an item gets ready to play within the time given (false if it fails, or the wait is
    /// cancelled). Looked at every tenth of a second: a few dozen reads of one property, at most.
    private static func becomesReady(_ item: AVPlayerItem, within limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !Task.isCancelled {
            switch item.status {
            case .readyToPlay: return true
            case .failed: return false
            default: break
            }
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// Cross-fades to a pick whose player is ready.
    private func bring(in pick: Pick) {
        guard active, wanted == pick, let track = tracks[pick.videoId], track.ready, playing != pick else { return }
        // A video may have started while the stream was being fetched.
        guard !PlaybackSession.anythingPlaying else { return }
        #if !os(macOS)
        if !tookAudioSession {
            // Heard whatever the silent switch says (through AirPods too), as a video is. It only ever
            // starts when nothing else is playing (see `mayStart`).
            tookAudioSession = (try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)) != nil
        }
        #endif
        if let last = playing, let old = tracks[last.videoId] {
            fade(last.videoId, old.player, to: 0, over: 0.9) { old.player.pause() }
        }
        playing = pick
        guard !paused else { return }
        // Still buffering ahead: it plays with what it has.
        track.player.cancelPendingPrerolls()
        track.player.play()
        fade(pick.videoId, track.player, to: pick.level, over: 1.2)
    }

    /// Follows the story: quiet while it's held or in the background, back when it moves on.
    func setPaused(_ paused: Bool) {
        guard self.paused != paused else { return }
        self.paused = paused
        guard let playing, let track = tracks[playing.videoId] else { return }
        if paused {
            fade(playing.videoId, track.player, to: 0, over: 0.35) { track.player.pause() }
        } else {
            track.player.play()
            fade(playing.videoId, track.player, to: playing.level, over: 0.6)
        }
    }

    /// Fades out and lets go of every stream. Safe to call when nothing is playing.
    func stop() {
        let current = playing.flatMap { tracks[$0.videoId]?.player }
        letGo(except: playing?.videoId)
        guard let current, let id = playing?.videoId else { finish(); return }
        playing = nil
        fade(id, current, to: 0, over: 0.4) { [weak self] in
            self?.release(id)
            self?.finish()
        }
    }

    /// Stops at once, with no fade: a video is about to play.
    func stopNow() {
        letGo(except: nil)
        playing = nil
        finish()
    }

    private func letGo(except kept: String?) {
        active = false
        wanted = nil
        loading.values.forEach { $0.cancel() }
        loading = [:]
        loadIds = [:]
        for id in Array(tracks.keys) where id != kept { release(id) }
        order = order.filter { $0 == kept }
    }

    private func release(_ id: String) {
        fades[id]?.cancel()
        fades[id] = nil
        guard let track = tracks.removeValue(forKey: id) else { return }
        NotificationCenter.default.removeObserver(track.endObserver)
        track.player.pause()
        track.player.replaceCurrentItem(with: nil)
    }

    private func finish() {
        #if !os(macOS)
        // Back to how videos play (with the silent switch on, and in the background).
        if tookAudioSession { try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback) }
        #endif
        tookAudioSession = false
    }

    // MARK: Volume

    private func fade(_ id: String, _ player: AVPlayer, to volume: Float, over seconds: Double, then finish: (@MainActor () -> Void)? = nil) {
        fades[id]?.cancel()
        fades[id] = Task {
            let steps = max(1, Int(seconds / 0.04))
            let from = player.volume
            for step in 1...steps {
                try? await Task.sleep(for: .milliseconds(40))
                if Task.isCancelled { return }
                player.volume = from + (volume - from) * Float(step) / Float(steps)
            }
            finish?()
        }
    }

    // MARK: Other audio

    /// Another app is playing something (music, a call): the soundtrack stays out of it.
    private static var otherAudioIsPlaying: Bool {
        #if os(macOS)
        // The Mac has no audio session to ask, so ask Core Audio which apps are producing sound: any
        // but this one counts. An app that holds the output open while silent counts too, which only
        // costs the soundtrack.
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return false }
        let own = ProcessInfo.processInfo.processIdentifier
        return processes.contains { process in
            var pid: pid_t = 0, playing: UInt32 = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size), playingSize = UInt32(MemoryLayout<UInt32>.size)
            var pidAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal,
                                                        mElement: kAudioObjectPropertyElementMain)
            var playingAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput, mScope: kAudioObjectPropertyScopeGlobal,
                                                            mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(process, &pidAddress, 0, nil, &pidSize, &pid) == noErr, pid != own,
                  AudioObjectGetPropertyData(process, &playingAddress, 0, nil, &playingSize, &playing) == noErr else { return false }
            return playing != 0
        }
        #else
        return AVAudioSession.sharedInstance().isOtherAudioPlaying
        #endif
    }
}
