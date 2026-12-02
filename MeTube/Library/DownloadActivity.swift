#if os(iOS)
import ActivityKit
import Foundation
import UIKit

/// Keeps the downloads Live Activity in step with `DownloadManager`: started when something starts
/// downloading, one activity for everything downloading together, ended when the last one is done.
/// There's never more than one on screen: a finished one left showing goes when the next run starts,
/// and it's left only as long as it's news (gone at once if you were in the app to see it finish).
///
/// Cheap by design: it's handed the download list after each change the manager saves (progress
/// arrives in 1% steps), works out the line to show, and passes it to the system only when something
/// you'd see has changed: at once for a new count, title or pause, at most every two seconds for
/// progress alone. While the app is suspended the system keeps downloading but the app hears nothing
/// until a download finishes; the activity then goes stale (the percentage is hidden) and catches up
/// when the app is woken for the finished download.
@MainActor
final class DownloadActivity {
    static let shared = DownloadActivity()

    private typealias State = DownloadActivityAttributes.ContentState

    private var activity: Activity<DownloadActivityAttributes>?
    /// The downloads this activity covers, in the order they started. Saved, because the activity
    /// outlives the app: after a relaunch it carries on counting the same run.
    private var batch: [String] {
        didSet { if batch != oldValue { UserDefaults.standard.set(batch, forKey: Self.batchKey) } }
    }
    private static let batchKey = "downloads.activityBatch"

    /// What the activity shows now, and what's waiting to be shown.
    private var shown: State?
    private var shownAt = Date.distantPast
    private var waiting: State?
    private var flush: Task<Void, Never>?
    /// Everything was removed: ended in a moment unless a download takes its place (a failed start
    /// is retried by removing it and adding it again).
    private var ending: Task<Void, Never>?
    /// The activity was swiped away during this run: not brought back until the next one.
    private var declined = false

    private init() {
        let running = Activity<DownloadActivityAttributes>.activities
        activity = running.first
        shown = running.first?.content.state
        batch = activity == nil ? [] : UserDefaults.standard.stringArray(forKey: Self.batchKey) ?? []
        for extra in running.dropFirst() { Task { await extra.end(nil, dismissalPolicy: .immediate) } }
    }

    /// The download list changed (called by `DownloadManager` whenever it saves).
    func update(_ items: [DownloadManager.Item]) {
        if let activity, activity.activityState == .dismissed || activity.activityState == .ended {
            self.activity = nil
            shown = nil
            declined = true
        }
        let byId = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var batch = self.batch.filter { byId[$0] != nil }
        // New downloads join the run (the list is newest first).
        for item in items.reversed() where item.isRunning && !batch.contains(item.id) { batch.append(item.id) }
        self.batch = batch

        let members = batch.compactMap { byId[$0] }
        guard !members.isEmpty else { return endSoon() }
        ending?.cancel()
        ending = nil

        let running = members.filter(\.isRunning)
        let paused = members.filter { $0.state == .paused }
        let counted = members.filter { $0.state != .failed }
        let done = counted.reduce(0.0) { $0 + ($1.state == .finished ? 1 : min(max($1.progress, 0), 1)) }
        let current = running.first { $0.state != .queued } ?? running.first ?? paused.first ?? members.last { $0.state == .finished } ?? members[members.count - 1]
        let state = State(phase: !running.isEmpty ? .downloading : !paused.isEmpty ? .paused : .finished,
                          title: current.summary.displayTitle,
                          finished: members.count { $0.state == .finished },
                          failed: members.count { $0.state == .failed },
                          total: members.count,
                          progress: counted.isEmpty ? 0 : done / Double(counted.count))

        if activity == nil {
            // Nothing to begin with but finished or paused downloads: no activity for those.
            guard state.phase == .downloading else { return reset() }
            if !declined { start(state) }
        } else if state.phase == .finished {
            end(with: state, after: lingering(state))
        } else {
            show(state)
        }
    }

    // MARK: -

    /// How long a finished run's last line stays: none if the app was in front to see it, a few minutes
    /// otherwise, longer when something failed (it needs trying again).
    private func lingering(_ state: State) -> TimeInterval {
        if UIApplication.shared.applicationState == .active { return 0 }
        return state.failed > 0 ? 15 * 60 : 5 * 60
    }

