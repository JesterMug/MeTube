import Foundation

/// Video lengths for cards that arrive without one (the subscription feed comes from RSS, which has none).
/// Asked for as cards come to rest on screen, many at a time (see `VideoLookup`), and kept on disk so each video is
/// looked up once.
///
/// A card flung past asks for nothing (see `VideoThumbnail`), a video with no length to give (a live stream, a
/// premiere) isn't asked about again for a day, and an answer redraws only the card it's for.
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

    /// Known, or known to have none.
    func isKnown(_ videoId: String) -> Bool {
        seconds[videoId] != nil || misses[videoId].map { Date.now.timeIntervalSince($0) < 86_400 } ?? false
    }

    /// A length found (by `VideoLookup`, or a playlist's): cards showing the video get it.
    func learned(_ videoId: String, seconds value: Int) {
        guard seconds[videoId] != value else { return }
        seconds[videoId] = value
        entries[videoId]?.seconds = value
        scheduleSave()
    }

    /// Asked about, and it has none to give.
    func hasNone(_ videoId: String) { misses[videoId] = .now }

    func request(_ videoId: String) {
        if !isKnown(videoId) { VideoLookup.shared.want(videoId) }
    }

    /// Cards that scrolled away before their turn don't need a lookup any more.
    func cancel(_ videoId: String) { VideoLookup.shared.drop(videoId) }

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
