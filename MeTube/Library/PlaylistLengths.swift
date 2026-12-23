import Foundation
import SwiftData

/// Lengths for saved videos that arrived without one. A Google Takeout import gives a playlist's videos
/// as IDs alone, so a playlist made that way has nothing to add up ("60 videos" and no "· 4 hr").
///
/// Filled in while the Library page is up, a small batch at a time and two lookups at once: each is a
/// full request to YouTube (see `DurationStore`), so it is never done in a rush, and each video is
/// asked about once. What's learned is saved on the video, so it syncs and is never looked up again.
@MainActor
enum PlaylistLengths {
    /// One batch at a time for each page asking ("" stands for the Library page's scope).
    private static var running: [String: Task<Bool, Never>] = [:]
    private nonisolated static let missesKey = "playlistLengths.noLength"
    /// A video with no length to give (deleted, private, a live stream) is left alone for a week.
    private static let retryAfter: TimeInterval = 7 * 86_400
    /// Lookups that failed outright, per video, this run: after a few, it's treated as having no
    /// length (or the same few unreachable videos would be asked about for ever, ahead of the rest).
    private static var failures: [String: Int] = [:]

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
    static func catchUp(profile: String, playlist: String? = nil, limit: Int = 24) async -> Bool {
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
        var failed: [String] = []
        await withTaskGroup(of: (String, Int??).self) { group in
            var next = 0
            func ask() {
                guard next < unknown.count else { return }
                let id = unknown[next]
                next += 1
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return (id, .some(nil)) }
                    return (id, try? await YouTubeEngine.shared.quietly({ try await $0.duration(id) }))
                }
            }
            ask()
            ask()
            for await (id, answer) in group {
                if Task.isCancelled { group.cancelAll(); continue }
                // An answer of "no length" is remembered; no answer at all (offline, an error) is counted.
                if let answer {
                    if let seconds = answer, seconds > 0 { lengths[id] = seconds } else { lengthless.append(id) }
                } else {
                    failed.append(id)
                }
                ask()
            }
        }
        guard !Task.isCancelled else {
            // Keep what did arrive before the page was left.
            for (id, seconds) in lengths { DurationStore.shared.learned(id, seconds: seconds) }
            if !lengths.isEmpty { await maintenance.setLengths(lengths, profile: profile) }
            return false
        }
        // Every lookup failed: offline, or YouTube isn't answering. Nothing is held against the videos.
        let offline = EngineRest.shared.isOn() || !failed.isEmpty && lengths.isEmpty && lengthless.isEmpty
        if !offline {
            for id in failed {
                failures[id, default: 0] += 1
                if failures[id, default: 0] >= 3 { lengthless.append(id); failures[id] = nil }
            }
        }
        if !lengthless.isEmpty {
            // Read afresh: another page's batch may have added its own meanwhile.
            var misses = (UserDefaults.standard.dictionary(forKey: missesKey) as? [String: Double] ?? [:]).filter { now - $0.value < retryAfter }
            for id in lengthless { misses[id] = now }
            UserDefaults.standard.set(misses, forKey: missesKey)
        }
        for (id, seconds) in lengths { DurationStore.shared.learned(id, seconds: seconds) }
        if !lengths.isEmpty { await maintenance.setLengths(lengths, profile: profile) }
        return !offline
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
