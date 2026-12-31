import Foundation
import Observation
import os

/// Which videos are Shorts. A Short is a glance, not a sitting: it stays in History, but it's never
/// offered to carry on with (Continue Watching, Siri, widgets, the Top Shelf), never counted in
/// Recap, and never taken as a sign of what you like.
///
/// Known from where it was found (a Shorts shelf or link), from the video itself as it plays (upright
/// and three minutes or less), and from the watch log, where a Short's viewings are marked
/// (`WatchKind.short`) and that mark syncs (read at launch and after iCloud brings changes). Older
/// viewings, and short videos part-way through, are checked with YouTube (see `VideoKinds`). Kept on
/// the device too, so Home knows them in its first frame.
enum ShortVideos {
    /// The longest a Short can be.
    static let longest = 180
    private static let knownKey = "shorts.known"
    private static let known = OSAllocatedUnfairLock(initialState: Set(UserDefaults.standard.stringArray(forKey: knownKey) ?? []))

    nonisolated static func contains(_ videoId: String) -> Bool { known.withLock { $0.contains(videoId) } }

    /// Whether a video is a Short by its shape and length: upright, and three minutes or less.
    nonisolated static func fits(width: Int?, height: Int?, length: Int?) -> Bool {
        guard let width, let height, width > 0, height > width, let length, length > 0 else { return false }
        return length <= longest
    }

    /// Records videos found to be Shorts. Anything showing Continue Watching updates (see `Changes`).
    nonisolated static func note(_ videoIds: some Sequence<String>) {
        let fresh = Array(videoIds.filter { !$0.isEmpty })
        guard !fresh.isEmpty else { return }
        let added = known.withLock { set in
            let before = set.count
            set.formUnion(fresh)
            return set.count != before
        }
        guard added else { return }
        // Saved with the lock let go of. Saving a setting draws the pages that follow one again before it returns, and
        // they ask `contains`: asked for a second time by the thread that holds it, the lock stops the app. (On the main
        // thread, one after another and as things are then, so two at once can't save in the wrong order.)
        Task { @MainActor in
            UserDefaults.standard.set(Array(known.withLock { $0 }), forKey: knownKey)
            Changes.shared.serial += 1
        }
    }

    /// Changes whenever a video is newly known to be a Short: read by views that leave them out, so
    /// they update when one is found.
    @MainActor @Observable
    final class Changes {
        static let shared = Changes()
        fileprivate(set) var serial = 0
    }
}

extension WatchRecord {
    var isShort: Bool { ShortVideos.contains(videoId) }
    /// Started, not finished, and not a Short: what Continue Watching and Siri offer to carry on with.
    var isResumable: Bool { isInProgress && !isShort }
    /// Played here, then put back to its start: taken out of the row it was in by hand. (One brought in from
    /// YouTube's history has no place either, but its length isn't known.)
    var isTakenOut: Bool { position == 0 && lengthSeconds != nil }
}

extension WatchSession {
    /// A Short's viewing: kept for History, left out of Recap and taste.
    var isShort: Bool { kind == WatchKind.short || ShortVideos.contains(videoId) }
}

extension LibraryMaintenance {
    /// The viewings that count (one of each sitting, Shorts left out): what Recap, watch time and
    /// taste are made from.
    nonisolated static func counted(_ sessions: [WatchSession]) -> [WatchSession] {
        unique(sessions).filter { !$0.isShort }
    }
}
