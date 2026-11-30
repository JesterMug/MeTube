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
        /// How long is left at the pace so far, once that's known.
        var minutesLeft: Int?
        var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
    }

    /// The run asked for, while it goes.
    private(set) var progress: Progress?
    /// Waiting: for the device to cool, or for Apple Intelligence.
    private(set) var isResting = false
    #if os(iOS)
    /// What keeps it going with KoTube in the background, while the system allows it.
    @ObservationIgnored private var continued: ContinuedWork?
    /// Started by hand, so it may go on in the background.
    @ObservationIgnored private var wasAsked = false
    #endif

    enum Pause: String {
        case locked, warm, busy, ended

        var text: String {
            switch self {
            case .locked: "Paused while locked"
            case .warm: "Paused to cool down"
            case .busy: "Apple Intelligence was busy"
            case .ended: "Paused in the background"
            }
        }
    }

    /// Why it last stopped short, until it's gone on.
    private(set) var paused = Pause(rawValue: UserDefaults.standard.string(forKey: "taste.paused") ?? "")

    private func notePause(_ why: Pause?) {
        paused = why
        UserDefaults.standard.set(why?.rawValue, forKey: "taste.paused")
        if let why { Log.intelligence.notice("getting to know: \(why.rawValue, privacy: .public)") }
    }

    /// A run is waiting to be finished.
    nonisolated static var isUnfinished: Bool { UserDefaults.standard.string(forKey: unfinishedKey) != nil }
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
    private nonisolated static let unfinishedKey = "taste.unfinished"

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
        notePause(nil)
        progress = Progress(done: 0, total: 0)
        #if os(iOS)
        wasAsked = asked
        if asked { goOnInBackground() }
        #endif
        task = Task(priority: .utility) { [weak self] in
            await self?.run(profile: profile)
            #if os(iOS)
            self?.continued?.end(success: !Task.isCancelled)
            self?.continued = nil
            #endif
            self?.task = nil
            self?.progress = nil
            self?.isResting = false
            if !Self.isUnfinished { self?.notePause(nil) }
            await self?.refreshStatus()
        }
    }

    #if os(iOS)
    private func goOnInBackground() {
        let work = ContinuedWork()
        continued = work
        // The system took the time back (or Stop was pressed on its display, which looks the same here).
        // Either way it isn't taken up again unasked: it goes on with KoTube open, where there's a Stop.
        work.onExpire = { [weak self] in
            self?.wasAsked = false
            self?.pauseInBackground(.ended)
        }
        // About to be: it's given back first, so it's never shown as failed.
        work.onStalling = { [weak self] why in self?.pauseInBackground(why) }
        work.begin()
    }

    private func pauseInBackground(_ why: Pause) {
        guard continued?.isOver == false else { return }
        notePause(why)
        VideoNotes.save()
        continued?.pause()
        OvernightWork.schedule()
    }

    /// Nothing runs in the background without the system's leave: goes on when KoTube is open.
    private func waitForForeground() async {
        guard UIApplication.shared.applicationState == .background, continued?.isOver ?? true else { return }
        isResting = true
        while !Task.isCancelled, UIApplication.shared.applicationState == .background { try? await Task.sleep(for: .seconds(2)) }
        isResting = false
    }

    /// Reading again, with KoTube open: it can go on in the background once more.
    private func noteGoingOn() {
        guard paused != nil, UIApplication.shared.applicationState == .active else { return }
        notePause(nil)
        if wasAsked { goOnInBackground() }
    }
    #endif

    /// Stopped by hand: it doesn't start again by itself.
    func stop() {
        UserDefaults.standard.removeObject(forKey: Self.unfinishedKey)
        task?.cancel()
    }

    private func run(profile: String) async {
        #if !os(tvOS)
        if AppleIntelligence.isReady {
            let library = await LibraryMaintenance.background()
            await library.syncNotes(profile: profile, ids: library.readableIds(profile: profile))
            let videos = await library.unread(profile: profile)
            progress = Progress(done: 0, total: videos.count)
            #if os(iOS)
            continued?.report(0, of: videos.count)
            #endif
            var index = 0, unsaved = 0, away = 0
            // The next few are fetched while the model reads this one, so it's never waiting for them.
            var ahead: [String: Task<VideoNotes.Gathered, Never>] = [:]
            defer { ahead.values.forEach { $0.cancel() } }
            var pace: [Double] = []
            while index < videos.count, !Task.isCancelled, profile == Profiles.currentId {
                #if os(iOS)
                await waitForForeground()
                #endif
                await cool()
                guard !Task.isCancelled else { break }
                let video = videos[index], began = Date.now
                // Read on another device since.
                if away == 0, VideoNotes.isDone(video.id) {
                    ahead.removeValue(forKey: video.id)?.cancel()
                    index += 1
                    progress = Progress(done: index, total: videos.count, minutesLeft: progress?.minutesLeft)
                    continue
                }
                for next in videos[index..<min(index + 3, videos.count)] where ahead[next.id] == nil {
                    ahead[next.id] = Task.detached(priority: .utility) { await VideoNotes.gather(next.id, title: next.title) }
                }
                let outcome: VideoNotes.Outcome = switch await ahead.removeValue(forKey: video.id)?.value ?? .later {
                case .ready(let material): await read(material, keepingIn: &ahead)
                case .unreadable: .unreadable
                case .later: .later
                }
                guard !Task.isCancelled else { break }
                switch outcome {
                case .note(let note): VideoNotes.add(note, for: video.id)
                case .unreadable: VideoNotes.couldNotRead(video.id)
                case .later:
                    #if os(iOS)
                    if UIApplication.shared.applicationState == .background {
                        // Refused in the background, again and again: it goes on when KoTube is open,
                        // rather than being ended for getting nowhere.
                        away += 1
                        if away >= 3 { pauseInBackground(.busy) }
                        isResting = true
                        try? await Task.sleep(for: .seconds(8))
                        isResting = false
                        continue
                    }
                    #endif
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
                if unsaved >= 20 { VideoNotes.save(); unsaved = 0 }
                // Told to the other devices, and theirs heard of, every few minutes.
                if index % 60 == 30 { await library.syncNotes(profile: profile, ids: library.readableIds(profile: profile)) }
                pace.append(Date.now.timeIntervalSince(began) + 0.2)
                if pace.count > 30 { pace.removeFirst() }
                let left = pace.reduce(0, +) / Double(pace.count) * Double(videos.count - index) / 60
                progress = Progress(done: index, total: videos.count, minutesLeft: pace.count >= 5 ? max(1, Int(left.rounded(.up))) : nil)
                if index % 60 == 0 { await rebuild(profile) }
                #if os(iOS)
                noteGoingOn()
                continued?.report(index, of: videos.count)
                #endif
            }
            VideoNotes.save()
            await library.syncNotes(profile: profile, ids: library.readableIds(profile: profile))
            if index >= videos.count, !stoppedEarly { UserDefaults.standard.removeObject(forKey: Self.unfinishedKey) }
        }
        #endif
        await AppleMusicLibrary.refresh(profile)
        await rebuild(profile, themes: !Task.isCancelled)
    }

    #if !os(tvOS)
    /// (Kept for another try, when that's wanted, rather than fetched again.)
    private func read(_ material: VideoNotes.Material, keepingIn ahead: inout [String: Task<VideoNotes.Gathered, Never>]) async -> VideoNotes.Outcome {
        let outcome = await VideoNotes.read(material)
        if case .later = outcome { ahead[material.id] = Task { .ready(material) } }
        return outcome
    }
    #endif

    /// A breath between videos, longer as the device warms; none go while it's hot.
    private func cool() async {
        let process = ProcessInfo.processInfo
        #if os(macOS)
        let breath = 0.05, warm = 0.4
        #else
        let breath = 0.15, warm = 2.0
        #endif
        switch process.thermalState {
        case .nominal: try? await Task.sleep(for: .seconds(breath))
        case .fair: try? await Task.sleep(for: .seconds(warm))
        default:
            isResting = true
            while !Task.isCancelled, [.serious, .critical].contains(process.thermalState) { try? await Task.sleep(for: .seconds(10)) }
            isResting = false
        }
        #if !os(macOS)
        // Beside a video, at a gentler pace, and not at all once that has warmed it. (A Mac has room for both.)
        if PlaybackSession.anythingPlaying {
            try? await Task.sleep(for: .seconds(2))
            while !Task.isCancelled, PlaybackSession.anythingPlaying, process.thermalState != .nominal {
                isResting = true
                try? await Task.sleep(for: .seconds(10))
            }
        }
        #endif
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
        MusicMixModel.shared.forget()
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
            // All of it, where a run was left unfinished; a little otherwise.
            let library = await LibraryMaintenance.background()
            await library.syncNotes(profile: profile, ids: library.readableIds(profile: profile))
            let unfinished = UserDefaults.standard.string(forKey: Self.unfinishedKey) == profile
            let videos = await library.unread(profile: profile).prefix(unfinished ? .max : 80)
            var unsaved = 0, busy = 0, finished = true
            reading: for video in videos {
                guard !Task.isCancelled, AppleIntelligence.mayWorkNow, task == nil || isResting else { finished = false; break }
                if VideoNotes.isDone(video.id) { continue }
                switch await VideoNotes.attempt(video.id, title: video.title) {
                case .note(let note): VideoNotes.add(note, for: video.id); busy = 0
                case .unreadable: VideoNotes.couldNotRead(video.id)
                case .later:
                    busy += 1
                    guard busy < 4 else { finished = false; break reading }
                    finished = false
                    try? await Task.sleep(for: .seconds(20))
                    continue
                }
                unsaved += 1
                if unsaved >= 10 { VideoNotes.save(); unsaved = 0 }
                try? await Task.sleep(for: .seconds(1))
            }
            VideoNotes.save()
            await library.syncNotes(profile: profile, ids: library.readableIds(profile: profile))
            if unfinished, finished, task == nil {
                UserDefaults.standard.removeObject(forKey: Self.unfinishedKey)
                notePause(nil)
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

    func readableIds(profile: String) -> Set<String> { Set(readable(profile: profile).map(\.id)) }

    func readingStatus(profile: String) -> GetToKnow.Status {
        syncNotes(profile: profile, ids: readableIds(profile: profile))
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
///
/// The system ends one that shows no progress for about half a minute, and shows it as failed; a locked
/// iPhone sleeps, so none can be made. Once ended it can't be put right: so it's given back first, as
/// the iPhone locks, or when nothing has been read for a while (`onStalling`).
@MainActor
final class ContinuedWork {
    static let taskId = "dev.metube.app.learn.now"
    private static weak var current: ContinuedWork?
    private var task: BGContinuedProcessingTask?
    private var ended = false
    var onExpire: (() -> Void)?
    var onStalling: ((GetToKnow.Pause) -> Void)?
    /// Finished, refused or given back: nothing keeps it going in the background.
    var isOver: Bool { ended || (task == nil && Date.now.timeIntervalSince(asked) > 5) }
    private var asked = Date.now
    private var watch: Task<Void, Never>?
    private var lock: NSObjectProtocol?
    private var unlock: NSObjectProtocol?
    private var isLocked = false

    /// Each video is this many parts: some are counted as it's being read, the rest once it has been.
    private static let parts: Int64 = 100
    private var done = 0, total = 0
    private var lastRead = Date.now

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: .main) { task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else { return }
                guard let work = current, !work.ended else { task.setTaskCompleted(success: true); return }
                work.task = task
                work.show()
                task.expirationHandler = { Task { @MainActor in
                    work.onExpire?()
                    // (Answered at once, whatever else: an unanswered one is ended as a failure.)
                    work.end(success: true)
                } }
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
        BGTaskScheduler.shared.submitTaskRequest(request) { error in
            if let error { Log.intelligence.notice("getting to know: no background time, \(String(describing: error), privacy: .public)") }
        }
        lock = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isLocked = true
                // Charging, it doesn't sleep: it goes on for as long as it's getting somewhere.
                if UIDevice.current.batteryState == .unplugged { self.onStalling?(.locked) }
            }
        }
        unlock = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isLocked = false }
        }
        UIDevice.current.isBatteryMonitoringEnabled = true
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !self.ended else { return }
                self.show()
                let idle = Date.now.timeIntervalSince(self.lastRead)
                let warm = [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
                // Well before the system would: a video takes a few seconds.
                let unplugged = self.isLocked && UIDevice.current.batteryState == .unplugged
                if self.task != nil, unplugged || idle > (warm || self.isLocked ? 12 : 22) {
                    self.onStalling?(warm ? .warm : self.isLocked ? .locked : .busy)
                }
            }
        }
    }

    func report(_ done: Int, of total: Int) {
        self.done = done
        self.total = total
        lastRead = .now
        show()
    }

    /// The one being read counts for more the longer it's taken, never for all of it.
    private func show() {
        guard let task, total > 0 else { return }
        let reading = 1 - exp(-Date.now.timeIntervalSince(lastRead) / 8)
        // (The last part is for putting it all together at the end.)
        task.progress.totalUnitCount = Int64(total + 1) * Self.parts
        task.progress.completedUnitCount = Int64(done) * Self.parts + Int64(reading * 0.9 * Double(Self.parts))
    }

    /// Gives the time back, saying it isn't finished.
    func pause() {
        task?.updateTitle("Getting to Know You", subtitle: "Continues when KoTube is open")
        end(success: true)
    }

    func end(success: Bool) {
        guard !ended else { return }
        ended = true
        watch?.cancel()
        for observer in [lock, unlock].compactMap(\.self) { NotificationCenter.default.removeObserver(observer) }
        // Only whole work is shown as done, not failed.
        if success, let progress = task?.progress, progress.totalUnitCount > 0 { progress.completedUnitCount = progress.totalUnitCount }
        task?.setTaskCompleted(success: success)
        task = nil
    }
}

/// Once a day, charging, with the device idle.
enum OvernightWork {
    static let taskId = "dev.metube.app.learn"

    static func schedule(soonest: TimeInterval = 60) {
        let request = BGProcessingTaskRequest(identifier: taskId)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = true
        // As soon as it's charging, where a run was left unfinished.
        request.earliestBeginDate = GetToKnow.isUnfinished ? Date.now.addingTimeInterval(soonest) : Date.now.addingTimeInterval(6 * 3600)
        BGTaskScheduler.shared.submitTaskRequest(request) { _ in }
    }

    @MainActor static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: .main) { task in
            MainActor.assumeIsolated {
                schedule(soonest: 15 * 60)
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
