import Foundation
import SwiftData

/// Lengths for saved videos that arrived without one. A Google Takeout import gives a playlist's videos
/// as IDs alone, so a playlist made that way has nothing to add up ("60 videos" and no "· 4 hr").
///
/// Filled in while the Library page is up, many in one question to YouTube (see `VideoLookup`), and each video is
/// asked about once. What's learned is saved on the video, so it syncs and is never looked up again.
@MainActor
enum PlaylistLengths {
    /// One batch at a time for each page asking ("" stands for the Library page's scope).
    private static var running: [String: Task<Bool, Never>] = [:]
    private nonisolated static let missesKey = "playlistLengths.noLength"
    /// A video with no length to give (deleted, private, a live stream) is left alone for a week.
    private static let retryAfter: TimeInterval = 7 * 86_400

    /// Videos asked about and found to have no length (deleted, private, live): not counted as
    /// "still to come" in a playlist's total.
    nonisolated static func withoutLength() -> Set<String> {
        Set((UserDefaults.standard.dictionary(forKey: missesKey) ?? [:]).keys)
    }

    /// One batch. True when it filled something in and there may be more.
    ///
    /// `playlist` nil: your own playlists (the Library page shows their totals). Watch Later and Liked
    /// can run to a thousand videos and show no total there, so they're filled only from their own
    /// page, by naming them here. Leaving the page (the caller's task cancelled) stops the batch.
    static func catchUp(profile: String, playlist: String? = nil, limit: Int = 100) async -> Bool {
        let scope = playlist ?? ""
        let task = running[scope] ?? Task { await pass(profile: profile, playlist: playlist, limit: limit) }
        running[scope] = task
        let progressed = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if running[scope] == task { running[scope] = nil }
        return progressed && !Task.isCancelled
    }

    private static func pass(profile: String, playlist: String?, limit: Int) async -> Bool {
        let maintenance = await LibraryMaintenance.background()
        let now = Date.now.timeIntervalSince1970
        let ids = await maintenance.savedVideosWithoutLength(profile: profile, playlist: playlist, limit: limit, skipping: withoutLength())
        guard !ids.isEmpty, !Task.isCancelled else { return false }

        // What a card already looked up costs nothing.
        var lengths: [String: Int] = [:]
        var unknown: [String] = []
        for id in ids {
            if let known = DurationStore.shared.seconds(for: id) { lengths[id] = known } else { unknown.append(id) }
        }
        var lengthless: [String] = []
        // An answer of "no length" is remembered. No answer at all (offline, an error) is nothing against the videos.
        var isAnswered = unknown.isEmpty
        for part in stride(from: 0, to: unknown.count, by: VideoLookup.most).map({ Array(unknown[$0..<min($0 + VideoLookup.most, unknown.count)]) }) {
            guard !Task.isCancelled, let answer = try? await YouTubeEngine.shared.several(part) else { break }
            isAnswered = true
            VideoLookup.learn(answer, of: part)
            let answered = Set(answer.videos.map(\.id)).union(answer.gone)
            for id in part where answered.contains(id) {
                if let seconds = DurationStore.shared.seconds(for: id) { lengths[id] = seconds } else { lengthless.append(id) }
            }
        }
        guard !Task.isCancelled else {
            // Keep what did arrive before the page was left.
            if !lengths.isEmpty { await maintenance.setLengths(lengths, profile: profile) }
            return false
        }
        if !lengthless.isEmpty {
            // Read afresh: another page's batch may have added its own meanwhile.
            var misses = (UserDefaults.standard.dictionary(forKey: missesKey) as? [String: Double] ?? [:]).filter { now - $0.value < retryAfter }
            for id in lengthless { misses[id] = now }
            UserDefaults.standard.set(misses, forKey: missesKey)
        }
        if !lengths.isEmpty { await maintenance.setLengths(lengths, profile: profile) }
        return isAnswered && !(lengths.isEmpty && lengthless.isEmpty)
    }
}

extension LibraryMaintenance {
    /// Saved videos with no length yet: in the named playlist, or (nil) in your own playlists,
    /// smallest first, so a short one's total is soon whole.
    func savedVideosWithoutLength(profile: String, playlist: String?, limit: Int, skipping: Set<String>) -> [String] {
        var descriptor: FetchDescriptor<PlaylistItem>
        if let playlist {
            descriptor = FetchDescriptor(predicate: #Predicate { $0.profileId == profile && $0.playlistId == playlist && $0.lengthSeconds == nil })
        } else {
            let later = Playlist.watchLaterId, liked = Playlist.likedId
            descriptor = FetchDescriptor(predicate: #Predicate {
                $0.profileId == profile && $0.lengthSeconds == nil && $0.playlistId != later && $0.playlistId != liked
            })
        }
        descriptor.propertiesToFetch = [\.videoId, \.playlistId]
        let items = (try? modelContext.fetch(descriptor)) ?? []
        let sizes = Dictionary(grouping: items, by: \.playlistId).mapValues(\.count)
        var seen = skipping
        var ids: [String] = []
        for item in items.sorted(by: { (sizes[$0.playlistId] ?? 0, $0.playlistId) < (sizes[$1.playlistId] ?? 0, $1.playlistId) })
        where seen.insert(item.videoId).inserted {
            ids.append(item.videoId)
            if ids.count == limit { break }
        }
        return ids
    }

    /// One save for the batch: every copy of each video (it may be in several playlists) gets its length.
    func setLengths(_ lengths: [String: Int], profile: String) {
        let ids = Array(lengths.keys)
        let items = (try? modelContext.fetch(FetchDescriptor<PlaylistItem>(
            predicate: #Predicate { $0.profileId == profile && $0.lengthSeconds == nil && ids.contains($0.videoId) }))) ?? []
        for item in items { item.lengthSeconds = lengths[item.videoId] }
        keepChanges()
    }
}
