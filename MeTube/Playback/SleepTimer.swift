import Foundation
import Observation

/// Stops playback after a while, or when the current video ends, fading the sound out over a few
/// seconds first so it doesn't cut off mid-sentence. Device-wide and for this session only: it covers
/// whatever is playing (the mini player and Up Next included) and is off again after it fires.
@MainActor @Observable
final class SleepTimer {
    static let shared = SleepTimer()

    enum Mode: Equatable {
        case off
        case minutes(Int)
        case endOfVideo
    }

    private(set) var mode: Mode = .off
    /// When a timed stop happens.
    private(set) var endsAt: Date?
    @ObservationIgnored private var task: Task<Void, Never>?

    static let choices = [15, 30, 45, 60, 90]

    var isActive: Bool { mode != .off }

    func set(_ mode: Mode) {
        task?.cancel()
        task = nil
        self.mode = mode
        endsAt = nil
        guard case .minutes(let minutes) = mode else { return }
        let end = Date.now.addingTimeInterval(TimeInterval(minutes * 60))
        endsAt = end
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow))
            guard !Task.isCancelled else { return }
            await self?.fire()
        }
    }

    /// Called when a video reaches its end: true when the timer was waiting for that, and playback
    /// should stop here instead of going on to the next video.
    func stopsAtEndOfVideo() -> Bool {
        guard mode == .endOfVideo else { return false }
        mode = .off
        return true
    }

    /// Set to stop when this video ends: nothing is offered to play after it.
    var waitsForEndOfVideo: Bool { mode == .endOfVideo }

    /// "23 min", or "Under a minute"; nil when not timed.
    func remaining(at now: Date = .now) -> String? {
        switch mode {
        case .off: nil
        case .endOfVideo: "End of video"
        case .minutes:
            endsAt.map { end in
                let minutes = Int((end.timeIntervalSince(now) / 60).rounded(.up))
                return minutes <= 1 ? "Under a minute" : "\(minutes) min"
            }
        }
    }

    /// Fades out the playing video's sound over four seconds, pauses, and puts the volume back.
    private func fire() async {
        mode = .off
        endsAt = nil
        task = nil
        // (A video playing in YouTube's own player has no sound of ours to fade: it's paused.)
        #if !os(tvOS)
        EmbeddedPlayback.current?.pause()
        #endif
        guard let session = NowPlaying.shared.model?.playback ?? PlaybackSession.current else { return }
        let start = session.player.volume
        for step in stride(from: 1, through: 20, by: 1) {
            session.player.volume = start * Float(20 - step) / 20
            try? await Task.sleep(for: .milliseconds(200))
        }
        session.pause()
        session.player.volume = session.volume  // mute is separate (player.isMuted)
    }
}
