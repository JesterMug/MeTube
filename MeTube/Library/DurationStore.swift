import Foundation

/// Video lengths for cards that arrive without one (the subscription feed comes from RSS, which has none).
/// Fetched as cards come to rest on screen, two at a time, and cached on disk so each video is looked
/// up once.
///
/// Each lookup is a full request to YouTube, read by the engine, so it's the most expensive thing a
/// card does. Hence: a card flung past asks for nothing (see `VideoThumbnail`), a video with no length
/// to give (a live stream, a premiere) isn't asked about again for a day, and an answer redraws only
/// the card it's for.
@MainActor
final class DurationStore {
    static let shared = DurationStore()

    /// One video's length, observed by its own card alone.
    @Observable final class Entry {
        fileprivate(set) var seconds: Int?
    }

    private var entries: [String: Entry] = [:]
    private var seconds: [String: Int] = [:]
    /// Asked and given no length: when. Kept for this run of the app.
    private var misses: [String: Date] = [:]
    private var inFlight: Set<String> = []
    private var queue: [String] = []
    private var running = 0
    /// The channel each video waiting is from.
    private var channels: [String: String] = [:]
    /// Channels whose newest videos were asked for: when, and the ones on their way.
    private var listed: [String: Date] = [:]
    private var listings: [String: Task<Void, Never>] = [:]
    private var saveTask: Task<Void, Never>?
    private let file = URL.cachesDirectory.appending(path: "MeTube/durations.json")

    private init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: Int].self, from: data) {
            seconds = saved
        }
    }

    private func entry(_ videoId: String) -> Entry {
        if let entry = entries[videoId] { return entry }
        let entry = Entry()
        entry.seconds = seconds[videoId]
        entries[videoId] = entry
        return entry
    }

    func text(for videoId: String) -> String? { entry(videoId).seconds.map(formatDuration) }

    /// A length already looked up, if there is one (no request is made).
    func seconds(for videoId: String) -> Int? { seconds[videoId] }

    /// A length found elsewhere (`PlaylistLengths`): cards showing the video get it too.
    func learned(_ videoId: String, seconds value: Int) {
        guard seconds[videoId] != value else { return }
        seconds[videoId] = value
        entries[videoId]?.seconds = value
        scheduleSave()
    }

    /// `channelId`: whose video it is. Its channel's list has the lengths of all its newest videos at once.
    func request(_ videoId: String, channelId: String? = nil) {
        guard seconds[videoId] == nil, !inFlight.contains(videoId) else { return }
        if let missed = misses[videoId], Date.now.timeIntervalSince(missed) < 86_400 { return }
        inFlight.insert(videoId)
        channels[videoId] = channelId
        queue.append(videoId)
        pump()
    }

    /// Cards that scrolled away before their turn don't need a lookup any more.
    func cancel(_ videoId: String) {
        guard let index = queue.firstIndex(of: videoId) else { return }
        queue.remove(at: index)
        channels[videoId] = nil
        inFlight.remove(videoId)
    }

    private func pump() {
        while running < 2, !queue.isEmpty {
            // Newest request first: what's on screen now, not what was passed on the way here.
            let id = queue.removeLast(), channel = channels.removeValue(forKey: id)
            // (Come with another of its channel's meanwhile.)
            guard seconds[id] == nil else { inFlight.remove(id); continue }
            running += 1
            Task {
                if let channel { await list(channel) }
                guard seconds[id] == nil else {
                    running -= 1
                    inFlight.remove(id)
                    return pump()
                }
                // An answer of "no length" is remembered; no answer at all (offline, a timeout) isn't,
                // or one dropped connection would leave every card that asked blank for a day.
                let answer = try? await YouTubeEngine.shared.quietly({ try await $0.duration(id) })
                running -= 1
                inFlight.remove(id)
                if let value = answer ?? nil, value > 0 {
                    seconds[id] = value
                    entries[id]?.seconds = value
                    scheduleSave()
                } else if answer != nil {
                    misses[id] = .now
                }
                pump()
            }
        }
    }

    /// The lengths of a channel's newest videos, asked for once in half an hour. Two of its videos asking at
    /// once share the answer.
    private func list(_ channelId: String) async {
        if let underWay = listings[channelId] { return await underWay.value }
        if let last = listed[channelId], Date.now.timeIntervalSince(last) < 1800 { return }
        let task = Task {
            do {
                for (id, length) in try await YouTubeEngine.shared.lengths(ofChannel: channelId) { learned(id, seconds: length) }
                listed[channelId] = .now
            } catch {
                // (No such list, or none to be had just now. With no connection it's asked for again.)
                if Connection.isUp { listed[channelId] = .now }
            }
        }
        listings[channelId] = task
        await task.value
        listings[channelId] = nil
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            let known = seconds, file = file
            await Task.detached(priority: .utility) {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? JSONEncoder().encode(known).write(to: file, options: .atomic)
            }.value
        }
    }
}
