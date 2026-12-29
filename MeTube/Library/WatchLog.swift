import Foundation
import SwiftData

/// One sitting with one video: when it started, how long it was actually watched, and how much
/// sponsor time was skipped. The raw material for the yearly recap (and its monthly versions).
/// History keeps one record per video with the last position; the log keeps every sitting.
///
/// Synced through iCloud with the rest of the library, per profile. `sessionId` is unique (CloudKit
/// can't enforce that, so `LibraryStore.mergeDuplicates` folds copies together); entries estimated
/// from history or an import use IDs built from what they describe, so two devices backfilling the
/// same history end up with one copy.
/// Synced with its personal fields end-to-end encrypted in iCloud (see `Legacy` for the records
/// from before, which are moved into these).
typealias WatchSession = SealedWatchSession

@Model
final class SealedWatchSession: LibraryCopy {
    /// This copy's own ID, the same on every device: picks which of two identical copies stays (see
    /// `LibraryStore.mergeDuplicates`).
    var copyId: String = UUID().uuidString
    var sessionId: String = ""
    var profileId: String = ""
    @Attribute(.allowsCloudEncryption) var videoId: String = ""
    @Attribute(.allowsCloudEncryption) var title: String = ""
    @Attribute(.allowsCloudEncryption) var channelId: String?
    @Attribute(.allowsCloudEncryption) var channelName: String?
    var startedAt: Date = Date.now
    /// Time actually spent watching, in seconds (only while playing: not paused, not buffering).
    var seconds: Double = 0
    /// Sponsor segments skipped during it, in seconds of video.
    var skippedSeconds: Double = 0
    var lengthSeconds: Int?
    /// `app` (measured), or `history` / `takeout` / `freetube` (estimated from what was imported).
    var source: String = WatchSession.measured
    /// What YouTube says it was, once asked (see `VideoKinds`): `music`, `podcast`, or its category
    /// for anything else ("yt:Gaming"). A play from YouTube Music's history is `music` from the start.
    /// Nil until then, and Recap works it out from the title and channel (see `WatchKind`).
    var kind: String?

    static let measured = "app"
    /// Estimated from History when the log began (see `backfillWatchLog`).
    static let fromHistory = "history"

    /// Watched in KoTube: measured as it played, or (from before the log began) a History entry with
    /// progress in it. A History entry without any came from an import (YouTube history says what was
    /// watched, not how far), and imports themselves were watched elsewhere.
    var watchedInKoTube: Bool {
        source == Self.measured || (source == Self.fromHistory && seconds > 0)
    }

    /// The video's length, when it's known (0 means YouTube was asked and gave none: a live stream).
    var knownLength: Int? { Incoming.length(lengthSeconds).flatMap { $0 > 0 ? $0 : nil } }

    /// An imported viewing with no time of its own (Google's history says a video was watched, not
    /// for how long), whose length is known: its time is estimated (see `countedSeconds`).
    var isEstimated: Bool { seconds <= 0 && !watchedInKoTube && knownLength != nil }

    /// The time this viewing counts for in Recap: what was measured, or for an imported viewing
    /// without any, an estimate from the video's length (most of a short one, about half of a long
    /// one, never more than three hours). Without a length it counts as a viewing and no time.
    var countedSeconds: Double {
        guard isEstimated, let length = knownLength else { return Incoming.time(seconds) }
        return min(Double(length) * (length <= 8 * 60 ? 0.85 : 0.55), 3 * 3600).rounded()
    }

    init(sessionId: String = UUID().uuidString, videoId: String, title: String, channelId: String?, channelName: String?,
         startedAt: Date = .now, seconds: Double = 0, lengthSeconds: Int?, source: String = WatchSession.measured) {
        profileId = Profiles.currentId
        self.sessionId = sessionId
        self.videoId = videoId
        self.title = title
        self.channelId = channelId
        self.channelName = channelName
        self.startedAt = startedAt
        self.seconds = seconds
        self.lengthSeconds = lengthSeconds
        self.source = source
    }

    static var inProfile: Predicate<WatchSession> { let id = Profiles.currentId; return #Predicate { $0.profileId == id } }
}

enum WatchLog {
    static let enabledKey = "watchLog.enabled"

