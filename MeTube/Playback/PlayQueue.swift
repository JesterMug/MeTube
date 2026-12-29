import Foundation
import Observation

/// What plays after the current video: "Play Next" puts a video at the front,
/// "Add to Queue" at the back. When the queue is empty and Autoplay is on, the first Up Next video
/// follows instead. Kept per device for the session (not synced: it's about what's on screen now).
///
/// A playlist plays as a playlist, not as a copy poured into the queue: open any video from one (or
/// press Play All or Shuffle) and it becomes the list being played. The videos after it follow in
/// the playlist's order, the watch page shows the list and where you are in it, and changes made to
/// the playlist meanwhile are followed. Anything queued with Play Next goes first, then the list
/// carries on. Playing a video that isn't in the list leaves it.
///
/// Autoplay is for whichever is playing: with it off, a playlist stops at the end of the video too,
/// unless the playlist itself was asked for (Play or Shuffle). What's queued always plays.
@MainActor @Observable
final class PlayQueue {
    static let shared = PlayQueue(played: .shared)

    /// What each video was last played in. (Its own, in memory, for a queue of the checks.)
    let played: PlayedLists

    init(played: PlayedLists? = nil) { self.played = played ?? PlayedLists() }

    private(set) var items: [VideoSummary] = []

    /// The playlist being played.
    struct PlayingList: Equatable {
        let playlistId: String
        var name: String
        /// The order it plays in (the playlist's own, or a shuffle of it).
        var videos: [VideoSummary]
        var isShuffled = false
        /// Only some of it was chosen (Watch Later's dial): what else is in the playlist isn't added as it plays.
        var isPart = false
        /// Asked for as a whole (Play, Shuffle, Siri), not come to by opening one of its videos: it plays on
        /// with Autoplay off too, until the Autoplay button is pressed.
        var isAsked = false
    }

    private(set) var list: PlayingList? { didSet { listIds = Set(list?.videos.map(\.id) ?? []) } }
    /// Looked in by every row of a page that says which playlist its video is in.
    @ObservationIgnored private var listIds: Set<String> = []
    /// The last video of the list that played: where it picks up after something queued on top of it.
    private var listCursor: String?
    /// Where that video was in the list, for when it's removed from the playlist while it plays.
    private var listCursorIndex = 0
    /// The playlist whose page is on screen (or was a moment ago: on the Mac the page gives way to
    /// the video as it opens). A video of it that starts playing plays the playlist from there.
    private var browsing: (list: PlayingList, leftAt: ContinuousClock.Instant?)?
    /// Start the list again when its last video ends.
    var repeatsList = false

