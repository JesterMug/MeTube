import Foundation

/// Audio Only, chosen for a song, carries on to the music that follows it: the next by Autoplay, one
/// picked from Up Next, the queue or the playlist being played. Anything else plays with its picture,
/// and the music after that is sound alone again. A quality picked, or a video opened from
/// anywhere else, ends it.
@MainActor
final class AudioOnlyCarry {
    static let shared = AudioOnlyCarry()

    /// The video it has reached.
    private(set) var current: String?
    /// What has been offered after each video lately, and which of it is a song's radio.
    private var offered: [String: Set<String>] = [:]
    private var order: [String] = []
    private var chain: Set<String> = []
    private var songs: Set<String> = []

    /// A song asked for by name (Siri's "play …" for music): it opens as sound alone, and the music
    /// after it carries on that way.
    private(set) var asked: (id: String, at: Date)?

    /// For a few seconds only: a request that never reached a watch page (the video was already open,
    /// another request came first) must not turn that video into sound alone the next time it's opened.
    func ask(for id: String) { asked = (id, .now) }

    func began(_ id: String) {
        guard current != id else { return }
        current = id
        chain = []
    }

    func ended(_ id: String) {
        if current == id { current = nil }
    }

    func offers(_ videos: [VideoSummary], after id: String, songs areSongs: Bool) {
        let ids = Set(videos.map(\.id))
        offered[id, default: []].formUnion(ids)
        if areSongs { songs.formUnion(ids) }
        order.removeAll { $0 == id }
        order.append(id)
        while order.count > 4 { offered[order.removeFirst()] = nil }
    }

    /// A video is being opened (before the queue hears of it): whether it carries on to this one.
    func opening(_ id: String) -> Bool {
        // Whatever opens next settles it, asked for or not.
        let wanted = asked
        asked = nil
        if let wanted, wanted.id == id, Date.now.timeIntervalSince(wanted.at) < 10 {
            current = id
            chain = []
            return true
        }
        guard let from = current else { songs = []; return false }
        guard from != id else { return true }
        chain.formUnion(offered[from] ?? [])
        let queue = PlayQueue.shared
        guard chain.contains(id) || queue.contains(id) || queue.isInList(id) else {
            current = nil
            return false
        }
        current = id
        return true
    }

    /// Listed after one of the last few videos.
    func wasOffered(_ id: String) -> Bool { offered.values.contains { $0.contains(id) } }

    func isFromRadio(_ id: String) -> Bool { songs.contains(id) }
}
