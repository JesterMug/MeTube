import Foundation
import Observation
import os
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
    /// Waiting until YouTube may be asked more.
    private(set) var isWaitingForYouTube = false
    #if os(iOS)
    /// What keeps it going with KoTube in the background, while the system allows it.
    @ObservationIgnored private var continued: ContinuedWork?
    /// Started by hand, so it may go on in the background.
    @ObservationIgnored private var wasAsked = false
    /// The system has given time to read while it charges (`overnight`).
    @ObservationIgnored private var isGranted = false
    #endif

    enum Pause: String {
        case locked, warm, busy, ended, closed, youTube

        var text: String {
            switch self {
            case .locked: "Paused while locked"
            case .warm: "Paused to cool down"
            case .busy: "Apple Intelligence was busy"
            case .ended: "Paused in the background"
            case .closed: "Stopped when KoTube closed"
            case .youTube: "Waiting for YouTube"
            }
        }
    }

    /// Why it last stopped short, until it's gone on.
    private(set) var paused = Pause(rawValue: UserDefaults.standard.string(forKey: "taste.paused") ?? "")

    private func notePause(_ why: Pause?) {
        paused = why
        UserDefaults.standard.set(why?.rawValue, forKey: "taste.paused")
        if let why { ReadingTrail.add("paused: \(why.rawValue)") }
    }

    /// Called as KoTube opens: the last run had time in the background, and KoTube was closed in it.
    func noteClosed() {
        guard UserDefaults.standard.bool(forKey: ReadingTrail.underWayKey) else { return }
        UserDefaults.standard.set(false, forKey: ReadingTrail.underWayKey)
        notePause(.closed)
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

    /// The run under way was asked for just now, rather than carried on by itself.
    @ObservationIgnored private var isAsked = false

    private func begin(asked: Bool) {
        guard task == nil, TasteProfile.isEnabled else { return }
        isAsked = asked
        ReadingTrail.add(asked ? "started" : "carried on")
        let profile = Profiles.currentId
        stoppedEarly = false
        notePause(nil)
        progress = Progress(done: 0, total: 0)
        #if os(iOS)
        wasAsked = asked
        // (Its pace follows charging: see `cool`. Unknown would count as battery.)
        UIDevice.current.isBatteryMonitoringEnabled = true
        if asked { goOnInBackground() }
        #endif
        task = Task(priority: .utility) { [weak self] in
            await self?.run(profile: profile)
            #if os(iOS)
            // (Stopped by hand is an end like any other, not a failure.)
            self?.continued?.end()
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
            guard let self else { return }
            wasAsked = false
            notePause(.ended)
            VideoNotes.save()
            OvernightWork.schedule()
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
        guard UIApplication.shared.applicationState == .background, continued?.isOver ?? true, !isGranted else { return }
        isResting = true
        while !Task.isCancelled, UIApplication.shared.applicationState == .background, !isGranted { try? await Task.sleep(for: .seconds(2)) }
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
                // (What was fetched ahead and turned away is fetched again.)
                if await waitForYouTube() {
                    ahead.values.forEach { $0.cancel() }
                    ahead = [:]
                }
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
                // (Turned away for now, which says nothing of the video or of Apple Intelligence: waited for above.)
                if case .later = outcome, EngineRest.shared.isOn() { continue }
                switch outcome {
                case .note(let note): VideoNotes.add(note, for: video.id)
                case .unreadable: VideoNotes.couldNotRead(video.id)
                case .later:
                    #if os(iOS)
                    if UIApplication.shared.applicationState == .background {
                        // The model has only so much time for what's in the background: it says when there's more.
                        away += 1
                        let wait = max(6, min(VideoNotes.heldUntil?.timeIntervalSinceNow ?? Double(away) * 8, 120))
                        ReadingTrail.add("refused (\(away)), waiting \(Int(wait)) s")
                        // Charging, it can wait; otherwise it goes on when KoTube is open, rather than being ended for getting nowhere.
                        if isGranted {
                            if away >= 20 { isGranted = false }
                        } else if wait >= (continued?.patience ?? 0) {
                            pauseInBackground(.busy)
                        }
                        isResting = true
                        let until = Date.now.addingTimeInterval(wait)
                        while !Task.isCancelled, Date.now < until, UIApplication.shared.applicationState == .background, isGranted || continued?.isOver == false {
                            try? await Task.sleep(for: .seconds(1))
                        }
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
                #if os(iOS)
                if UIApplication.shared.applicationState == .background, index.isMultiple(of: 5) { ReadingTrail.add("\(index) of \(videos.count) in the background") }
                #endif
                if unsaved >= 20 { VideoNotes.save(); unsaved = 0 }
                // Told to the other devices, and theirs heard of, every few minutes.
                if index % 60 == 30 { await library.syncNotes(profile: profile, ids: library.readableIds(profile: profile)) }
                pace.append(Date.now.timeIntervalSince(began) + 0.2)
                if pace.count > 30 { pace.removeFirst() }
                // (At the model's pace, or at the pace YouTube may be asked, about two questions a video.)
                let left = max(pace.reduce(0, +) / Double(pace.count) * Double(videos.count - index) / 60, EngineRest.minutes(toAsk: 3 * (videos.count - index)))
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

    /// YouTube has been asked enough for now: it goes on when there may be more (see `EngineRest`). Asked at the
    /// model's own pace, a big library got the whole connection refused, and videos with it.
    /// True when there was a wait.
    private func waitForYouTube() async -> Bool {
        guard EngineRest.shared.isOn() else { return false }
        VideoNotes.save()
        isResting = true
        isWaitingForYouTube = true
        defer { isWaitingForYouTube = false }
        while !Task.isCancelled, EngineRest.shared.isOn() {
            #if os(iOS)
            // (The system's time isn't spent on waiting: it's given back, and it goes on when KoTube is open.)
            if UIApplication.shared.applicationState == .background, !isGranted {
                pauseInBackground(.youTube)
                await waitForForeground()
                isResting = true
            }
            #endif
            try? await Task.sleep(for: .seconds(10))
        }
        isResting = false
        return true
    }

    /// A breath between videos, longer as the device warms; none go while it's hot.
    private func cool() async {
        let process = ProcessInfo.processInfo
        #if os(macOS)
        let breath = 0.05, warm = 0.4
        #else
        let breath = 0.15, warm = 2.0
        #endif
        switch process.thermalState {
        #if os(iOS)
        // Carried on by itself, on battery: a longer breath, so the work stays light enough not to
        // warm a phone at all (one asked for, or charging, keeps the quick pace).
        case .nominal where !isAsked && ![.charging, .full].contains(UIDevice.current.batteryState):
            try? await Task.sleep(for: .seconds(1.5))
        #endif
        case .nominal: try? await Task.sleep(for: .seconds(breath))
        #if os(iOS)
        // Warmed, on battery: it waits to be cool again, rather than keeping a phone warm in the hand.
        // (Charging, overnight, it carries on gently.)
        case .fair where ![.charging, .full].contains(UIDevice.current.batteryState):
            isResting = true
            while !Task.isCancelled, process.thermalState != .nominal { try? await Task.sleep(for: .seconds(10)) }
        #endif
        case .fair: try? await Task.sleep(for: .seconds(warm))
        default:
            isResting = true
            while !Task.isCancelled, [.serious, .critical].contains(process.thermalState) { try? await Task.sleep(for: .seconds(10)) }
            isResting = false
        }
        // Carried on by itself: never beside a video or a song. (One asked for just now goes on, gently.)
        while !Task.isCancelled, !isAsked, PlaybackSession.anythingPlaying {
            isResting = true
            try? await Task.sleep(for: .seconds(10))
        }
        #if !os(macOS)
        // Not in Low Power Mode: the battery was asked to be spared.
        while !Task.isCancelled, process.isLowPowerModeEnabled {
            isResting = true
            try? await Task.sleep(for: .seconds(10))
        }
        // (See above for one carried on by itself.) Beside a video, at a gentler pace, and not at all once that has warmed it. (A Mac has room for both.)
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
        // A day old, or made by an earlier version (which reads as none).
        let isOld = Date.now.timeIntervalSince1970 - UserDefaults.standard.double(forKey: key) > 20 * 3600
        guard isOld || TasteProfile.saved(profile).isEmpty, !PlaybackSession.anythingPlaying else { return }
        await rebuild(profile)
    }

    /// What another device learned or was told (More or Less, a name taken out) has arrived: the record
    /// is made again with it, so every device shows the same within a minute or so. Not while a video
    /// plays (it waits for the next time), and not for this device's own changes.
    private var followedRows: Date?
    private var lastFollow = Date.distantPast
    @ObservationIgnored private var followLater: Task<Void, Never>?

    func syncedChanged() async {
        guard TasteProfile.isEnabled else { return }
        guard !PlaybackSession.anythingPlaying, Date.now.timeIntervalSince(lastFollow) > 60 else {
            // Not now, but not forgotten either: looked at again in a couple of minutes.
            guard followLater == nil else { return }
            followLater = Task { [weak self] in
                repeat { try? await Task.sleep(for: .seconds(120)) } while !Task.isCancelled && PlaybackSession.anythingPlaying
                self?.followLater = nil
                await self?.syncedChanged()
            }
            return
        }
        let profile = Profiles.currentId
        let library = await LibraryMaintenance.background()
        await followNotes(profile: profile, library: library)
        guard let changed = await library.tasteRowsChanged(profile: profile) else { return }
        defer { lastFollow = .now }
        guard let seen = followedRows else { followedRows = changed; return }
        guard changed > seen else { return }
        await rebuild(profile)
        followedRows = await library.tasteRowsChanged(profile: profile)
    }

    private var followedNotes: Date?

    /// What another device read, or heard and has waiting: taken in here, so how much is left to read
    /// is the same on every device (it was only taken in when this screen opened or a run began).
    private func followNotes(profile: String, library: LibraryMaintenance) async {
        guard let changed = await library.notesRowsChanged(profile: profile) else { return }
        guard let seen = followedNotes else { followedNotes = changed; return }
        guard changed > seen else { return }
        await library.syncNotes(profile: profile, ids: await library.readableIds(profile: profile))
        followedNotes = await library.notesRowsChanged(profile: profile)
        if status != nil { await refreshStatus() }
    }

    @ObservationIgnored private var sharingHeard: Task<Void, Never>?

    /// What's said in a video was kept here: told to the other devices in half a minute (several at
    /// once, when a few come together), so they count it as waiting to be read too.
    func heardSomething() {
        guard sharingHeard == nil else { return }
        sharingHeard = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            await LibraryMaintenance.background().shareHeard(profile: Profiles.currentId)
            self?.sharingHeard = nil
            if self?.status != nil { await self?.refreshStatus() }
        }
    }

    /// `themes`: also gathered under a few names, by Apple Intelligence (a daily job, not after every word).
    func rebuild(_ profile: String, themes: Bool = false) async {
        guard TasteProfile.isEnabled else { return }
        let before = erased
        var record = await LibraryMaintenance.background().buildTasteProfile(profile: profile)
        #if !os(tvOS)
        // Once a day (or where there are none yet), and never beside a video: it's the model's longest question.
        let themesKey = "taste.themesDay.\(profile)"
        let today = Int(Date.now.timeIntervalSince1970 / 86_400)
        if themes, record.isWorthUsing, record.themes.isEmpty || UserDefaults.standard.integer(forKey: themesKey) != today, AppleIntelligence.mayWorkNow,
           let named = await TasteThemes.named(for: record), profile == Profiles.currentId, erased == before {
            UserDefaults.standard.set(today, forKey: themesKey)
            // (The record as it stands now: it may have been built again, or erased, while the model thought.)
            var latest = TasteProfile.saved(profile)
            if !latest.isEmpty {
                latest.themes = named.filter { theme in theme.topics.contains { name in latest.topics.contains { $0.name == name } } }
                latest.save(profile)
                record = latest
                await LibraryMaintenance.background().publishTaste(latest, profile: profile)
            }
        }
        #endif
        #if !os(tvOS)
        // After the themes, with what's left of the day's allowance: a second look at the most watched
        // videos, and at how their subjects relate (only with Private Cloud Compute, see `CloudChecker`).
        if themes, PrivateCloud.isOn, profile == Profiles.currentId, !Task.isCancelled, await CloudChecker.run(profile: profile) {
            record = await LibraryMaintenance.background().buildTasteProfile(profile: profile)
        }
        // With the day's themes: what's next to the most watched, for Top Picks to look beyond with.
        if themes, profile == Profiles.currentId { _ = await TasteNearby.subjects(for: record, profile: profile) }
        #endif
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: "\(Self.builtKey).\(profile)")
        rebuilt += 1
        TasteChanges.shared.changed()
    }

    /// A backup or an import has brought more: every profile's record is made again, this one's now.
    func libraryRestored() async {
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(Self.builtKey) { UserDefaults.standard.removeObject(forKey: key) }
        await rebuild(Profiles.currentId)
        await refreshStatus()
    }

    /// Counts the times something was erased: work begun before one isn't kept after it.
    @ObservationIgnored private var erased = 0

    /// Everything learned about a profile goes, here and on its other devices.
    func erase(_ profile: String) async {
        erased += 1
        // (Another profile's reading goes on.)
        if profile == Profiles.currentId {
            stop()
            // (A run under way finishes its last step first, so nothing it still held is written after.)
            await task?.value
        }
        TasteProfile.erase(profile)
        TasteSync.forgetMade(profile)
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
        #if os(iOS)
        // Anything waiting to be read is all read while it charges, the same way as a run asked for (a
        // few at a time, it stopped at the first warmth that charging brings, and fell behind). Left
        // unfinished, it goes on at the next charge.
        if TasteProfile.isEnabled, AppleIntelligence.isReady, !Self.isUnfinished,
           await !LibraryMaintenance.background().unread(profile: profile).isEmpty {
            UserDefaults.standard.set(profile, forKey: Self.unfinishedKey)
        }
        // A run left unfinished goes on, for as long as there's time.
        if TasteProfile.isEnabled, AppleIntelligence.isReady, UserDefaults.standard.string(forKey: Self.unfinishedKey) == profile {
            ReadingTrail.add("reading while charging")
            isGranted = true
            begin(asked: false)
            while task != nil, isGranted, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
            isGranted = false
            ReadingTrail.add("read while charging, \(task == nil ? "finished" : "not finished")")
            guard task == nil, !Task.isCancelled else { VideoNotes.save(); return }
        }
        #endif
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
        // Out of time: nothing more is started.
        guard !Task.isCancelled else { return }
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
        // (Not Shorts: a glance says little of what you like.)
        let history = ((try? modelContext.fetch(watched)) ?? []).filter { !$0.isShort }.map { (id: $0.videoId, title: $0.title) }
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
        let ignored = TasteSignals.load(profile).ignored
        let viewings = tasteViewings(profile: profile).filter { !ignored.contains($0.videoId) }
        let spoken = part == .languages ? TasteProfile.languages(of: viewings, note: VideoNotes.of) : [:]
        let person = TasteProfile.personKey(name)
        let usual = part == .formats ? TasteProfile.kinds(of: viewings, note: VideoNotes.of) : [:]
        for viewing in viewings where !viewing.title.isEmpty {
            // (As the record counts it: checked by the larger model, where it was.)
            let note = CloudChecks.note(viewing.videoId)
            let isBehind: Bool = switch part {
            case .topics: !viewing.isMusic && (note?.topics.contains { Topic.key($0) == key } ?? false)
            case .formats: !viewing.isMusic && (usual[viewing.videoId] ?? note?.kind) == name
            case .areas: !viewing.isMusic && note?.area == name && name != "other"
            case .skills: !viewing.isMusic && note?.level != nil && ["tutorial", "lecture", "explainer"].contains(note?.kind ?? "") && note?.topics.first.map(Topic.key) == key
            case .moods: !viewing.isMusic && (note?.moods.contains(name) ?? false)
            case .people: !viewing.isMusic && (note?.people.contains { TasteProfile.personKey($0) == person } ?? false)
            case .genres: viewing.isMusic && note?.genre == name
            case .eras: viewing.isMusic && note?.era.map { "\($0)s" } == name
            case .languages: spoken[viewing.videoId] == name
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
    enum Part: Hashable { case topics, formats, moods, people, artists, genres, eras, channels, languages, avoid, areas, skills }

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
/// The system ends one that shows no progress for about half a minute, and shows it as failed. Once ended
/// it can't be put right: so it's given back first (`onStalling`) as an iPhone on its battery locks, or when
/// nothing has been read for a while.
@MainActor
final class ContinuedWork {
    static let taskId = "dev.metube.app.learn.now"
    private static weak var current: ContinuedWork?
    private var given: Given?
    private var task: BGContinuedProcessingTask? { given?.task }
    private var ended = false
    var onExpire: (() -> Void)?
    var onStalling: ((GetToKnow.Pause) -> Void)?
    /// Finished, refused or given back: nothing keeps it going in the background.
    var isOver: Bool { ended || refused || (task == nil && Date.now.timeIntervalSince(asked) > 5) }
    private var refused = false
    private let asked = Date.now
    private var watch: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var isLocked = false
    private var unpluggedSince: Date?

    /// Each video is this many parts: some are counted as it's being read, the rest once it has been.
    private static let parts: Int64 = 10_000
    private var done = 0, total = 0
    private var lastRead = Date.now

    private static let impatientKey = "taste.waitsEnded"
    /// How long it may wait for Apple Intelligence. Charging, there's time, unless the system has ended such a wait before.
    var patience: TimeInterval {
        UIDevice.current.batteryState != .unplugged && !UserDefaults.standard.bool(forKey: Self.impatientKey) ? 90 : 24
    }

    /// The time given. Answered once, from whichever thread is first. (@unchecked: the task is only
    /// touched on the main actor, or here, once.)
    private final class Given: @unchecked Sendable {
        let task: BGContinuedProcessingTask
        private let answered = OSAllocatedUnfairLock(initialState: false)

        init(_ task: BGContinuedProcessingTask) { self.task = task }

        /// Whole, then done: the system shows anything less as failed.
        func complete() {
            guard answered.withLock({ was in defer { was = true }; return !was }) else { return }
            if task.progress.totalUnitCount <= 0 { task.progress.totalUnitCount = 1 }
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: true)
        }
    }

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: .main) { task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else { return }
                let given = Given(task)
                guard let work = current, !work.ended else { given.complete(); return }
                work.given = given
                ReadingTrail.add("background time given")
                UserDefaults.standard.set(true, forKey: ReadingTrail.underWayKey)
                work.show()
                task.expirationHandler = {
                    // Answered at once, on whatever thread it's asked: an unanswered one is ended as a failure.
                    given.complete()
                    Task { @MainActor in work.expired() }
                }
            }
        }
    }

    private func expired() {
        guard !ended else { return }
        let idle = Date.now.timeIntervalSince(lastRead)
        ReadingTrail.add("ended by the system: \(Int(idle)) s since a video, \(done) of \(total), \(conditions)")
        if idle > 24 { UserDefaults.standard.set(true, forKey: Self.impatientKey) }
        given = nil
        onExpire?()
        close()
    }

    private var conditions: String {
        "\(isLocked ? "locked" : "unlocked"), \(UIDevice.current.batteryState == .unplugged ? "battery" : "charging"), heat \(ProcessInfo.processInfo.thermalState.rawValue), low power \(ProcessInfo.processInfo.isLowPowerModeEnabled)"
    }

    func begin() {
        Self.current = self
        UIDevice.current.isBatteryMonitoringEnabled = true
        let request = BGContinuedProcessingTaskRequest(identifier: Self.taskId, title: "Getting to Know You", subtitle: "Reading what you've watched")
        request.strategy = .fail
        // Refused (the system is busy): it simply runs while KoTube is open.
        BGTaskScheduler.shared.submitTaskRequest(request) { [weak self] error in
            guard let error else { return }
            let why = String(describing: error)
            Task { @MainActor in
                self?.refused = true
                ReadingTrail.add("no background time: \(why.prefix(120))")
            }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.ended else { return }
                    self.isLocked = true
                    ReadingTrail.add(self.conditions)
                }
            },
            center.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isLocked = false }
            },
        ]
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !self.ended else { return }
                self.check()
            }
        }
    }

    private func check() {
        show()
        guard task != nil else { return }
        // (A charger can come and go for a moment as it locks.)
        let unplugged = isLocked && UIDevice.current.batteryState == .unplugged
        unpluggedSince = unplugged ? unpluggedSince ?? .now : nil
        if let since = unpluggedSince, Date.now.timeIntervalSince(since) > 4 { onStalling?(.locked); return }
        let warm = [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
        let idle = Date.now.timeIntervalSince(lastRead)
        if idle > (warm ? 14 : patience) {
            ReadingTrail.add("\(Int(idle)) s since a video, \(conditions)")
            onStalling?(warm ? .warm : .busy)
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
        let waited = Date.now.timeIntervalSince(lastRead)
        // (The last part is for putting it all together at the end.)
        task.progress.totalUnitCount = Int64(total + 1) * Self.parts
        task.progress.completedUnitCount = Int64(done) * Self.parts + Int64(waited / (waited + 6) * 0.95 * Double(Self.parts))
    }

    /// Gives the time back, saying it isn't finished.
    func pause() {
        task?.updateTitle("Getting to Know You", subtitle: "Continues when KoTube is open")
        end()
    }

    func end() {
        guard !ended else { return }
        given?.complete()
        given = nil
        close()
    }

    private func close() {
        ended = true
        watch?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        UserDefaults.standard.set(false, forKey: ReadingTrail.underWayKey)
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

/// What happened to the run, moment by moment, without a word of what was read: for telling why it stopped.
enum ReadingTrail {
    static let underWayKey = "taste.underWay"
    private static let key = "taste.trail"
    private static let lines = OSAllocatedUnfairLock(initialState: UserDefaults.standard.stringArray(forKey: key) ?? [])

    static func add(_ event: String) {
        Log.intelligence.notice("getting to know: \(event, privacy: .public)")
        let now = lines.withLock { lines in
            lines = (lines + ["\(Date.now.formatted(.iso8601)) \(event)"]).suffix(80)
            return lines
        }
        // (With the lock let go of: see `ShortVideos.note`.)
        UserDefaults.standard.set(now, forKey: key)
    }

    static var text: String { lines.withLock { $0 }.joined(separator: "\n") }
}
