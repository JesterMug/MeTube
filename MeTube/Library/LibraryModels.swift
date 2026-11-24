import Foundation
import SwiftData

/// A channel the user follows. Stored locally; no YouTube account involved.
@Model
final class Subscription {
    @Attribute(.unique) var channelId: String
    var name: String
    var avatarURL: String?
    var subscribedAt: Date

    init(channelId: String, name: String, avatarURL: String? = nil, subscribedAt: Date = .now) {
        self.channelId = channelId
        self.name = name
        self.avatarURL = avatarURL
        self.subscribedAt = subscribedAt
    }
}

/// One entry per watched video: powers History and "resume where you left off".
@Model
final class WatchRecord {
    @Attribute(.unique) var videoId: String
    var title: String
    var author: String?
    var channelId: String?
    var lengthSeconds: Int?
    /// Playback position in seconds.
    var position: Double
    var lastWatched: Date

    init(videoId: String, title: String, author: String?, channelId: String?, lengthSeconds: Int?,
         position: Double = 0, lastWatched: Date = .now) {
        self.videoId = videoId
        self.title = title
        self.author = author
        self.channelId = channelId
        self.lengthSeconds = lengthSeconds
        self.position = position
        self.lastWatched = lastWatched
    }

    /// 0...1, or nil when the length is unknown.
    var progress: Double? {
        guard let length = lengthSeconds, length > 0 else { return nil }
        return min(max(position / Double(length), 0), 1)
    }

    var summary: VideoSummary {
        VideoSummary(id: videoId, title: title, author: author, channelId: channelId,
                     duration: lengthSeconds.map(formatDuration), thumbnail: thumbnailURL(for: videoId),
                     views: nil, published: nil, publishedDate: nil)
    }
}

enum LibraryStore {
    static func makeContainer() -> ModelContainer {
        #if os(tvOS)
        // tvOS only allows caches for local storage; iCloud sync (planned) makes this durable.
        let base = URL.cachesDirectory
        #else
        let base = URL.applicationSupportDirectory
        #endif
        let directory = base.appending(path: "MeTube", directoryHint: .isDirectory)
        #if os(macOS)
        // One-time move from the app's earlier name.
        let legacy = base.appending(path: "NativeTube", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: directory.path), FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.moveItem(at: legacy, to: directory)
        }
        #endif
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = ModelConfiguration(url: directory.appending(path: "Library.store"))
        do {
            return try ModelContainer(for: Subscription.self, WatchRecord.self, configurations: configuration)
        } catch {
            fatalError("Could not open the library store: \(error)")
        }
    }
}

extension ModelContext {
    func subscription(for channelId: String) -> Subscription? {
        try? fetch(FetchDescriptor<Subscription>(predicate: #Predicate { $0.channelId == channelId })).first
    }

    func watchRecord(for videoId: String) -> WatchRecord? {
        try? fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.videoId == videoId })).first
    }

    func toggleSubscription(channelId: String, name: String, avatarURL: String?) {
        if let existing = subscription(for: channelId) {
            delete(existing)
        } else {
            insert(Subscription(channelId: channelId, name: name, avatarURL: avatarURL))
        }
        try? save()
    }
}

// MARK: Formatting helpers shared across views

func thumbnailURL(for videoId: String) -> String { "https://i.ytimg.com/vi/\(videoId)/mqdefault.jpg" }

func formatDuration(_ seconds: Int) -> String {
    let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

func relativeDate(_ date: Date) -> String {
    if abs(date.timeIntervalSinceNow) < 60 { return "just now" }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    return formatter.localizedString(for: date, relativeTo: .now)
}
