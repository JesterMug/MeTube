import Foundation
import Observation

/// What plays after the current video, like YouTube's queue: "Play Next" puts a video at the front,
/// "Add to Queue" at the back. When the queue is empty and Autoplay is on, the first Up Next video
/// follows instead. Kept per device for the session (not synced: it's about what's on screen now).
///
/// A playlist plays as a playlist, not as a copy poured into the queue: open any video from one (or
/// press Play All or Shuffle) and it becomes the list being played. The videos after it follow in
/// the playlist's order, the watch page shows the list and where you are in it, and changes made to
/// the playlist meanwhile are followed. Anything queued with Play Next goes first, then the list
/// carries on. Playing a video that isn't in the list leaves it.
@MainActor @Observable
final class PlayQueue {
    static let shared = PlayQueue()

    private(set) var items: [VideoSummary] = []

    /// The playlist being played.
    struct PlayingList: Equatable {
        let playlistId: String
        var name: String
        /// The order it plays in (the playlist's own, or a shuffle of it).
        var videos: [VideoSummary]
        var isShuffled = false
    }

    private(set) var list: PlayingList?
    /// The last video of the list that played: where it picks up after something queued on top of it.
    private var listCursor: String?
    /// The playlist whose page is on screen (or was a moment ago: on the Mac the page gives way to
    /// the video as it opens). A video of it that starts playing plays the playlist from there.
    private var browsing: (list: PlayingList, leftAt: ContinuousClock.Instant?)?
    /// Start the list again when its last video ends.
    var repeatsList = false { didSet { revision += 1 } }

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

    // MARK: Playing a playlist

    /// Plays the playlist as the list (Play All, Shuffle, or opening one of its videos). Returns the
    /// video to start with: `first` if it's in the playlist, else the top of the order.
    @discardableResult
    func play(list playlistId: String, name: String, videos: [VideoSummary], shuffled: Bool = false, startingWith first: String? = nil) -> VideoSummary? {
        guard !videos.isEmpty else { list = nil; return nil }
        var order = shuffled ? videos.shuffled() : videos
        // Shuffled from a chosen video: that one first, the rest in the shuffle.
        if shuffled, let first, let index = order.firstIndex(where: { $0.id == first }) { order.insert(order.remove(at: index), at: 0) }
        list = PlayingList(playlistId: playlistId, name: name, videos: order, isShuffled: shuffled)
        listCursor = nil
        revision += 1
        return order.first { $0.id == first } ?? order.first
    }

    /// A playlist's page is showing (or its videos changed while it is).
    func browse(playlistId: String, name: String, videos: [VideoSummary]) {
        browsing = (PlayingList(playlistId: playlistId, name: name, videos: videos), nil)
        follow(playlistId: playlistId, name: name, videos: videos)
    }

    func stopBrowsing(_ playlistId: String) {
        guard browsing?.list.playlistId == playlistId else { return }
        browsing?.leftAt = .now
    }

    /// The playlist a video just opened from, if it was opened from one.
    private func browsedList(holding id: String) -> PlayingList? {
        guard let browsing, browsing.list.videos.contains(where: { $0.id == id }) else { return nil }
        if let leftAt = browsing.leftAt, ContinuousClock.now - leftAt > .seconds(1) { return nil }
        return browsing.list
    }

    func leaveList() {
        guard list != nil else { return }
        list = nil
        revision += 1
    }

    /// Shuffles what's left to play (or puts the playlist back in its own order), keeping `current` where it is.
    func setShuffled(_ shuffled: Bool, current: String, inOrder: [VideoSummary]) {
        guard var playing = list, playing.isShuffled != shuffled else { return }
        if shuffled {
            let index = playing.videos.firstIndex { $0.id == current } ?? -1
            playing.videos = Array(playing.videos.prefix(index + 1)) + playing.videos.dropFirst(index + 1).shuffled()
        } else if !inOrder.isEmpty {
            playing.videos = inOrder
        }
        playing.isShuffled = shuffled
        list = playing
        revision += 1
    }

    /// The playlist changed while it plays (a video added, removed or renamed): follow it. In its own
    /// order the list simply becomes the playlist; shuffled, removed videos drop out and new ones join the end.
    func follow(playlistId: String, name: String, videos: [VideoSummary]) {
        guard var playing = list, playing.playlistId == playlistId else { return }
        if playing.isShuffled {
            let now = Dictionary(videos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let kept = playing.videos.compactMap { now[$0.id] }
            let known = Set(kept.map(\.id))
            playing.videos = kept + videos.filter { !known.contains($0.id) }
        } else {
            playing.videos = videos
        }
        playing.name = name
        guard playing != list else { return }
        list = playing.videos.isEmpty ? nil : playing
        revision += 1
    }

    /// Where `id` is in the list being played: "3 of 12".
    func position(of id: String) -> (index: Int, count: Int)? {
        guard let list, let index = list.videos.firstIndex(where: { $0.id == id }) else { return nil }
        return (index, list.videos.count)
    }

    /// The video before `current` in the list being played.
    func previous(before current: String) -> VideoSummary? {
        guard let list, let index = list.videos.firstIndex(where: { $0.id == current }), index > 0 else { return nil }
        return list.videos[index - 1]
    }

    private func nextInList(after current: String) -> VideoSummary? {
        guard let list, let index = list.videos.firstIndex(where: { $0.id == current })
                ?? list.videos.firstIndex(where: { $0.id == listCursor }) else { return nil }
        if index + 1 < list.videos.count { return list.videos[index + 1] }
        return repeatsList && list.videos.count > 1 ? list.videos.first : nil
    }

    // MARK: What's next

    /// The video to play when `current` ends: anything queued first, then the rest of the playlist
    /// being played, then (with Autoplay) Up Next.
    func next(after current: String, related: [VideoSummary]) -> VideoSummary? {
        if let queued = items.first(where: { $0.id != current }) { return queued }
        if let listed = nextInList(after: current) { return listed }
        guard autoplay else { return nil }
        return related.first { $0.id != current }
    }

    /// A video is being opened (before its stream is fetched, while the page it was opened from is
    /// still the one on screen). Part of the playlist being played: the list moves to it. Opened from
    /// a playlist's page: that playlist plays on from here. Anything else, unless it was queued on
    /// top of the list, means the list is no longer what's playing.
    func opening(_ id: String) {
        let wasQueued = contains(id)
        if let list, list.videos.contains(where: { $0.id == id }) {
            listCursor = id
        } else if let opened = browsedList(holding: id) {
            // Opened from a playlist's page: that playlist plays on from here.
            list = opened
            listCursor = id
        } else if !wasQueued {
            list = nil
        }
        revision += 1
    }

    /// A video has started: it comes off the queue.
    func started(_ id: String) {
        guard contains(id) else { return }
        items.removeAll { $0.id == id }
        revision += 1
    }
}
