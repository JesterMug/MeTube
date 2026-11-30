import Foundation
#if !os(macOS)
import UIKit
#endif

/// Keeps the screen on and the device unlocked while a video plays in KoTube: its own player, the
/// mini player, full screen or YouTube's embedded player. Sound alone (Audio Only, the background, a
/// locked screen) lets the device sleep as usual, and so does anything paused, finished or closed.
///
/// `AVPlayer` asks for the same on its own, but only while its picture is attached to a layer: moving
/// to the mini player, another page or the next video can drop that for a moment, and it knows
/// nothing of the embedded player.
@MainActor
final class StayAwake {
    static let shared = StayAwake()

    /// Weak: a player that goes away without saying it stopped must not keep the screen on.
    private let playing = NSHashTable<AnyObject>.weakObjects()
    private var watch: Task<Void, Never>?
    #if os(macOS)
    private var activity: NSObjectProtocol?
    #endif

    private var isPlaying: Bool { !playing.allObjects.isEmpty }

    /// `player` is showing a moving picture, or no longer is. Safe to call often.
    func set(_ showing: Bool, for player: AnyObject) {
        guard showing != playing.contains(player) else { return }
        if showing { playing.add(player) } else { playing.remove(player) }
        if showing { hold(true) }
        guard watch == nil else { return }
        // Let go a moment after the last one stops: between one video and the next there's a gap.
        watch = Task { [weak self] in
            var idle = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(idle == 0 ? 15 : 3))
                guard let self else { return }
                idle = self.isPlaying ? 0 : idle + 1
                if idle >= 2 { break }
            }
            self?.hold(false)
            self?.watch = nil
        }
    }

    private func hold(_ on: Bool) {
        #if os(macOS)
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Playing a video")
        } else if !on, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        #else
        if UIApplication.shared.isIdleTimerDisabled != on { UIApplication.shared.isIdleTimerDisabled = on }
        #endif
    }
}
