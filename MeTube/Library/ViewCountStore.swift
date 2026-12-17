import Foundation
import Observation

/// View counts for videos in History, which keeps none (its records sync through iCloud without
/// them). Learnt for free when a video's page loads; otherwise looked up as a History row comes to
/// rest on screen, two at a time, with the same light request feed cards use for lengths. Kept on
/// this device, and asked again after a week (counts keep growing, but not by much in a week).
@MainActor @Observable
final class ViewCountStore {
    static let shared = ViewCountStore()

    /// One video's count, observed by its own row alone (an answer redraws only that row).
    @Observable final class Entry {
        fileprivate(set) var views: Int?
    }

    private struct Saved: Codable {
        let views: Int
        let at: Date
    }

    @ObservationIgnored private var entries: [String: Entry] = [:]
    @ObservationIgnored private var saved: [String: Saved] = [:]
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var running = 0
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let file = URL.cachesDirectory.appending(path: "MeTube/view-counts.json")
    private static let freshFor: TimeInterval = 7 * 86_400

    private init() {
        if let data = try? Data(contentsOf: file), let known = try? JSONDecoder().decode([String: Saved].self, from: data) {
            saved = known
        }
    }

    private func entry(_ videoId: String) -> Entry {
        if let entry = entries[videoId] { return entry }
        let entry = Entry()
        entry.views = saved[videoId]?.views
        entries[videoId] = entry
        return entry
    }

    /// "1.2M views", once known.
    func text(for videoId: String) -> String? {
        entry(videoId).views.map { "\(compactViews($0))" }
    }

    /// A count found elsewhere (a video's page loaded): rows showing it get it too.
    func learned(_ videoId: String, views: Int) {
        saved[videoId] = Saved(views: views, at: .now)
        if entry(videoId).views != views { entry(videoId).views = views }
        scheduleSave()
    }

    /// Looked up soon, unless known and fresh.
    func request(_ videoId: String) {
        if let known = saved[videoId], Date.now.timeIntervalSince(known.at) < Self.freshFor { return }
        guard !inFlight.contains(videoId), !queue.contains(videoId) else { return }
        queue.append(videoId)
        pump()
    }

    /// Rows that scrolled away before their turn don't need a lookup any more.
    func cancel(_ videoId: String) {
        queue.removeAll { $0 == videoId }
    }

    private func pump() {
        while running < 2, !queue.isEmpty {
            let id = queue.removeLast()  // the latest to come on screen first
            inFlight.insert(id)
            running += 1
            Task {
                let answer = try? await YouTubeEngine.shared.quietly({ try await $0.lengthAndViews(id) })
                inFlight.remove(id)
                running -= 1
                if let views = answer?.views { learned(id, views: views) }
                if let seconds = answer?.seconds, seconds > 0 { DurationStore.shared.learned(id, seconds: seconds) }
                pump()
            }
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            let snapshot = saved
            let file = file
            await Task.detached(priority: .utility) {
                guard let data = try? JSONEncoder().encode(snapshot) else { return }
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }.value
        }
    }
}
