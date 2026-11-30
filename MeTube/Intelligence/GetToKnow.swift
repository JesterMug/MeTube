import Foundation
import Observation
import SwiftData
#if os(iOS)
import BackgroundTasks
import UIKit
#endif

/// Getting to know a profile: its record is rebuilt once a day (while charging, or when KoTube is open
/// and idle), and "Get to Know Me Now" reads everything watched, liked and saved that hasn't been read
/// yet, with its progress shown and a Stop. Nothing here is ever on the main thread for long, and it
/// slows down as the device warms.
@MainActor @Observable
final class GetToKnow {
    static let shared = GetToKnow()

    struct Progress: Equatable {
        var done: Int
        var total: Int
        var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
    }

    /// The run asked for, while it goes.
    private(set) var progress: Progress?
    /// Waiting for the device to cool.
    private(set) var isResting = false
    /// Bumped when a record has been rebuilt.
    private(set) var rebuilt = 0

    struct Status: Equatable {
        /// Of what was watched, liked and saved lately: how much has been read, and how much hasn't.
        var read: Int
        var waiting: Int
    }

    /// How far it has got; nil until looked up.
    private(set) var status: Status?
    /// The last run gave up before the end: Apple Intelligence or the connection was away.
    private(set) var stoppedEarly = false

    @ObservationIgnored private var task: Task<Void, Never>?
    private static let builtKey = "taste.built.v2"
    /// The profile a run was started for and hasn't finished: carried on when KoTube is next open.
    private static let unfinishedKey = "taste.unfinished"

    var isRunning: Bool { progress != nil }

    func refreshStatus() async {
        let found = await LibraryMaintenance.background().readingStatus(profile: Profiles.currentId)
        if found != status { status = found }
    }

    // MARK: Asked for

    func start() {
        UserDefaults.standard.set(Profiles.currentId, forKey: Self.unfinishedKey)
        begin(asked: true)
    }

    /// A run that was cut off (the app closed, the system needed the time) goes on from where it was.
    func resumeIfUnfinished() {
        #if !os(tvOS)
        guard UserDefaults.standard.string(forKey: Self.unfinishedKey) == Profiles.currentId, AppleIntelligence.isReady, AppleIntelligence.mayWorkNow,
              !Connection.shared.isMobile, !Connection.shared.isLowData else { return }
        begin(asked: false)
        #endif
    }

    private func begin(asked: Bool) {
        guard task == nil, TasteProfile.isEnabled else { return }
        let profile = Profiles.currentId
        stoppedEarly = false
        progress = Progress(done: 0, total: 0)
        #if os(iOS)
        let continued = asked ? ContinuedWork() : nil
        continued?.begin()
        #endif
        task = Task(priority: .utility) { [weak self] in
            await self?.run(profile: profile)
            #if os(iOS)
            continued?.end(success: !Task.isCancelled)
            #endif
            self?.task = nil
            self?.progress = nil
            self?.isResting = false
            await self?.refreshStatus()
        }
        #if os(iOS)
        continued?.onExpire = { [weak self] in self?.task?.cancel() }
        #endif
    }

    /// Stopped by hand: it doesn't start again by itself.
    func stop() {
        UserDefaults.standard.removeObject(forKey: Self.unfinishedKey)
        task?.cancel()
    }

    private func run(profile: String) async {
        #if !os(tvOS)
        if AppleIntelligence.isReady {
            let videos = await LibraryMaintenance.background().unread(profile: profile)
            progress = Progress(done: 0, total: videos.count)
            var index = 0, unsaved = 0, away = 0
            while index < videos.count, !Task.isCancelled, profile == Profiles.currentId {
                await cool()
                guard !Task.isCancelled else { break }
                let video = videos[index]
                switch await VideoNotes.attempt(video.id, title: video.title) {
                case .note(let note): VideoNotes.add(note, for: video.id)
                case .unreadable: VideoNotes.couldNotRead(video.id)
                case .later:
                    // Nothing wrong with the video: it's tried again, unless it goes on and on.
                    away += 1
                    if away >= 6 { stoppedEarly = true }
                    guard !stoppedEarly, !Task.isCancelled else { break }
                    // The same one again and again: the next is tried, and this one another time.
                    if away.isMultiple(of: 3) { index += 1 }
                    isResting = true
                    try? await Task.sleep(for: .seconds(15))
                    isResting = false
                    continue
                }
                if stoppedEarly { break }
                away = 0
                index += 1
                unsaved += 1
                if unsaved >= 40 { VideoNotes.save(); unsaved = 0 }
                progress = Progress(done: index, total: videos.count)
                if index % 60 == 0 { await rebuild(profile) }
                #if os(iOS)
                ContinuedWork.report(index, of: videos.count)
                #endif
            }
            VideoNotes.save()
            if index >= videos.count, !stoppedEarly { UserDefaults.standard.removeObject(forKey: Self.unfinishedKey) }
        }
        #endif
        await AppleMusicLibrary.refresh(profile)
        await rebuild(profile, themes: !Task.isCancelled)
    }

