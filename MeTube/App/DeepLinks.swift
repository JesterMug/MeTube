import Foundation
import Observation
import SwiftData
#if canImport(WidgetKit) && !os(tvOS)
import WidgetKit
#endif
#if os(tvOS)
import TVServices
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
        if case .video(let id, _, _) = link { FoundBy.linked(to: id) }
        pending = link
        latest = link
        serial += 1
    }
    /// The last one asked for, handled or not.
    private(set) var latest: DeepLink?

    /// The root view has handled it.
    func take() -> DeepLink? {
        defer { pending = nil }
        return pending
    }

    /// Pick for Me was asked for from outside (Control Center): Watch Later's page opens it once.
    private(set) var pickForMeRequests = 0
    private var pickForMeAskedAt: Date?

    func requestPickForMe() {
        pickForMeAskedAt = .now
        pickForMeRequests += 1
    }

    /// Watch Later's page is showing: whether to open Pick for Me now. Once per request, and only
    /// just after it (Watch Later opened later on, by hand, opens as usual).
    func takePickForMe() -> Bool {
        defer { pickForMeAskedAt = nil }
        return pickForMeAskedAt.map { Date.now.timeIntervalSince($0) < 10 } ?? false
    }
}

extension ModelContext {
    /// Started but not finished, most recent first, Shorts left out (as on Home).
    func inProgressRecords(limit: Int) -> [WatchRecord] {
        var descriptor = FetchDescriptor<WatchRecord>(predicate: WatchRecord.inProfile,
                                                      sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        descriptor.fetchLimit = Watched.recentForContinuing
        let records = (try? fetch(descriptor)) ?? []
        return Array(records.lazy.filter(\.isResumable).prefix(limit))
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

extension LibraryMaintenance {
    /// What the widgets show from the library: the videos part-way through, the newest in Watch
    /// Later, and how many are saved there.
    /// `limit` per list: four for a widget, more for the Apple TV Top Shelf's rows.
    func widgetLists(profile: String, limit: Int = 4) -> (continuing: [(summary: VideoSummary, progress: Double?)], saved: [VideoSummary], savedCount: Int) {
        let later = Playlist.watchLaterId
        let inWatchLater = #Predicate<PlaylistItem> { $0.playlistId == later && $0.profileId == profile }
        var newest = FetchDescriptor<PlaylistItem>(predicate: inWatchLater, sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        newest.fetchLimit = limit
        var recent = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile },
                                                  sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        recent.fetchLimit = Watched.recentForContinuing
        // (Songs are left out, as on Home: they're listened to, not continued.)
        let started = ((try? modelContext.fetch(recent)) ?? []).filter(\.isResumable)
        let music = musicVideos(among: started.map(\.videoId), profile: profile)
        let continuing = started.lazy.filter { !music.contains($0.videoId) }.prefix(limit).map { (summary: $0.summary, progress: $0.progress) }
        return (Array(continuing), ((try? modelContext.fetch(newest)) ?? []).map(\.summary),
                (try? modelContext.fetchCount(FetchDescriptor<PlaylistItem>(predicate: inWatchLater))) ?? 0)
    }

    /// An imported "Liked videos" playlist is merged into Liked Videos (see `ModelContext.foldImportedLikes`).
    func foldImportedLikes() { modelContext.foldImportedLikes() }
}

/// When the widgets, or the Top Shelf, are told of a change. How far a bar has moved is written down each time
/// (they read it whenever they're drawn), but while a video plays they're asked to draw again only once in a
/// while for that alone: every half minute of playing asked all of them to.
struct ShelfReloads {
    static let between: TimeInterval = 600
    private var last = Date.distantPast
    /// Bars have moved that they haven't been told of.
    private(set) var isBehind = false

    /// `newList`: other videos, or in another order, than before. `isPlaying`: something is, so more is to come.
    mutating func isDue(newList: Bool, isPlaying: Bool, now: Date = .now) -> Bool {
        guard newList || !isPlaying || now.timeIntervalSince(last) >= Self.between else { isBehind = true; return false }
        last = now
        isBehind = false
        return true
    }
}

#if os(tvOS)
/// Apple TV: Continue Watching and Watch Later for the Top Shelf (KoTube's row above its icon on the
/// Home Screen), kept current after the library saves; the system asks for the row again only when
/// what it shows has changed.
@MainActor
enum WidgetShelfWriter {
    private static var reloads = ShelfReloads()
    static var isBehind: Bool { reloads.isBehind }

    static func update() async {
        let profile = Profiles.currentId
        let found = await LibraryMaintenance.home().widgetLists(profile: profile, limit: 10)
        guard profile == Profiles.currentId else { return }
        var shelf = WidgetShelf.load() ?? WidgetShelf()
        // Rounded, so the position saved every few seconds while playing doesn't redo the row each time.
        shelf.continueWatching = found.continuing.map { item in
            WidgetShelf.Video(id: item.summary.id, title: item.summary.displayTitle, author: item.summary.author,
                              progress: item.progress.map { ($0 * 50).rounded() / 50 }, duration: item.summary.duration)
        }
        shelf.watchLater = found.saved.map { WidgetShelf.Video(id: $0.id, title: $0.displayTitle, author: $0.author, duration: $0.duration) }
        shelf.watchLaterCount = found.savedCount
        let previous = WidgetShelf.load() ?? WidgetShelf()
        guard shelf != previous || isBehind, shelf == previous || shelf.save() else { return }
        let newList = shelf.withoutProgress != previous.withoutProgress
        if reloads.isDue(newList: newList, isPlaying: PlaybackSession.anythingPlaying) { TVTopShelfContentProvider.topShelfContentDidChange() }
    }

    /// KoTube was left: they're about to be seen.
    static func catchUp() {
        guard isBehind, reloads.isDue(newList: true, isPlaying: false) else { return }
        TVTopShelfContentProvider.topShelfContentDidChange()
    }
}
#else
/// Keeps the widgets' copy of the library current: Continue Watching and Watch Later after the library
/// saves (debounced by the caller), Top Picks and the newest uploads when Home works them out, and
/// the year's Recap now and then. Widgets are reloaded only when what they show actually changed.
@MainActor
enum WidgetShelfWriter {
    private static func video(_ summary: VideoSummary, progress: Double? = nil, note: String? = nil) -> WidgetShelf.Video {
        // Rounded, so the position saved every few seconds while playing doesn't reload widgets each time.
        WidgetShelf.Video(id: summary.id, title: summary.displayTitle, author: summary.author,
                          progress: progress.map { ($0 * 50).rounded() / 50 }, duration: summary.duration, note: note)
    }

    private static var reloads: [String: ShelfReloads] = [:]
    /// Some show bars that have moved since (see `ShelfReloads`).
    static var isBehind: Bool { reloads.values.contains(where: \.isBehind) }

    /// Playing has stopped, or KoTube was left: those get to see where the bars are now.
    static func catchUp() {
        for (kind, state) in reloads where state.isBehind {
            _ = reloads[kind]?.isDue(newList: true, isPlaying: false)
            reload(kind)
        }
    }

    private static func reload(_ kind: String) {
        SpeedLog.count("widget reloads")
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }

    /// Changes the shelf and reloads the widgets whose lists are different afterwards.
    private static func write(_ change: (inout WidgetShelf) -> Void) {
        let previous = WidgetShelf.load() ?? WidgetShelf()
        var shelf = previous
        change(&shelf)
        guard shelf != previous, shelf.save() else { return }
        let still = (before: previous.withoutProgress, now: shelf.withoutProgress)
        for list in WidgetList.allCases where list.videos(in: shelf) != list.videos(in: previous) || list.total(in: shelf) != list.total(in: previous) {
            let newList = list.videos(in: still.now) != list.videos(in: still.before) || list.total(in: shelf) != list.total(in: previous)
            if reloads[list.kind, default: ShelfReloads()].isDue(newList: newList, isPlaying: PlaybackSession.anythingPlaying) { reload(list.kind) }
        }
        if shelf.recap != previous.recap { WidgetCenter.shared.reloadTimelines(ofKind: WidgetShelf.Kind.recap) }
    }

    /// Runs at launch and after saves: read on the background worker (never on the main thread, least
    /// of all while the app is starting), and only the four newest and a count, never the whole list.
    static func update() async {
        let profile = Profiles.currentId
        let found = await LibraryMaintenance.home().widgetLists(profile: profile)
        guard profile == Profiles.currentId else { return }
        write { shelf in
            shelf.continueWatching = found.continuing.map { video($0.summary, progress: $0.progress) }
            shelf.watchLater = found.saved.map { video($0) }
            shelf.watchLaterCount = found.savedCount
        }
        if isBehind, !PlaybackSession.anythingPlaying { catchUp() }
    }

    /// The profile showing was emptied: the shelves that come from its feed are emptied too (the
    /// library's own are rewritten by `update()` after the save).
    static func clearFeedShelves() {
        recapFor = nil
        write { shelf in
            shelf.topPicks = []
            shelf.latest = []
            shelf.recap = nil
        }
    }

    /// History cleared: what the Recap widget says of it goes at once, and is worked out again from what's left.
    static func historyCleared() {
        recapFor = nil
        write { $0.recap = nil }
        Task { await updateRecap() }
    }

    /// Home's Top Picks, with why each is there.
    static func setTopPicks(_ picks: [TopPick]) {
        let videos = picks.prefix(4).map { video($0.video, note: $0.reason) }
        write { $0.topPicks = Array(videos) }
    }

    /// The newest uploads from followed channels that haven't been watched.
    static func setLatest(_ feed: [VideoSummary], progress: [String: Double]) {
        let videos = feed.lazy
            .filter { $0.isShort != true && !Watched.isFinished(progress: progress[$0.id], length: nil) }
            .sorted { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }
            .prefix(4)
            .map { video($0, progress: progress[$0.id].flatMap { $0 > 0.03 ? $0 : nil }) }
        write { $0.latest = Array(videos) }
    }

    private static var recapFor: (profile: String, at: Date)?

    /// This year's Recap, worked out at most once an hour for the profile showing (it reads the whole
    /// year's log).
    static func updateRecap() async {
        let profile = Profiles.currentId
        if let recapFor, recapFor.profile == profile, Date.now.timeIntervalSince(recapFor.at) < 3600 { return }
        recapFor = (profile, .now)
        let recap = await LibraryMaintenance.background().recap(for: .year(of: .now), profile: profile)
        guard profile == Profiles.currentId else { return }
        let headline = RecapFormat.headline(recap.totalSeconds)
        let summary = recap.hasEnough ? WidgetShelf.Recap(
            title: recap.period.title, amount: RecapFormat.number(headline.value, digits: headline.digits), unit: headline.unit,
            videos: recap.videoCount, topChannel: recap.topChannels.first?.name, personality: recap.personalityTitle,
            symbol: recap.personality.symbol) : nil
        write { $0.recap = summary }
    }
}
#endif