    private func start(_ state: State) {
        // Only an app in front may start one; downloads are started from it, so this is the usual case.
        guard ActivityAuthorizationInfo().areActivitiesEnabled, UIApplication.shared.applicationState == .active else { return }
        // A finished run still showing goes: one activity at a time.
        for old in Activity<DownloadActivityAttributes>.activities { Task { await old.end(nil, dismissalPolicy: .immediate) } }
        do {
            activity = try Activity.request(attributes: DownloadActivityAttributes(), content: content(state))
            shown = state
            shownAt = .now
        } catch {
            Log.downloads.error("live activity: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func show(_ state: State) {
        guard state != shown else { return }
        waiting = state
        let changed = shown.map { $0.phase != state.phase || $0.finished != state.finished || $0.failed != state.failed
            || $0.total != state.total || $0.title != state.title } ?? true
        let since = Date.now.timeIntervalSince(shownAt)
        if changed || since >= 2 {
            sendWaiting()
        } else if flush == nil {
            flush = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2 - since))
                guard !Task.isCancelled else { return }
                self?.sendWaiting()
            }
        }
    }

    private func sendWaiting() {
        flush?.cancel()
        flush = nil
        guard let state = waiting, let activity else { return }
        waiting = nil
        shown = state
        shownAt = .now
        Task { await activity.update(content(state)) }
    }

    private func content(_ state: State) -> ActivityContent<State> {
        // Without word from the app for five minutes, the percentage on screen may be old: it's hidden.
        ActivityContent(state: state, staleDate: state.phase == .downloading ? .now + 5 * 60 : nil)
    }

    private func endSoon() {
        guard activity != nil else { return reset() }
        guard ending == nil else { return }
        ending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.ending = nil
            self.end(with: nil, after: 0)
        }
    }

    /// Finished: the last line stays a while on the Lock Screen (or goes at once, for a removal).
    private func end(with state: State?, after seconds: TimeInterval) {
        flush?.cancel()
        flush = nil
        waiting = nil
        guard let activity else { return reset() }
        self.activity = nil
        reset()
        let final = state.map { ActivityContent(state: $0, staleDate: nil) }
        Task { await activity.end(final, dismissalPolicy: seconds > 0 ? .after(.now + seconds) : .immediate) }
    }
}

extension DownloadActivity {
    /// The run is over: the next download begins a new one.
    private func reset() {
        shown = nil
        batch = []
        declined = false
    }
}

#if DEBUG
extension DownloadActivity {
    /// `--demo-download-activity [step]`: a run of three downloads played through the activity, one step
    /// every six seconds (the simulator can't download HLS itself): starting, progress, one finished,
    /// both others paused, resumed, the last one failing. With a step number (1–6) it plays up to that
    /// step and stays there, to look at. Steps are printed as they go.
    func playDemo() {
        guard CommandLine.arguments.contains("--demo-download-activity") else { return }
        typealias Item = DownloadManager.Item
        func video(_ id: String, _ title: String) -> VideoSummary {
            VideoSummary(id: id, title: title, author: "Blender", channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil)
        }
        let a = video("aqz-KE-bpKQ", "Big Buck Bunny 60fps 4K - Official Blender Foundation Short Film")
        let b = video("eRsGyueVLvQ", "Sintel - Open Movie by Blender Foundation")
        let c = video("R6MlUcmOul8", "Tears of Steel - Blender VFX Open Movie")
        func items(_ states: [(VideoSummary, DownloadManager.State, Double)]) -> [Item] {
            states.reversed().map { Item(summary: $0.0, height: 720, state: $0.2 >= 1 ? .finished : $0.1, progress: $0.2) }
        }
        let steps: [(String, [Item])] = [
            ("start", items([(a, .preparing, 0), (b, .preparing, 0), (c, .preparing, 0)])),
            ("progress", items([(a, .downloading, 0.45), (b, .downloading, 0.2), (c, .preparing, 0)])),
            ("one done", items([(a, .finished, 1), (b, .downloading, 0.6), (c, .downloading, 0.1)])),
            ("paused", items([(a, .finished, 1), (b, .paused, 0.6), (c, .paused, 0.1)])),
            ("resumed", items([(a, .finished, 1), (b, .downloading, 0.9), (c, .downloading, 0.3)])),
            ("finished", items([(a, .finished, 1), (b, .finished, 1), (c, .failed, 0.3)])),
        ]
        let hold = DemoLaunch.value("--demo-download-activity").flatMap(Int.init)
        Task {
            try? await Task.sleep(for: .seconds(3))
            for (name, list) in steps.prefix(hold ?? steps.count) {
                print("download activity demo: \(name)")
                update(list)
                try? await Task.sleep(for: .seconds(6))
            }
            print("download activity demo: done")
        }
    }
}
#endif

private extension DownloadManager.Item {
    var isRunning: Bool { state == .queued || state == .preparing || state == .downloading }
}
#endif