    /// A breath between videos, longer as the device warms; none go while it's hot.
    private func cool() async {
        let process = ProcessInfo.processInfo
        switch process.thermalState {
        case .nominal: try? await Task.sleep(for: .milliseconds(250))
        case .fair: try? await Task.sleep(for: .seconds(2))
        default:
            isResting = true
            while !Task.isCancelled, [.serious, .critical].contains(process.thermalState) { try? await Task.sleep(for: .seconds(10)) }
            isResting = false
        }
        // A video playing has the chip to itself.
        while !Task.isCancelled, PlaybackSession.anythingPlaying {
            isResting = true
            try? await Task.sleep(for: .seconds(10))
        }
        if isResting { isResting = false }
    }

    // MARK: Daily

    /// Rebuilds the record when it's a day old. Arithmetic only: what's unread is read a little at a
    /// time elsewhere (`ThumbnailWords`), or overnight.
    func refreshIfStale() async {
        guard TasteProfile.isEnabled else { return }
        let profile = Profiles.currentId
        let key = "\(Self.builtKey).\(profile)"
        guard Date.now.timeIntervalSince1970 - UserDefaults.standard.double(forKey: key) > 20 * 3600, !PlaybackSession.anythingPlaying else { return }
        await rebuild(profile)
    }

    /// `themes`: also gathered under a few names, by Apple Intelligence (a daily job, not after every word).
    func rebuild(_ profile: String, themes: Bool = false) async {
        guard TasteProfile.isEnabled else { return }
        var record = await LibraryMaintenance.background().buildTasteProfile(profile: profile)
        #if !os(tvOS)
        if themes, record.isWorthUsing, let named = await TasteThemes.named(for: record), profile == Profiles.currentId {
            record.themes = named
            record.save(profile)
            await LibraryMaintenance.background().publishTaste(record, profile: profile)
        }
        #endif
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: "\(Self.builtKey).\(profile)")
        rebuilt += 1
        TasteChanges.shared.changed()
    }

    /// Everything learned about a profile goes, here and on its other devices.
    func erase(_ profile: String) async {
        stop()
        TasteProfile.erase(profile)
        AppleMusicLibrary.forget(profile)
        let library = await LibraryMaintenance.background()
        await library.eraseTaste(profile: profile)
        // Told to the other devices: what they hold from before is forgotten too.
        await library.syncSignals(profile: profile)
        UserDefaults.standard.removeObject(forKey: "\(Self.builtKey).\(profile)")
        rebuilt += 1
    }

    /// Overnight, charging: reads for a while, rebuilds, then shrinks downloads.
    func overnight() async {
        let profile = Profiles.currentId
        #if !os(tvOS)
        if TasteProfile.isEnabled, AppleIntelligence.isReady {
            let videos = await LibraryMaintenance.background().unread(profile: profile).prefix(80)
            reading: for video in videos {
                guard !Task.isCancelled, AppleIntelligence.mayWorkNow else { break }
                switch await VideoNotes.attempt(video.id, title: video.title) {
                case .note(let note): VideoNotes.add(note, for: video.id)
                case .unreadable: VideoNotes.couldNotRead(video.id)
                case .later: break reading
                }
                try? await Task.sleep(for: .seconds(1))
            }
            // With time left: those read before their style and level were, a few a night.
            if videos.count < 40, !Task.isCancelled {
                for video in await LibraryMaintenance.background().unrefined(profile: profile).prefix(60) {
                    guard !Task.isCancelled, AppleIntelligence.mayWorkNow, case .note(let note) = await VideoNotes.attempt(video.id, title: video.title) else { break }
                    VideoNotes.add(note, for: video.id)
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            VideoNotes.save()
        }
        #endif
        await AppleMusicLibrary.refresh(profile)
        await rebuild(profile, themes: !Task.isCancelled)
        #if !os(tvOS)
        if !Task.isCancelled { await DownloadShrinker.shared.run() }
        #endif
    }
}

/// Bumped when the record changes, for what's been worked out from it.
@MainActor @Observable
final class TasteChanges {
    static let shared = TasteChanges()
    private(set) var serial = 0
    func changed() { serial += 1 }
}

extension LibraryMaintenance {
    /// What's worth reading, the most telling first: a few of each in turn of what was watched lately,
    /// liked and saved, so an interrupted run has still seen some of everything.
    private func readable(profile: String) -> [(id: String, title: String)] {
        var watched = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile && $0.title != "" },
                                                   sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        watched.fetchLimit = 400
        var saved = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.profileId == profile && $0.title != "" },
                                                  sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        saved.fetchLimit = 400
        let history = ((try? modelContext.fetch(watched)) ?? []).map { (id: $0.videoId, title: $0.title) }
        let items = (try? modelContext.fetch(saved)) ?? []
        let likes = items.filter { $0.playlistId == Playlist.likedId }.map { (id: $0.videoId, title: $0.title) }
        let rest = items.filter { $0.playlistId != Playlist.likedId }.map { (id: $0.videoId, title: $0.title) }
        var seen = Set<String>()
        var mixed: [(id: String, title: String)] = []
        for index in 0..<max(history.count, likes.count, rest.count) {
            for list in [history, likes, rest] where list.indices.contains(index) && seen.insert(list[index].id).inserted { mixed.append(list[index]) }
        }
        return mixed
    }

    /// What hasn't been read yet, then what an earlier version read.
    func unread(profile: String) -> [(id: String, title: String)] {
        let left = readable(profile: profile).filter { !VideoNotes.isDone($0.id) }
        return left.filter { VideoNotes.of($0.id) == nil } + left.filter { VideoNotes.of($0.id) != nil }
    }

    func unrefined(profile: String) -> [(id: String, title: String)] {
        readable(profile: profile).filter { VideoNotes.of($0.id).map { $0.style == nil && !$0.topics.isEmpty } ?? false }
    }

    func readingStatus(profile: String) -> GetToKnow.Status {
        let all = readable(profile: profile)
        let waiting = all.count { !VideoNotes.isDone($0.id) }
        return GetToKnow.Status(read: all.count - waiting, waiting: waiting)
    }

    /// The videos behind something in the record, the latest first.
    func tasteEvidence(for part: TasteProfile.Part, name: String, profile: String) -> [TasteProfile.Evidence] {
        let key = Topic.key(name)
        var found: [String: TasteProfile.Evidence] = [:]
        func add(_ viewing: TasteProfile.Viewing) {
            var evidence = found[viewing.videoId] ?? TasteProfile.Evidence(
                video: VideoSummary(id: viewing.videoId, title: viewing.title, author: viewing.channelName, channelId: viewing.channelId,
                                    duration: viewing.length.map(formatDuration), thumbnail: nil, views: nil, published: nil),
                last: viewing.startedAt, times: 0, liked: false)
            evidence.last = max(evidence.last, viewing.startedAt)
            if viewing.liked { evidence.liked = true } else { evidence.times += 1 }
            found[viewing.videoId] = evidence
        }
        let lessOf = Set(TasteSignals.load(profile).said.filter { !$0.more }.map(\.videoId))
        for viewing in tasteViewings(profile: profile) where !viewing.title.isEmpty {
            let note = VideoNotes.of(viewing.videoId)
            let isBehind: Bool = switch part {
            case .topics: !viewing.isMusic && (note?.topics.contains { Topic.key($0) == key } ?? false)
            case .formats: !viewing.isMusic && note?.kind == name
            case .moods: !viewing.isMusic && (note?.moods.contains(name) ?? false)
            case .people: !viewing.isMusic && (note?.people.contains(name) ?? false)
            case .genres: viewing.isMusic && note?.genre == name
            case .eras: viewing.isMusic && note?.era.map { "\($0)s" } == name
            case .languages: note?.language == name
            case .artists: viewing.isMusic && AppleMusic.sameArtist(WatchKind.artistName(fromChannel: viewing.channelName ?? ""), name)
            case .channels: viewing.channelName == name
            case .avoid: (lessOf.contains(viewing.videoId) || (viewing.seconds > 0 && viewing.seconds < 45))
                && ((note?.topics.contains { Topic.key($0) == key } ?? false) || viewing.channelName?.lowercased() == name)
            }
            if isBehind { add(viewing) }
        }
        return found.values.sorted { $0.last > $1.last }
    }

    /// What else is behind a subject: searches for it, and videos more or less was asked for.
    func tasteWords(for part: TasteProfile.Part, name: String, profile: String) -> [String] {
        guard part == .topics || part == .avoid else { return [] }
        let key = Topic.key(name)
        let signals = TasteSignals.load(profile)
        func isAbout(_ videoId: String, _ text: String) -> Bool {
            (VideoNotes.of(videoId)?.topics.contains { Topic.key($0) == key } ?? false) || Topic.words(name).allSatisfy(Set(TitleWords.of(text)).contains)
        }
        let said = signals.said.filter { $0.more == (part == .topics) && isAbout($0.videoId, $0.title) }.map { "You asked for \($0.more ? "more" : "less") like “\($0.title)”" }
        let searched = signals.signs.filter { part == .topics && $0.act == .searched && isAbout("", $0.text) }.map { "You searched for “\($0.text)”" }
        var seen = Set<String>()
        return Array((said + searched).filter { seen.insert($0).inserted }.prefix(5))
    }
}

