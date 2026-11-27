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
/// plays too, small, where its thumbnail is; for music and podcasts only the sound is fetched.
///
/// It keeps out of the way: nothing plays over a video KoTube is already playing or over another
/// app's audio, an iPhone's silent switch silences it, and it can be turned off from the story or in
/// Settings. If a stream can't be had, the story simply goes on with what it has.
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

    private struct Track {
        let player: AVPlayer
        /// Kept alive while it plays: the stream's playlists are served through it.
        let source: HLSSource
        let endObserver: NSObjectProtocol
    }

    private var tracks: [String: Track] = [:]
    /// Most recently wanted last: the oldest is let go when there are too many.
    private var order: [String] = []
    private var loading: [String: Task<Void, Never>] = [:]
    private var fades: [String: Task<Void, Never>] = [:]
    /// The pick the story is on now (it may still be loading, with the last one playing meanwhile).
    private var wanted: Pick?
    private var paused = false
    private var active = false
    private var tookAudioSession = false
    private static let maxTracks = 3

    // MARK: What each card plays

    /// What plays under a card, or nil to carry on with whatever is playing.
    static func pick(for card: RecapCard, in recap: Recap) -> Pick? {
        func song(_ video: RecapVideo?) -> Pick? { video.map { Pick(video: $0, isSong: true) } }
        func video(_ video: RecapVideo?) -> Pick? { video.map { Pick(video: $0) } }
        switch card {
        // The opening sets the tone: the top song when there's music, else the most-watched video.
        case .intro, .time, .summary: return song(recap.music?.topSongs.first) ?? video(recap.topVideos.first)
        case .topChannel, .channels: return video(recap.topChannels.first?.topVideo)
        case .videos: return video(recap.topVideos.first)
        case .music: return song(recap.music?.topSongs.first)
        case .podcasts:
            return (recap.podcasts?.longest ?? recap.podcasts?.topShows.first?.topVideo).map { Pick(video: $0, picture: false) }
        case .binge: return video(recap.binge?.channel.topVideo)
        case .finish: return video(recap.longestSitting)
        default: return nil
        }
    }

    // MARK: Following the story

    /// Whether the soundtrack may play at all right now: it's on, and nothing else is making sound.
    private func mayStart() -> Bool {
        if active { return true }
        guard Self.isEnabled, PlaybackSession.current?.isPlaying != true, !Self.otherAudioIsPlaying else { return false }
        active = true
        return true
    }

    /// The story has moved to a card. Its pick fades in over the last one once its stream is ready
    /// (until then the last keeps playing), and the next card's is fetched ahead so that change is smooth.
    func show(_ card: RecapCard, next: RecapCard?, in recap: Recap) {
        guard mayStart() else { return }
        if let pick = Self.pick(for: card, in: recap), pick != wanted {
            wanted = pick
            prepare(pick) { [weak self] in self?.bring(in: pick) }
        }
        if let next, let ahead = Self.pick(for: next, in: recap), ahead != wanted { prepare(ahead, then: nil) }
    }

    /// Makes a pick's player ready (fetching its stream if it isn't here yet), then calls back.
    private func prepare(_ pick: Pick, then ready: (@MainActor () -> Void)?) {
        order.removeAll { $0 == pick.videoId }
        order.append(pick.videoId)
        if tracks[pick.videoId] != nil { ready?(); return }
        if loading[pick.videoId] != nil {
            // Already on its way (fetched ahead): when it lands it's brought in if it's still wanted.
            return
        }
        loading[pick.videoId] = Task { [weak self] in
            defer { self?.loading[pick.videoId] = nil }
            do {
                let details = try await YouTubeEngine.shared.video(pick.videoId)
                let source = try HLSSource(details: details, maxHeight: 360, startHeight: 144)
                guard !Task.isCancelled, let self, self.active else { return }
                self.add(pick, source: source, length: details.lengthSeconds)
                if self.wanted == pick { self.bring(in: pick) }
            } catch {
                Log.playback.info("recap soundtrack: a stream wasn't available: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func add(_ pick: Pick, source: HLSSource, length: Int?) {
        // A video comes with its picture, at a size fit for a thumbnail (360p at most, under a megabit):
        // a preview, not a showing. Songs and episodes fetch no picture at all.
        let item = source.makePlayerItem(audioOnly: !pick.showsPicture)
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
        if let length, length > 60 {
            player.seek(to: CMTime(seconds: Double(length) * pick.startFraction, preferredTimescale: 600))
        }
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
    }

    /// Cross-fades to a pick whose player is ready.
    private func bring(in pick: Pick) {
        guard active, wanted == pick, let track = tracks[pick.videoId], playing != pick else { return }
        // A video may have started while the stream was being fetched.
        guard PlaybackSession.current?.isPlaying != true else { return }
        #if !os(macOS)
        if !tookAudioSession {
            // Ambient: silent when the iPhone's switch is, and never the reason another app's audio stops.
            tookAudioSession = (try? AVAudioSession.sharedInstance().setCategory(.ambient)) != nil
        }
        #endif
        if let last = playing, let old = tracks[last.videoId] {
            fade(last.videoId, old.player, to: 0, over: 0.9) { old.player.pause() }
        }
        playing = pick
        guard !paused else { return }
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