    /// Play what's next when a video ends: the rest of the playlist being played, else the top of Up Next.
    var autoplay: Bool = UserDefaults.standard.object(forKey: "autoplay") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoplay, forKey: "autoplay") }
    }

    /// A Focus is keeping Autoplay off on this device (see `KoTubeFocus`). The setting itself is left
    /// alone, so it isn't carried to your other devices and is as it was when the Focus ends.
    var heldByFocus = UserDefaults.standard.bool(forKey: PlayQueue.heldByFocusKey) {
        didSet { UserDefaults.standard.set(heldByFocus, forKey: PlayQueue.heldByFocusKey) }
    }
    static let heldByFocusKey = "focus.stopsAutoplay"

    /// Whether the next video plays by itself now: Autoplay is on, and no Focus is holding it off.
    var autoplays: Bool { autoplay && !heldByFocus }

    /// Whether something plays by itself after this video, as the Autoplay button shows it: Autoplay is
    /// on, or the playlist being played was asked for.
    var playsOn: Bool { autoplays || list?.isAsked == true }

    /// The Autoplay button. Pressed while a Focus holds Autoplay off, it lets go for the rest of that Focus.
    func toggleAutoplay() {
        if playsOn {
            if autoplays { autoplay = false }
            if list?.isAsked == true { list?.isAsked = false }
        } else {
            if !autoplay { autoplay = true }
            if heldByFocus { heldByFocus = false }
        }
    }

    /// Bumped on every change so views can animate and give feedback.
    private(set) var revision = 0

    var isEmpty: Bool { items.isEmpty }

    func contains(_ id: String) -> Bool { items.contains { $0.id == id } }

    func playNext(_ video: VideoSummary) {
        var video = video
        video.asPlayed = nil
        items.removeAll { $0.id == video.id }
        items.insert(video, at: 0)
        revision += 1
    }

    func add(_ video: VideoSummary) {
        guard !contains(video.id) else { return }
        var video = video
        video.asPlayed = nil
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

    /// Everything forgotten: the queue, the playlist being played and the one being browsed. For a
    /// change of profile (the other profile's playlist mustn't carry on playing in this one).
    func reset() {
        items = []
        list = nil
        listCursor = nil
        listCursorIndex = 0
        browsing = nil
        repeatsList = false
        opensAlone = nil
        opensAsPlayed = nil
        (upNextOwner, upNextHead, upNextRemoved) = (nil, [], [])
        forgetUndo()
        revision += 1
    }

    // MARK: Playing a playlist

    /// One of each video, in order. Two devices adding the same video before they sync leave it in a
    /// playlist twice for a moment; a list that held it twice could never get past the second one.
    private static func distinct(_ videos: [VideoSummary]) -> [VideoSummary] {
        var seen = Set<String>()
        return videos.filter { seen.insert($0.id).inserted }
    }

    /// Plays the playlist as the list (Play All, Shuffle, or opening one of its videos). Returns the
    /// video to start with: `first` if it's in the playlist, else the top of the order.
    @discardableResult
    func play(list playlistId: String, name: String, videos: [VideoSummary], shuffled: Bool = false, startingWith first: String? = nil, isPart: Bool = false) -> VideoSummary? {
        let videos = Self.distinct(videos)
        guard !videos.isEmpty else { leaveList(); return nil }
        var order = shuffled ? videos.shuffled() : videos
        // Shuffled from a chosen video: that one first, the rest in the shuffle.
        if shuffled, let first, let index = order.firstIndex(where: { $0.id == first }) { order.insert(order.remove(at: index), at: 0) }
        list = PlayingList(playlistId: playlistId, name: name, videos: order, isShuffled: shuffled, isPart: isPart, isAsked: true)
        listCursor = nil
        listCursorIndex = 0
        revision += 1
        #if !os(tvOS)
        SiriLearning.playedPlaylist(id: playlistId, name: name, count: videos.count)
        #endif
        let start = order.first { $0.id == first } ?? order.first
        if let start { PlaybackSession.comesInTurn(start.id) }
        return start
    }

    /// A playlist's page has come on screen: a video of it opened now plays the playlist from there.
    func browse(playlistId: String, name: String, videos: [VideoSummary]) {
        browsing = (PlayingList(playlistId: playlistId, name: name, videos: Self.distinct(videos)), nil)
    }

    /// The page's playlist changed while it is (or was) being browsed. Whether the page is still the
    /// one on screen doesn't change: a page underneath a video mustn't start claiming videos again.
    func browsedPlaylistChanged(playlistId: String, name: String, videos: [VideoSummary]) {
        guard let current = browsing, current.list.playlistId == playlistId else { return }
        browsing = (PlayingList(playlistId: playlistId, name: name, videos: Self.distinct(videos)), current.leftAt)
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

    /// Whether opening this video now plays the playlist being looked at, from it.
    func opensWithList(_ id: String) -> Bool { browsedList(holding: id) != nil }

    /// The video about to open plays by itself (Play Just This), not as part of the playlist it's in.
    private var opensAlone: String?
    /// `playing`: the video playing now. Chosen for that one, it plays on, and the playlist stops here.
    func openAlone(_ id: String, playing: String? = nil) {
        if id == playing { leaveList(playing: id) } else { opensAlone = id }
    }

    /// The video about to open plays as it did last (see `VideoSummary.asPlayed`), where only its ID is passed on.
    private var opensAsPlayed: String?
    func openAsPlayed(_ id: String) { opensAsPlayed = id }

    /// `playing`: the video that plays on, by itself from here. The others stay as they were played.
    func leaveList(playing: String? = nil) {
        if let playing { played.forget([playing]) }
        guard list != nil else { return }
        list = nil
        listCursor = nil
        listCursorIndex = 0
        revision += 1
    }

    /// Shuffles what's left to play (or puts the playlist back in its own order), keeping what has
    /// played, and the list's place, where they are. `current` may be something queued on top of the
    /// list: then the place is the list's own last video.
    func setShuffled(_ shuffled: Bool, current: String, inOrder: [VideoSummary]) {
        guard var playing = list, playing.isShuffled != shuffled else { return }
        if shuffled {
            let anchor = playing.videos.contains { $0.id == current } ? current : listCursor
            let index = playing.videos.firstIndex { $0.id == anchor } ?? -1
            playing.videos = Array(playing.videos.prefix(index + 1)) + playing.videos.dropFirst(index + 1).shuffled()
        } else {
            let chosen = playing.isPart ? Set(playing.videos.map(\.id)) : nil
            let inOrder = Self.distinct(inOrder).filter { chosen?.contains($0.id) ?? true }
            // No order to go back to (the playlist is gone): it stays as it is, shuffled.
            guard !inOrder.isEmpty else { return }
            playing.videos = inOrder
        }
        playing.isShuffled = shuffled
        list = playing
        if let cursor = listCursor, let index = playing.videos.firstIndex(where: { $0.id == cursor }) { listCursorIndex = index }
        revision += 1
    }

    /// The playlist changed while it plays (a video added, removed or renamed, or the playlist
    /// deleted): follow it. In its own order the list simply becomes the playlist; shuffled, removed
    /// videos drop out and new ones join the end.
    func follow(playlistId: String, name: String, videos: [VideoSummary]) {
        guard var playing = list, playing.playlistId == playlistId else { return }
        let videos = Self.distinct(videos)
        if playing.isShuffled || playing.isPart {
            let now = Dictionary(videos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let kept = playing.videos.compactMap { now[$0.id] }
            let known = Set(kept.map(\.id))
            playing.videos = playing.isPart ? kept : kept + videos.filter { !known.contains($0.id) }
        } else {
            playing.videos = videos
        }
        playing.name = name
        guard playing != list else { return }
        if playing.videos.isEmpty {
            leaveList()
        } else {
            list = playing
            // Still there: its place may have moved. Gone: the place stays, and what slid into it is next.
            if let cursor = listCursor, let index = playing.videos.firstIndex(where: { $0.id == cursor }) { listCursorIndex = index }
            revision += 1
        }
    }

    /// Downloads played as a list: its videos, or its music.
    static let downloadsPrefix = "downloads."

    /// The library changed: the playlist being played follows what's in it now, whether or not its page is open.
    func followLibrary(_ playable: (String) -> (name: String, videos: [VideoSummary])) {
        // (A shared playlist has its own store, and Downloads played as a list is no playlist: looked up
        // here it would have no videos, and the rest of the list would be lost.)
        guard let playing = list, !playing.playlistId.hasPrefix(SharedPlaylist.idPrefix), !playing.playlistId.hasPrefix(Self.downloadsPrefix) else { return }
        let playlist = playable(playing.playlistId)
        follow(playlistId: playing.playlistId, name: playlist.name, videos: playlist.videos)
    }

    /// Where the list is: the place of `id` if it's in the list, else (something queued is playing
    /// on top of it) of the list's own last video.
    func position(of id: String) -> (index: Int, count: Int)? {
        guard let list else { return nil }
        guard let index = list.videos.firstIndex(where: { $0.id == id }) ?? list.videos.firstIndex(where: { $0.id == listCursor }) else { return nil }
        return (index, list.videos.count)
    }

    /// One of the list being played's own videos.
    func isInList(_ id: String) -> Bool { list != nil && listIds.contains(id) }

    /// The playlist `id` was last played in, which is the one it plays in when it's opened from Home or
    /// History: "Music · 30 of 46" while that playlist is playing, else "Music".
    func listNote(for id: String) -> String? {
        guard let kept = played.list(for: id) else { return nil }
        guard let list, list.playlistId == kept.playlistId, isInList(id), let place = position(of: id) else { return kept.name }
        return "\(list.name) · \(place.index + 1) of \(place.count)"
    }

    /// The video before `current` in the list being played.
    func previous(before current: String) -> VideoSummary? {
        guard let list, let index = list.videos.firstIndex(where: { $0.id == current }), index > 0 else { return nil }
        return list.videos[index - 1]
    }

    /// What the list plays next. Its place is the last of its own videos that played (not `current`,
    /// which may be something queued on top, even a later video of this same list). If that video
    /// has since been removed from the playlist, the one that slid into its place is next.
    private func nextInList(after current: String) -> VideoSummary? {
        guard let list else { return nil }
        let videos = list.videos
        func at(_ index: Int) -> VideoSummary? {
            if index < videos.count { return videos[index] }
            return repeatsList ? videos.first : nil
        }
        // (The one it would play is the one playing, queued on top of it: the list goes on from there.)
        func wrapped(_ index: Int) -> VideoSummary? {
            guard let next = at(index), next.id == current, let listCursor, listCursor != current else { return at(index) }
            return at(index < videos.count ? index + 1 : 1)
        }
        if let index = videos.firstIndex(where: { $0.id == (listCursor ?? current) }) ?? (listCursor == nil ? nil : videos.firstIndex { $0.id == current }) {
            // Repeat with one video in the list plays it again.
            return wrapped(index + 1)
        }
        // The list's place was removed from the playlist while it played.
        guard listCursor != nil else { return nil }
        return wrapped(min(listCursorIndex, videos.count))
    }

    // MARK: What's next

    /// What's certain to come after `current`: what's queued, then the rest of the playlist being played.
    func lined(after current: String) -> [VideoSummary] {
        var seen: Set<String> = [current]
        let videos = list?.videos ?? []
        // (The one playing was taken out of its playlist: what slid into its place is next, as in `nextInList`.)
        let from = videos.firstIndex { $0.id == (listCursor ?? current) }.map { $0 + 1 } ?? (listCursor == nil ? videos.count : min(listCursorIndex, videos.count))
        return (items + videos.dropFirst(from)).filter { seen.insert($0.id).inserted }
    }

    /// The video after `current`, for Next: anything queued first, then the rest of the playlist being
    /// played, then (with Autoplay) Up Next. What starts by itself is `follows`.
    /// `choose` picks from Up Next (asked only when it comes to that); without it, the first.
    func next(after current: String, related: [VideoSummary], choose: (([VideoSummary]) -> VideoSummary?)? = nil) -> VideoSummary? {
        if let queued = items.first(where: { $0.id != current }) { return queued }
        if let listed = nextInList(after: current), listed.id != current || repeatsList { return listed }
        guard autoplays else { return nil }
        return choose?(related) ?? related.first { $0.id != current }
    }

    /// What starts by itself when `current` ends: what's next, but with Autoplay off only what was asked
    /// for (something queued, or a playlist played as a whole).
    func follows(after current: String, related: [VideoSummary], choose: (([VideoSummary]) -> VideoSummary?)? = nil) -> VideoSummary? {
        guard let next = next(after: current, related: related, choose: choose), playsOn || contains(next.id) else { return nil }
        return next
    }

    /// A video is being opened (before its stream is fetched, while the page it was opened from is
    /// still the one on screen). Queued on top of the list (Play Next): the list keeps its place and
    /// carries on from there afterwards. Part of the playlist being played: the list moves to it.
    /// Opened from a playlist's page: that playlist plays on from here. Anything else means the list
    /// is no longer what's playing.
    ///
    /// `asPlayed`: opened from where it's listed as played before. It plays in the playlist it was last
    /// played in (`playable` gives that as it is now), or by itself, whatever is playing: as it's said to there.
    func opening(_ id: String, asPlayed: Bool = false, playable: ((String) -> (name: String, videos: [VideoSummary]))? = nil) {
        defer {
            if let list, isInList(id) { played.played(id, in: list) } else { played.forget([id]) }
        }
        let before = (list, listCursor)
        // (Only for the next video opened: another one opened instead forgets it.)
        let alone = opensAlone == id, asPlayed = asPlayed || opensAsPlayed == id
        opensAlone = nil
        opensAsPlayed = nil
        if !alone, asPlayed, !(contains(id) && list != nil) {
            let kept = played.list(for: id)
            if let kept, list?.playlistId == kept.playlistId, isInList(id) {
                // Playing already: the list moves to it, in the order it's in.
            } else if let kept {
                let videos = Self.distinct(kept.videos ?? playable?(kept.playlistId).videos ?? [])
                list = videos.contains { $0.id == id } ? PlayingList(playlistId: kept.playlistId, name: kept.name, videos: videos) : nil
            } else {
                list = nil
            }
            listCursor = list == nil ? nil : id
            listCursorIndex = list?.videos.firstIndex { $0.id == id } ?? 0
            if before.0 != list || before.1 != listCursor { revision += 1 }
            return
        }
        if alone {
            list = nil
            listCursor = nil
            listCursorIndex = 0
            if before.0 != nil || before.1 != nil { revision += 1 }
            return
        }
        if contains(id), list != nil {
            // Queued: nothing about the list changes.
        } else if let list, let index = list.videos.firstIndex(where: { $0.id == id }) {
            listCursor = id
            listCursorIndex = index
        } else if let opened = browsedList(holding: id) {
            list = opened
            listCursor = id
            listCursorIndex = opened.videos.firstIndex { $0.id == id } ?? 0
        } else if !contains(id) {
            list = nil
            listCursor = nil
            listCursorIndex = 0
        }
        // Only a real change is announced (views animate, and the phone taps, on `revision`).
        if before.0 != list || before.1 != listCursor { revision += 1 }
    }

    // MARK: Up Next as arranged

    /// Up Next is the queue Autoplay works through. When Autoplay moves on, the rest of the list
    /// comes along to the next video (ahead of what that video brings), and it can be arranged:
    /// videos taken out, or put in another order. Kept for the video it belongs to.
    private var upNextOwner: String?
    private var upNextHead: [VideoSummary] = []
    private var upNextRemoved: Set<String> = []
    /// Most carried from one video to the next, so a long run doesn't drag old picks along forever.
    private static let carriedLimit = 30

    /// Up Next for `playing`: as arranged, then the rest of `lineup` (what this video brings).
    func upNext(for playing: String, lineup: [VideoSummary]) -> [VideoSummary] {
        let mine = upNextOwner == playing
        let removed = mine ? upNextRemoved : []
        var seen: Set<String> = [playing]
        return ((mine ? upNextHead : []) + lineup).filter { !removed.contains($0.id) && seen.insert($0.id).inserted }
    }

    /// How many videos came along to `playing` from the one before it.
    func carried(for playing: String) -> Int { upNextOwner == playing ? upNextHead.count : 0 }

    /// Up Next as it was before the last removal, for Undo (a few seconds, and only for this video).
    private(set) var canUndoUpNext = false
    @ObservationIgnored private var undoUpNext: (owner: String?, head: [VideoSummary], removed: Set<String>)?
    @ObservationIgnored private var undoEnds: Task<Void, Never>?

    private func rememberUpNext() {
        undoUpNext = (upNextOwner, upNextHead, upNextRemoved)
        canUndoUpNext = true
        undoEnds?.cancel()
        undoEnds = Task {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { forgetUndo() }
        }
    }

    private func forgetUndo() {
        undoEnds?.cancel()
        undoUpNext = nil
        if canUndoUpNext { canUndoUpNext = false }
    }

    func undoUpNextChange() {
        guard let before = undoUpNext else { return }
        (upNextOwner, upNextHead, upNextRemoved) = before
        forgetUndo()
        revision += 1
    }

    /// Takes everything out of Up Next.
    func clearUpNext(playing: String, shown: [VideoSummary]) {
        rememberUpNext()
        arranging(playing)
        upNextRemoved.formUnion(shown.map(\.id))
        upNextHead = []
        revision += 1
    }

    private func arranging(_ playing: String) {
        guard upNextOwner != playing else { return }
        upNextOwner = playing
        upNextHead = []
        upNextRemoved = []
    }

    /// Takes a video out of Up Next (`shown` is the list as it is now).
    func removeFromUpNext(_ id: String, playing: String, shown: [VideoSummary]) {
        rememberUpNext()
        arranging(playing)
        upNextRemoved.insert(id)
        upNextHead = shown.filter { $0.id != id }
        revision += 1
    }

    /// Moves a video to `index` in Up Next.
    func moveInUpNext(_ id: String, to index: Int, playing: String, shown: [VideoSummary]) {
        guard let from = shown.firstIndex(where: { $0.id == id }) else { return }
        arranging(playing)
        var videos = shown
        let video = videos.remove(at: from)
        videos.insert(video, at: min(max(index, 0), videos.count))
        upNextHead = videos
        revision += 1
    }

    /// Drops a video of Up Next on another: it goes just before that one, where the line shows.
    func dropInUpNext(_ id: String, on target: String, playing: String, shown: [VideoSummary]) {
        guard id != target, let from = shown.firstIndex(where: { $0.id == id }), let index = shown.firstIndex(where: { $0.id == target }) else { return }
        // (Taken out from above it first, that one is a place higher.)
        moveInUpNext(id, to: from < index ? index - 1 : index, playing: playing, shown: shown)
    }

    /// Autoplay (or its Next) is moving from `playing` to `next`: the rest of Up Next comes along.
    func carryUpNext(from playing: String, to next: String, shown: [VideoSummary]) {
        forgetUndo()
        upNextOwner = next
        upNextHead = Array(shown.filter { $0.id != next && $0.id != playing }.prefix(Self.carriedLimit))
        upNextRemoved = []
        revision += 1
    }

    /// A video has started: it comes off the queue.
    func started(_ id: String) {
        guard contains(id) else { return }
        items.removeAll { $0.id == id }
        revision += 1
    }
}
