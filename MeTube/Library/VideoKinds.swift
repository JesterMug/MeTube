import Foundation
import SwiftData

/// Asks YouTube what each watched video is (its category, and whether it's a podcast episode) and
/// records the answer in the watch log, so Recap knows a song from a video without guessing from the
/// title. A video watched in KoTube is answered for free: the watch page already carries it. Anything
/// logged before that (older viewings, imported history) is caught up here, a few at a time, newest
/// first. The answer syncs with the log, so each video is asked about once, by one device.
@MainActor
enum VideoKinds {
    /// How often YouTube has given no answer for a video. After a few tries it's taken as gone
    /// (deleted, private) and not asked about again from this device; one miss can just be YouTube
    /// not answering for a moment.
    private static let unansweredKey = "videoKinds.misses"
    private static let triesBeforeGivingUp = 3
    /// "Me at the zoo", the first video on YouTube: if there's no answer for this one, YouTube isn't answering.
    private static let knownVideo = "jNQXAC9IVRw"
    private static var learned: [String: String] = [:]

    /// The watch page's answer, kept for the sitting's log entry (written once it's a real watch).
    static func remember(_ kind: VideoKind, for videoId: String) {
        if let tag = WatchKind.tag(for: kind) { learned[videoId] = tag }
    }

    static func tag(for videoId: String) -> String? { learned[videoId] }

    /// A catch-up under way: a second caller waits for it rather than being told there's nothing to do.
    private static var running: Task<Bool, Never>?

    /// The catch-up at launch, at most once a day: each video asked about is a request to YouTube, and
    /// the Recap page catches up by itself whenever it's opened. Not while something is playing.
    static func dailyCatchUp() async {
        let key = "videoKinds.lastCatchUp"
        guard Date.now.timeIntervalSince1970 - UserDefaults.standard.double(forKey: key) > 86_400,
              PlaybackSession.current?.isPlaying != true else { return }
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: key)
        await catchUp()
    }

    /// Asks about up to `limit` logged videos that have no answer yet. Returns whether that got
    /// anywhere (answers recorded, or videos given up on), so a caller can go again and Recap can
    /// refresh. Quietly does nothing offline.
    @discardableResult
    static func catchUp(limit: Int = 60) async -> Bool {
        guard WatchLog.isEnabled else { return false }
        if let running { return await running.value }
        let task = Task { await pass(limit: limit) }
        running = task
        let progressed = await task.value
        running = nil
        return progressed
    }

    private static func pass(limit: Int) async -> Bool {
        let maintenance = await LibraryMaintenance.background()
        var misses = UserDefaults.standard.dictionary(forKey: unansweredKey) as? [String: Int] ?? [:]
        let ids = await maintenance.videosWithoutKind(limit: limit, skipping: [])
        guard !ids.isEmpty else { return false }

        let (answered, silent) = await ask(ids)
        // Nothing answered at all usually means no connection (or YouTube isn't answering just now),
        // not that every video is gone: unless YouTube does answer for a video known to exist, leave
        // them all to be asked again.
        if answered.isEmpty, await ask([knownVideo]).tags.isEmpty { return false }
        var tags = answered
        for id in silent {
            misses[id, default: 0] += 1
            // No answer after a few tries: taken as gone (deleted, private). Recorded on the log as
            // "asked, no category", which syncs, so no device asks about it again and it stops
            // standing in the way of the videos behind it.
            if misses[id, default: 0] >= triesBeforeGivingUp {
                tags[id] = WatchKind.categoryPrefix
                misses[id] = nil
            }
        }
        for id in answered.keys { misses[id] = nil }
        UserDefaults.standard.set(misses, forKey: unansweredKey)
        guard !tags.isEmpty else { return !silent.isEmpty }
        await maintenance.setKinds(tags)
        Log.library.info("video kinds: \(answered.count) answered, \(silent.count) not")
        return true
    }

    /// Asks YouTube about each video: the answers as the log records them, and the videos it had
    /// no answer for. Unhurried: two at a time with a breath between, like someone browsing.
    nonisolated static func ask(_ ids: [String]) async -> (tags: [String: String], silent: [String]) {
        var tags: [String: String] = [:]
        var silent: [String] = []
        await withTaskGroup(of: (String, String?).self) { group in
            var next = 0
            func ask() {
                guard next < ids.count else { return }
                let id = ids[next]
                next += 1
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(150))
                    let kind = try? await YouTubeEngine.shared.videoKind(id)
                    return (id, kind.flatMap(WatchKind.tag(for:)))
                }
            }
            ask()
            ask()
            for await (id, tag) in group {
                if let tag { tags[id] = tag } else { silent.append(id) }
                if Task.isCancelled { group.cancelAll() } else { ask() }
            }
        }
        return (tags, silent)
    }
}

extension LibraryMaintenance {
    /// Logged videos nobody has asked YouTube about, most recently watched first.
    func videosWithoutKind(limit: Int, skipping: Set<String>) -> [String] {
        var descriptor = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.kind == nil },
                                                       sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        descriptor.fetchLimit = 4000
        descriptor.propertiesToFetch = [\.videoId]
        var seen = skipping, ids: [String] = []
        for session in (try? modelContext.fetch(descriptor)) ?? [] where !session.videoId.isEmpty && seen.insert(session.videoId).inserted {
            ids.append(session.videoId)
            if ids.count == limit { break }
        }
        return ids
    }

    /// Which of these videos are music, by the same rules as Recap (YouTube's own label where it's
    /// known, else the title and channel).
    func musicVideos(among ids: [String], profile: String) -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let sessions = (try? modelContext.fetch(FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile && ids.contains($0.videoId) }))) ?? []
        let viewings = sessions.map(\.viewing)
        let classifier = WatchKind.Classifier(viewings: viewings)
        return Set(viewings.filter { classifier.kind(of: $0) == WatchKind.music }.map(\.videoId))
    }

    /// Records what was learned on every viewing of those videos that has no kind yet (in every
    /// profile: it's a fact about the video).
    func setKinds(_ tags: [String: String]) {
        let ids = Array(tags.keys)
        let sessions = (try? modelContext.fetch(FetchDescriptor<WatchSession>(predicate: #Predicate { $0.kind == nil && ids.contains($0.videoId) }))) ?? []
        for session in sessions { session.kind = tags[session.videoId] }
        if modelContext.hasChanges { try? modelContext.save() }
    }
}