extension TasteProfile {
    enum Part: Hashable { case topics, formats, moods, people, artists, genres, eras, channels, languages, avoid }

    struct Evidence: Identifiable, Sendable {
        let video: VideoSummary
        var last: Date
        var times: Int
        var liked: Bool
        var id: String { video.id }
    }
}

#if os(iOS)
/// The run carries on with KoTube in the background, its progress shown by the system, which also
/// offers to stop it.
@MainActor
final class ContinuedWork {
    static let taskId = "dev.metube.app.learn.now"
    private static weak var current: ContinuedWork?
    private var task: BGContinuedProcessingTask?
    private var ended = false
    var onExpire: (() -> Void)?

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: .main) { task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else { return }
                guard let work = current, !work.ended else { task.setTaskCompleted(success: true); return }
                work.task = task
                task.expirationHandler = { Task { @MainActor in work.onExpire?() } }
            }
        }
    }

    func begin() {
        Self.current = self
        let request = BGContinuedProcessingTaskRequest(identifier: Self.taskId, title: "Getting to Know You", subtitle: "Reading what you've watched")
        request.strategy = .fail
        // Apple Intelligence keeps its speed with KoTube in the background, where the device allows it.
        if BGTaskScheduler.supportedResources.contains(.gpu) { request.requiredResources = .gpu }
        // Refused (the system is busy): it simply runs while KoTube is open.
        BGTaskScheduler.shared.submitTaskRequest(request) { _ in }
    }

    static func report(_ done: Int, of total: Int) {
        guard let task = current?.task else { return }
        task.progress.totalUnitCount = Int64(max(total, 1))
        task.progress.completedUnitCount = Int64(done)
    }

    func end(success: Bool) {
        ended = true
        task?.setTaskCompleted(success: success)
        task = nil
    }
}

/// Once a day, charging, with the device idle.
enum OvernightWork {
    static let taskId = "dev.metube.app.learn"

    static func schedule() {
        let request = BGProcessingTaskRequest(identifier: taskId)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date.now.addingTimeInterval(6 * 3600)
        BGTaskScheduler.shared.submitTaskRequest(request) { _ in }
    }

    @MainActor static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: .main) { task in
            MainActor.assumeIsolated {
                schedule()
                let box = UncheckedTask(task)
                let work = Task { @MainActor in
                    await GetToKnow.shared.overnight()
                    box.task.setTaskCompleted(success: !Task.isCancelled)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
    }

    private struct UncheckedTask: @unchecked Sendable {
        let task: BGTask
        init(_ task: BGTask) { self.task = task }
    }
}
#endif
