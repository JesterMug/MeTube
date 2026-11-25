import Foundation
import Observation
import SwiftData
#if canImport(WidgetKit) && !os(tvOS)
import WidgetKit
#endif

/// Requests from outside the window — widgets, `kotube://` links, Siri and Shortcuts — waiting for the
/// root view to act on them. Set from anywhere on the main actor; the root view picks up each one once.
@MainActor @Observable
final class DeepLinkRouter {
    static let shared = DeepLinkRouter()

    private(set) var pending: DeepLink?
    /// Bumped with every request, so the same link twice in a row still opens.
    private(set) var serial = 0

    func open(_ link: DeepLink) {
        pending = link
        serial += 1
    }

    /// The root view has handled it.
    func take() -> DeepLink? {
        defer { pending = nil }
        return pending
    }
}

extension ModelContext {
    /// Started but not finished, most recent first (as on Home).
    func inProgressRecords(limit: Int) -> [WatchRecord] {
        var descriptor = FetchDescriptor<WatchRecord>(predicate: WatchRecord.inProfile,
                                                      sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        descriptor.fetchLimit = 60
        let records = (try? fetch(descriptor)) ?? []
        return Array(records.lazy.filter { ($0.progress ?? 0) > 0.03 && ($0.progress ?? 0) < 0.92 }.prefix(limit))
    }

    /// What's known about a video from history or a playlist, for opening it from just an ID.
    func knownSummary(for videoId: String) -> VideoSummary? {
        let profile = Profiles.currentId
        var history = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.videoId == videoId && $0.profileId == profile })
        history.fetchLimit = 1
        if let record = try? fetch(history).first { return record.summary }
        var listed = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.videoId == videoId && $0.profileId == profile })
        listed.fetchLimit = 1
        return (try? fetch(listed).first)?.summary
    }
}

#if !os(tvOS)
/// Keeps the widgets' copy of Continue Watching and Watch Later current. Called after the library
/// saves (debounced by the caller); only reloads widgets when what they show actually changed.
@MainActor
enum WidgetShelfWriter {
    static func update(from context: ModelContext) {
        func video(_ summary: VideoSummary, progress: Double?) -> WidgetShelf.Video {
            // Rounded, so the position saved every few seconds while playing doesn't reload widgets each time.
            WidgetShelf.Video(id: summary.id, title: summary.displayTitle, author: summary.author,
                              progress: progress.map { ($0 * 50).rounded() / 50 }, duration: summary.duration)
        }
        // Runs after saves (every 15 s while playing): only the four newest and a count, never the
        // whole list.
        let later = Playlist.watchLaterId, profile = Profiles.currentId
        let inWatchLater = #Predicate<PlaylistItem> { $0.playlistId == later && $0.profileId == profile }
        var newest = FetchDescriptor<PlaylistItem>(predicate: inWatchLater, sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        newest.fetchLimit = 4
        let shelf = WidgetShelf(
            continueWatching: context.inProgressRecords(limit: 4).map { video($0.summary, progress: $0.progress) },
            watchLater: ((try? context.fetch(newest)) ?? []).map { video($0.summary, progress: nil) },
            watchLaterCount: (try? context.fetchCount(FetchDescriptor<PlaylistItem>(predicate: inWatchLater))) ?? 0)
        let previous = WidgetShelf.load()
        guard shelf.save() else { return }
        if previous?.continueWatching != shelf.continueWatching {
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetShelf.Kind.continueWatching)
        }
        if previous?.watchLater != shelf.watchLater || previous?.watchLaterCount != shelf.watchLaterCount {
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetShelf.Kind.watchLater)
        }
    }
}
#endif