    /// Settings › Record Watch Time (on unless turned off).
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// A sitting shorter than this isn't a watch (a mis-tap, a peek at a thumbnail's video).
    static let minimumSeconds: Double = 10

    /// The ID for an entry estimated from an import, so re-importing (or another device) can't double it.
    static func importedId(_ source: String, videoId: String, at date: Date, profile: String) -> String {
        "\(source):\(profile)/\(videoId)/\(Int(date.timeIntervalSince1970))"
    }

    /// Videos taken out of History or Continue Watching while they may still be open in a player. A player
    /// saves its place as it goes and as it closes, which would put the video straight back: it holds off
    /// until more of it has really been watched.
    @MainActor private static var leftAt: [String: Double] = [:]
    private static let unsetPlace = -1.0

    @MainActor static func leave(_ videoIds: [String]) {
        for id in videoIds { leftAt[id] = unsetPlace }
    }

    /// Opened afresh: whatever was held back belongs to a player that's gone.
    @MainActor static func opened(_ videoId: String) { leftAt[videoId] = nil }

    /// Whether a player at `seconds` may save its place for this video. False while it's where it was when
    /// the video was taken out; true (and from then on) once it has moved on by a little.
    @MainActor static func maySave(_ videoId: String, at seconds: Double) -> Bool {
        guard let place = leftAt[videoId] else { return true }
        if place == unsetPlace { leftAt[videoId] = seconds; return false }
        guard abs(seconds - place) >= 20 else { return false }
        leftAt[videoId] = nil
        return true
    }

