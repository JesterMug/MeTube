import AVFoundation

/// Keeps the sound going while a video's player takes up another stream of it (Audio Only turned on
/// or off, a quality picked). A second player plays the sound alone, in step, from just before the
/// switch until the new stream is playing, and the two cross over softly. Without it the sound
/// stopped until the new stream had loaded.
@MainActor
final class SoundBridge {
    private let bridge = AVPlayer()
    private let main: AVPlayer
    private var task: Task<Void, Never>?
    /// The main player's volume, put back however this ends. It's silenced by volume, not mute, so the
    /// player's controls never show it muted.
    private var heldVolume: Float?
    /// The main player has been given its new stream.
    private(set) var swapped = false

    init(main: AVPlayer) {
        self.main = main
        bridge.allowsExternalPlayback = false
        #if !os(macOS)
        bridge.preventsDisplaySleepDuringVideoPlayback = false
        #endif
    }

    /// Where the bridged sound is, to pick the video up from.
    private var position: Double {
        let t = bridge.currentTime().seconds, m = main.currentTime().seconds
        return t.isFinite ? t : m.isFinite ? m : 0
    }

    /// Plays `sound` in step with the main player, then calls `swap` with the moment to start the new
    /// stream at, and hands the sound back once it plays. `swap` gets nil when the bridge couldn't take
    /// over (the video was paused meanwhile, or the sound was slow to come): then it swaps as it did
    /// before, where the video is and as it is.
    func run(sound: AVPlayerItem, swap: @escaping @MainActor (_ at: Double?) -> Void) {
        task = Task { [weak self] in
            guard let self else { return }
            let covering = await self.cover(with: sound)
            guard !Task.isCancelled else { return }
            if covering {
                self.heldVolume = self.main.volume
                self.main.volume = 0
            }
            self.swapped = true
            swap(covering ? self.position : nil)
            if covering { await self.handBack() }
            self.finish()
        }
    }

    /// Stops it where it is (switched again, paused, sought, the sound changed, the video closed): the
    /// main player's sound comes back as it was. Whether the main player already has its new stream.
    @discardableResult
    func cancel() -> Bool {
        task?.cancel()
        finish()
        return swapped
    }

    private func finish() {
        bridge.pause()
        bridge.replaceCurrentItem(with: nil)
        if let heldVolume {
            main.volume = heldVolume
            self.heldVolume = nil
        }
    }

    private func seconds(_ player: AVPlayer) -> Double { player.currentTime().seconds }

    /// Waits (checking every 50 ms) until `done`, or gives up after `limit` seconds.
    private func wait(_ limit: Double, until done: () -> Bool) async -> Bool {
        var waited = 0.0
        while !done() {
            if Task.isCancelled || waited >= limit { return false }
            try? await Task.sleep(for: .milliseconds(50))
            waited += 0.05
        }
        return !Task.isCancelled
    }

    /// Seeks `follower` until it plays within a frame of `leader` (20 ms: any more apart and the two
    /// are heard as an echo while they cross). False if it couldn't.
    private func align(_ follower: AVPlayer, to leader: AVPlayer) async -> Bool {
        var lead = 0.15
        for _ in 0..<5 {
            guard !Task.isCancelled, leader.rate != 0, seconds(leader).isFinite,
                  follower.currentItem?.status == .readyToPlay else { return false }
            let target = CMTime(seconds: seconds(leader) + lead, preferredTimescale: 600)
            await follower.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            guard await wait(1.5, until: { follower.timeControlStatus == .playing || leader.rate == 0 }), leader.rate != 0 else { return false }
            let off = seconds(follower) - seconds(leader)
            if abs(off) < 0.02 { return true }
            lead -= off
        }
        return false
    }

    /// The sound alone, playing silently in step with the main player, then heard. Gives up quickly:
    /// a slow sound stream mustn't hold back the switch.
    private func cover(with sound: AVPlayerItem) async -> Bool {
        bridge.volume = 0
        bridge.isMuted = main.isMuted
        bridge.replaceCurrentItem(with: sound)
        guard await wait(1.5, until: { sound.status != .unknown }), sound.status == .readyToPlay,
              main.timeControlStatus == .playing else { return false }
        bridge.rate = main.rate
        guard await align(bridge, to: main) else { return false }
        bridge.volume = main.volume
        return true
    }

    /// Once the main player plays its new stream: moved to where the sound is, then the two cross.
    private func handBack() async {
        guard let heldVolume else { return }
        let ready = await wait(15) {
            main.rate == 0 || (main.currentItem?.status == .readyToPlay && main.timeControlStatus == .playing)
        }
        // Paused meanwhile, or the new stream never came: the main player has the sound back as it is.
        guard ready, main.rate != 0 else { return }
        bridge.rate = main.rate
        // In step: a quick cross, too short to hear as two. Not in step: straight over, with no overlap
        // (a tiny jump is less noticeable than an echo).
        guard await align(main, to: bridge) else {
            // (Ended meanwhile, by the volume being changed say: the sound is already as it should be.)
            guard !Task.isCancelled else { return }
            main.volume = heldVolume
            bridge.volume = 0
            return
        }
        for step in 1...4 {
            guard !Task.isCancelled else { return }
            let share = Float(step) / 4
            main.volume = heldVolume * share
            bridge.volume = heldVolume * (1 - share)
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
