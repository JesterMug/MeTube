import AVFoundation
import Observation
#if os(macOS)
import CoreAudio
#endif

/// The Recap story's soundtrack: the period's most-played song, quietly, under the cards (or, with no
/// music in the period, the sound of the most-watched video). Only the sound is fetched.
///
/// It keeps out of the way: nothing plays over a video KoTube is already playing or over another
/// app's audio, an iPhone's silent switch silences it, and it can be turned off from the story or in
/// Settings. If the stream can't be had, the story simply goes on without it.
@MainActor
@Observable
final class RecapSoundtrack {
    static let enabledKey = "recap.soundtrack"

    /// Settings › Recap Soundtrack (on unless turned off).
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// What is playing, for the story's label: "Bohemian Rhapsody · Queen".
    private(set) var label: String?

    private var player: AVPlayer?
    /// Kept alive while it plays: the stream's playlists are served through it.
    private var source: HLSSource?
    private var loading: Task<Void, Never>?
    private var fade: Task<Void, Never>?
    private var endObserver: NSObjectProtocol?
    private var paused = false
    private var level: Float = 0.45
    private var tookAudioSession = false

    /// The piece chosen for a recap.
    struct Pick: Equatable {
        let videoId: String
        let label: String
        /// Where to start, as a fraction of its length (a video's opening is rarely its best part).
        let startFraction: Double
        let level: Float
    }

    /// The period's top song; without music, its most-watched video, quieter.
    static func pick(for recap: Recap) -> Pick? {
        if let song = recap.music?.topSongs.first {
            let artist = WatchKind.artistName(fromChannel: song.channelName ?? "")
            let title = WatchKind.songTitle(song.title, artist: artist)
            return Pick(videoId: song.id, label: artist.isEmpty ? title : "\(title) · \(artist)", startFraction: 0, level: 0.45)
        }
        guard let video = recap.topVideos.first else { return nil }
        return Pick(videoId: video.id, label: video.title, startFraction: 0.15, level: 0.22)
    }

    /// Starts the soundtrack for a recap, unless it's off or something is already playing.
    func start(for recap: Recap) {
        guard Self.isEnabled, player == nil, loading == nil, let pick = Self.pick(for: recap) else { return }
        guard PlaybackSession.current?.isPlaying != true, !Self.otherAudioIsPlaying else { return }
        level = pick.level
        loading = Task { [weak self] in
            do {
                let details = try await YouTubeEngine.shared.video(pick.videoId)
                let source = try HLSSource(details: details, maxHeight: 360, startHeight: 144)
                guard !Task.isCancelled, let self else { return }
                self.begin(source: source, pick: pick, length: details.lengthSeconds)
            } catch {
                Log.playback.info("recap soundtrack unavailable: \(String(describing: error), privacy: .public)")
            }
            self?.loading = nil
        }
    }

    private func begin(source: HLSSource, pick: Pick, length: Int?) {
        // A video may have started while the stream was being fetched.
        guard PlaybackSession.current?.isPlaying != true else { return }
        let player = AVPlayer(playerItem: source.makePlayerItem(audioOnly: true))
        player.volume = 0
        player.preventsDisplaySleepDuringVideoPlayback = false
        #if !os(macOS)
        player.allowsExternalPlayback = false
        // Ambient: silent when the iPhone's switch is, and never the reason another app's audio stops.
        tookAudioSession = (try? AVAudioSession.sharedInstance().setCategory(.ambient)) != nil
        #endif
        if let length, length > 60, pick.startFraction > 0 {
            player.seek(to: CMTime(seconds: Double(length) * pick.startFraction, preferredTimescale: 600))
        }
        // Around again when it ends: a long recap outlasts a short song.
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: player.currentItem, queue: .main) { [weak player] _ in
            MainActor.assumeIsolated {
                player?.seek(to: .zero)
                player?.play()
            }
        }
        self.source = source
        self.player = player
        label = pick.label
        if !paused {
            player.play()
            fade(to: level, over: 1.6)
        }
    }

    /// Follows the story: quiet while it's held or in the background, back when it moves on.
    func setPaused(_ paused: Bool) {
        guard self.paused != paused else { return }
        self.paused = paused
        guard let player else { return }
        if paused {
            fade(to: 0, over: 0.35) { player.pause() }
        } else {
            player.play()
            fade(to: level, over: 0.6)
        }
    }

    /// Fades out and lets go of the stream. Safe to call when nothing is playing.
    func stop() {
        loading?.cancel()
        loading = nil
        label = nil
        guard let player else { return }
        self.player = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        let source = source
        self.source = nil
        let restore = tookAudioSession
        tookAudioSession = false
        fade?.cancel()
        fade = Task {
            await Self.ramp(player, to: 0, over: 0.4)
            player.pause()
            player.replaceCurrentItem(with: nil)
            _ = source  // released only once the player has let go of it
            #if !os(macOS)
            // Back to how videos play (with the silent switch on, and in the background), unless one
            // already started and set that itself.
            if restore { try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback) }
            #endif
        }
    }

    /// Stops at once, with no fade: a video is about to play.
    func stopNow() {
        loading?.cancel()
        loading = nil
        label = nil
        fade?.cancel()
        fade = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        source = nil
        #if !os(macOS)
        if tookAudioSession { try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback) }
        #endif
        tookAudioSession = false
    }

    // MARK: Volume

    private func fade(to volume: Float, over seconds: Double, then finish: (@MainActor () -> Void)? = nil) {
        guard let player else { return }
        fade?.cancel()
        fade = Task {
            await Self.ramp(player, to: volume, over: seconds)
            if !Task.isCancelled { finish?() }
        }
    }

    private static func ramp(_ player: AVPlayer, to volume: Float, over seconds: Double) async {
        let steps = max(1, Int(seconds / 0.04))
        let from = player.volume
        for step in 1...steps {
            try? await Task.sleep(for: .milliseconds(40))
            if Task.isCancelled { return }
            player.volume = from + (volume - from) * Float(step) / Float(steps)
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
