import Foundation

/// Video lengths for cards that arrive without one (the subscription feed comes from RSS, which has none).
/// Fetched as cards appear, four at a time, and cached on disk so each video is looked up once.
@MainActor @Observable
final class DurationStore {
    static let shared = DurationStore()

    private(set) var seconds: [String: Int] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var running = 0
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let file = URL.cachesDirectory.appending(path: "MeTube/durations.json")

    private init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: Int].self, from: data) {
            seconds = saved
        }
    }

    func text(for videoId: String) -> String? { seconds[videoId].map(formatDuration) }

    func request(_ videoId: String) {
        guard seconds[videoId] == nil, !inFlight.contains(videoId) else { return }
        inFlight.insert(videoId)
        queue.append(videoId)
        pump()
    }

    /// Cards that scrolled away before their turn don't need a lookup any more.
    func cancel(_ videoId: String) {
        guard let index = queue.firstIndex(of: videoId) else { return }
        queue.remove(at: index)
        inFlight.remove(videoId)
    }

    private func pump() {
        while running < 4, !queue.isEmpty {
            let id = queue.removeFirst()
            running += 1
            Task {
                let value = try? await YouTubeEngine.shared.duration(id)
                running -= 1
                inFlight.remove(id)
                if let value, value > 0 {
                    seconds[id] = value
                    scheduleSave()
                }
                pump()
            }
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(seconds).write(to: file, options: .atomic)
        }
    }
}
