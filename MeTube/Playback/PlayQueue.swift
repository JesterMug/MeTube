import Foundation
import Observation

/// What plays after the current video, like YouTube's queue: "Play Next" puts a video at the front,
/// "Add to Queue" at the back. When the queue is empty and Autoplay is on, the first Up Next video
/// follows instead. Kept per device for the session (not synced: it's about what's on screen now).
@MainActor @Observable
final class PlayQueue {
    static let shared = PlayQueue()

    private(set) var items: [VideoSummary] = []

    /// Play the first related video when a video ends and the queue is empty.
    var autoplay: Bool = UserDefaults.standard.object(forKey: "autoplay") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoplay, forKey: "autoplay") }
    }

    /// Bumped on every change so views can animate and give feedback.
    private(set) var revision = 0

    var isEmpty: Bool { items.isEmpty }

    func contains(_ id: String) -> Bool { items.contains { $0.id == id } }

    func playNext(_ video: VideoSummary) {
        items.removeAll { $0.id == video.id }
        items.insert(video, at: 0)
        revision += 1
    }

    func add(_ video: VideoSummary) {
        guard !contains(video.id) else { return }
        items.append(video)
        revision += 1
    }

    func remove(_ id: String) {
        items.removeAll { $0.id == id }
        revision += 1
    }

    func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
        revision += 1
    }

    func clear() {
        items = []
        revision += 1
    }

    /// Replaces the queue (Play All / Shuffle on a playlist).
    func replace(with videos: [VideoSummary]) {
        items = videos
        revision += 1
    }

    /// The video to play when `current` ends: the queue first, then (with Autoplay) Up Next.
    func next(after current: String, related: [VideoSummary]) -> VideoSummary? {
        if let queued = items.first(where: { $0.id != current }) { return queued }
        guard autoplay else { return nil }
        return related.first { $0.id != current }
    }

    /// Takes `video` off the queue as it starts playing.
    func started(_ id: String) {
        guard contains(id) else { return }
        items.removeAll { $0.id == id }
        revision += 1
    }
}
