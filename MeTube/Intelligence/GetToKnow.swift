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

    @ObservationIgnored private var task: Task<Void, Never>?
    private static let limit = 400
    private static let builtKey = "taste.built"

    var isRunning: Bool { progress != nil }

    // MARK: Asked for

    func start(in context: ModelContext) {
        guard task == nil, TasteProfile.isEnabled else { return }
        let profile = Profiles.currentId
        progress = Progress(done: 0, total: 0)
        #if os(iOS)
        let continued = ContinuedWork()
        continued.begin()
        #endif
        task = Task(priority: .utility) { [weak self] in
            await self?.run(profile: profile)
            #if os(iOS)
            continued.end(success: !Task.isCancelled)
            #endif
            self?.task = nil
            self?.progress = nil
            self?.isResting = false
        }
        #if os(iOS)
        continued.onExpire = { [weak self] in self?.stop() }
        #endif
    }

    func stop() { task?.cancel() }

    private func run(profile: String) async {
        #if !os(tvOS)
        if AppleIntelligence.isReady {
            let videos = await LibraryMaintenance.background().unread(profile: profile, limit: Self.limit)
            progress = Progress(done: 0, total: videos.count)
            var unsaved = 0
            for (index, video) in videos.enumerated() {
                guard !Task.isCancelled, profile == Profiles.currentId else { break }
                await cool()
                if let note = await VideoNotes.read(video.id, title: video.title) {
                    VideoNotes.add(note, for: video.id)
                    unsaved += 1
                }
                if unsaved >= 10 { VideoNotes.save(); unsaved = 0 }
                progress = Progress(done: index + 1, total: videos.count)
                #if os(iOS)
                ContinuedWork.report(index + 1, of: videos.count)
                #endif
            }
            VideoNotes.save()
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
            let videos = await LibraryMaintenance.background().unread(profile: profile, limit: 80)
            for video in videos {
                guard !Task.isCancelled, AppleIntelligence.mayWorkNow else { break }
                if let note = await VideoNotes.read(video.id, title: video.title) { VideoNotes.add(note, for: video.id) }
                try? await Task.sleep(for: .seconds(1))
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
    /// What hasn't been read yet, the most telling first: what was watched lately, then liked, then saved.
    func unread(profile: String, limit: Int) -> [(id: String, title: String)] {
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
        // A few of each in turn: an interrupted run has still seen some of everything.
        var mixed: [(id: String, title: String)] = []
        for index in 0..<max(history.count, likes.count, rest.count) {
            for list in [history, likes, rest] where list.indices.contains(index) && seen.insert(list[index].id).inserted && VideoNotes.of(list[index].id) == nil {
                mixed.append(list[index])
            }
        }
        return Array(mixed.prefix(limit))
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