    /// Marked as watched by hand: counted as seen to its end. The rest of it joins the time watched (with
    /// Record Watch Time on), so History, Recap and what's known of your taste all have it as watched.
    /// Marked twice in a day, it's counted once.
    @MainActor static func markWatched(_ record: WatchRecord, in context: ModelContext, now: Date = .now) {
        leave([record.videoId])
        let length = Double(record.lengthSeconds ?? 0), rest = max(0, length - record.position)
        if length > 0 { record.position = length }
        record.lastWatched = now
        if isEnabled, rest >= minimumSeconds {
            let id = importedId("marked", videoId: record.videoId, at: Calendar.current.startOfDay(for: now), profile: record.profileId)
            var same = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.sessionId == id })
            same.fetchLimit = 1
            if ((try? context.fetchCount(same)) ?? 0) == 0 {
                let session = WatchSession(sessionId: id, videoId: record.videoId, title: record.title, channelId: record.channelId, channelName: record.author,
                                           startedAt: now, seconds: rest.rounded(), lengthSeconds: record.lengthSeconds)
                session.profileId = record.profileId
                session.kind = VideoKinds.tag(for: record.videoId)
                context.insert(session)
            }
        }
        context.saveOrLog()
        // Out of Continue Watching on the other devices at once too.
        NowWatching.shared.note(.init(videoId: record.videoId, profile: record.profileId, title: record.title, author: record.author,
                                      channelId: record.channelId, length: record.lengthSeconds, position: record.position, watchedAt: record.lastWatched))
    }

    /// One video's watching on the days given.
    @MainActor
    static func forget(videoId: String, days: Set<Date>, in context: ModelContext) {
        let profile = Profiles.currentId
        for day in days {
            let end = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            try? context.delete(model: WatchSession.self, where: #Predicate {
                $0.profileId == profile && $0.videoId == videoId && $0.startedAt >= day && $0.startedAt < end
            })
        }
    }

    /// Deletes the log for videos removed from history (or, with nil, all of this profile's).
    @MainActor
    static func forget(videoIds: [String]?, in context: ModelContext) {
        let profile = Profiles.currentId
        if let videoIds {
            try? context.delete(model: WatchSession.self, where: #Predicate { $0.profileId == profile && videoIds.contains($0.videoId) })
        } else {
            try? context.delete(model: WatchSession.self, where: #Predicate { $0.profileId == profile })
        }
    }
}

/// Measures one playback session's real viewing time for the watch log. Fed by the player's periodic
/// tick; writes on the session's own save cadence, so it adds no saves of its own.
@MainActor
final class WatchTimeTracker {
    private let videoId: String
    private let title: String
    private let channelId: String?
    private let channelName: String?
    private let lengthSeconds: Int?
    private let profileId = Profiles.currentId
    private var entry: WatchSession?
    private var watched: Double = 0
    private var skipped: Double = 0
    private var lastTick: ContinuousClock.Instant?
    /// How much had been watched when the entry was last written.
    private var written: Double = 0
    static let writtenEvery: Double = 120
    private var startedAt = Date.now

    init(videoId: String, title: String, channelId: String?, channelName: String?, lengthSeconds: Int?) {
        self.videoId = videoId
        self.title = title
        self.channelId = channelId
        self.channelName = channelName
        self.lengthSeconds = lengthSeconds
    }

    convenience init(details: VideoDetails) {
        self.init(videoId: details.id, title: details.title, channelId: details.channelId, channelName: details.author,
                  lengthSeconds: details.lengthSeconds)
    }

    #if DEBUG
    func pretend(watched seconds: Double) { watched = seconds }
    #endif

    /// Watched so far in this sitting, in seconds.
    var watchedSeconds: Double { watched }

    /// Called every quarter second. Counts wall-clock time while the video is really playing; a gap
    /// (the app suspended, the Mac asleep) never counts as watching.
    func tick(playing: Bool) {
        let now = ContinuousClock.now
        defer { lastTick = playing ? now : nil }
        guard playing, let lastTick else { return }
        let delta = (now - lastTick) / .seconds(1)
        if delta > 0, delta < 2 { watched += delta }
    }

    /// The video is being played again from the start (Replay): what follows is another viewing,
    /// logged apart from the one just finished.
    func startNewSitting() {
        entry = nil
        written = 0
        watched = 0
        skipped = 0
        lastTick = nil
        startedAt = .now
    }

    /// Sponsor time skipped (negative when a skip is undone).
    func skipped(_ seconds: Double) {
        skipped = max(0, skipped + seconds)
    }

    /// Brings the log entry up to date (the caller saves). Nothing is written for a sitting under
    /// `WatchLog.minimumSeconds`, with recording turned off, or once another profile is showing.
    /// `now`: whatever was written last (a pause, a close, the end). While it just plays, every two minutes is
    /// enough: each writing goes to iCloud and out to every device, beside the place you're at, which goes as often
    /// as before.
    func write(into context: ModelContext, now: Bool) {
        guard WatchLog.isEnabled, watched >= WatchLog.minimumSeconds, profileId == Profiles.currentId else { return }
        // History cleared (or the entry merged away by iCloud) mid-video: start a fresh one. (Asked of the library
        // itself: see `stillStored`.)
        if let current = entry {
            let id = current.isDeleted || current.modelContext == nil ? "" : current.sessionId
            if id.isEmpty || (try? context.fetchCount(FetchDescriptor<WatchSession>(predicate: #Predicate { $0.sessionId == id }))) == 0 { entry = nil }
        }
        guard now || entry == nil || watched - written >= Self.writtenEvery else { return }
        written = watched
        let entry = entry ?? {
            let new = WatchSession(videoId: videoId, title: title, channelId: channelId,
                                   channelName: channelName, startedAt: startedAt, lengthSeconds: lengthSeconds)
            context.insert(new)
            self.entry = new
            return new
        }()
        // (A Short is marked as one even after its category was: it's often known only once it plays.)
        if let kind = VideoKinds.tag(for: videoId), entry.kind != kind, entry.kind == nil || kind == WatchKind.short { entry.kind = kind }
        if entry.seconds != watched.rounded() { entry.seconds = watched.rounded() }
        if entry.skippedSeconds != skipped.rounded() { entry.skippedSeconds = skipped.rounded() }
    }
}

/// A day a video was watched on.
struct HistoryDay: Sendable, Equatable {
    let day: Date
    /// The last time that day.
    var at: Date
    /// Measured watching, in seconds (an import has none).
    var seconds: Double
}

extension LibraryMaintenance {
    /// For History: the days each video (or each of `videos`) was watched on, newest first.
    func historyDays(profile: String, videos: Set<String>? = nil) -> [String: [HistoryDay]] {
        var descriptor = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile }, sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        if let videos { descriptor.predicate = #Predicate { videos.contains($0.videoId) && $0.profileId == profile } }
        descriptor.propertiesToFetch = [\.sessionId, \.copyId, \.videoId, \.startedAt, \.seconds, \.source]
        let calendar = Calendar.current
        var found: [String: [HistoryDay]] = [:]
        var dayStart = Date.distantFuture, dayEnd = Date.distantFuture
        for session in LibraryMaintenance.unique((try? modelContext.fetch(descriptor)) ?? []) {
            // (Newest first: where a day starts is worked out once a day.)
            if session.startedAt < dayStart || session.startedAt >= dayEnd {
                dayStart = calendar.startOfDay(for: session.startedAt)
                dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
            }
            let seconds = session.watchedInKoTube ? max(0, session.seconds) : 0
            if let at = found[session.videoId]?.firstIndex(where: { $0.day == dayStart }) {
                found[session.videoId]?[at].seconds += seconds
            } else {
                found[session.videoId, default: []].append(HistoryDay(day: dayStart, at: session.startedAt, seconds: seconds))
            }
        }
        return found
    }

    /// Estimates from History made beside a sitting measured for the same watch (a device that joined
    /// late estimated what another had measured): the estimate goes, so Recap counts it once. The same
    /// rule on every device, so they all remove the same ones.
    func dropDoubledEstimates(profile: String) {
        let estimated = (try? modelContext.fetch(FetchDescriptor<WatchSession>(
            predicate: #Predicate { $0.profileId == profile && $0.source == "history" }))) ?? []
        guard !estimated.isEmpty else { return }
        var measured = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile && $0.source == "app" })
        measured.propertiesToFetch = [\.videoId, \.startedAt]
        let starts = Dictionary(grouping: (try? modelContext.fetch(measured)) ?? [], by: \.videoId).mapValues { $0.map(\.startedAt) }
        var dropped = 0
        for estimate in estimated {
            // History's time is when the last sitting saved its place: within a day after it started.
            guard let times = starts[estimate.videoId],
                  times.contains(where: { $0 <= estimate.startedAt.addingTimeInterval(60) && $0 > estimate.startedAt.addingTimeInterval(-86_400) }) else { continue }
            modelContext.delete(estimate)
            dropped += 1
        }
        guard dropped > 0 else { return }
        keepChanges()
        Log.library.info("watch log: \(dropped, privacy: .public) estimates beside measured sittings removed")
    }

    /// Once per profile on each device: an estimated log entry for every video already in history
    /// (when it was last watched, and how far in), so the first recap isn't empty. Runs on the
    /// background context; history can be thousands of videos.
    func backfillWatchLog(profile: String) {
        let key = "watchLog.backfilled.\(profile.isEmpty ? "main" : profile)"
        guard WatchLog.isEnabled, !UserDefaults.standard.bool(forKey: key) else { return }
        let records = (try? modelContext.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile }))) ?? []
        var sessions = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile })
        sessions.propertiesToFetch = [\.sessionId, \.videoId]
        let all = (try? modelContext.fetch(sessions)) ?? []
        let existing = Set(all.map(\.sessionId))
        // A video with any sitting already (measured on another device, say) has its watching counted:
        // an estimate beside it would count it twice.
        let logged = Set(all.map(\.videoId))
        for record in records where !logged.contains(record.videoId) {
            let id = "history:\(profile)/\(record.videoId)"
            guard !existing.contains(id) else { continue }
            let length = record.lengthSeconds.map(Double.init)
            let entry = WatchSession(sessionId: id, videoId: record.videoId, title: record.title, channelId: record.channelId,
                                     channelName: record.author, startedAt: record.lastWatched,
                                     seconds: min(record.position, length ?? record.position),
                                     lengthSeconds: record.lengthSeconds, source: "history")
            entry.profileId = profile
            modelContext.insert(entry)
        }
        // (Refused: not marked as done, so it's done on the next launch.)
        guard keepChanges() else { return }
        UserDefaults.standard.set(true, forKey: key)
    }
}
